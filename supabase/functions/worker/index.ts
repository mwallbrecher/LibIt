// Enrichment worker (spec §7). Drains the `jobs` queue and runs the pipeline:
//
//   1. cache lookup        — HIT → done, zero AI cost
//   2. collect signals     — Tier A cheap fetch (§8)
//   3. route + extract      — §9 preRoute → gate → single-shot escalation, 2-call cap
//   4. resolve places       — §11 deterministic geocoding
//   5. embed + index        — §12
//   6. write posts + entries; set parse_version, parse_calls, parsed_at
//
// Invoke on a schedule (pg_cron / external cron) or after enqueue. Idempotent per job.

import { json, preflight } from "../_shared/http.ts";
import { serviceClient } from "../_shared/db.ts";
import { EmbedFetcher, type RawPost } from "../_shared/ig_fetcher.ts";
import { collectCheap, renderContext } from "../_shared/signals.ts";
import { route } from "../_shared/router.ts";
import { resolveEntries } from "../_shared/places.ts";
import { embedEntries } from "../_shared/embed.ts";

const BATCH = 5;
const fetcher = new EmbedFetcher();

const MAX_ATTEMPTS = 3;
const STALE_MS = 5 * 60 * 1000; // a job "running" longer than this = the worker died

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return preflight();
  const svc = serviceClient();

  await reapStale(svc); // recover jobs whose worker was killed (the "stuck Saving" cause)

  const processed: string[] = [];
  for (let i = 0; i < BATCH; i++) {
    const { data: job } = await svc.rpc("claim_next_job");
    // claim_next_job returns an all-null composite (not JSON null) when the queue is empty,
    // so guard on shortcode, not just truthiness.
    if (!job || !job.shortcode) break;
    try {
      await processOne(job.shortcode);
      await svc.from("jobs").update({ status: "done", updated_at: new Date().toISOString() })
        .eq("id", job.id);
      processed.push(job.shortcode);
    } catch (e) {
      console.error("job failed", job.shortcode, e);
      const maxed = job.attempts >= MAX_ATTEMPTS;
      await svc.from("jobs").update({
        status: maxed ? "failed" : "pending", // retry up to MAX_ATTEMPTS
        last_error: String(e),
        updated_at: new Date().toISOString(),
      }).eq("id", job.id);
      if (maxed) await failPost(svc, job.shortcode, friendlyError(String(e)));
    }
  }
  return json({ processed });
});

// deno-lint-ignore no-explicit-any
async function reapStale(svc: any): Promise<void> {
  const cutoff = new Date(Date.now() - STALE_MS).toISOString();
  const { data: stale } = await svc.from("jobs")
    .select("id, shortcode, attempts").eq("status", "running").lt("updated_at", cutoff);
  for (const j of stale ?? []) {
    const now = new Date().toISOString();
    if (j.attempts >= MAX_ATTEMPTS) {
      await svc.from("jobs").update({ status: "failed", last_error: "timed out", updated_at: now })
        .eq("id", j.id);
      await failPost(svc, j.shortcode, "This took too long and timed out. Try again.");
    } else {
      await svc.from("jobs").update({ status: "pending", updated_at: now }).eq("id", j.id); // retry
    }
  }
}

// deno-lint-ignore no-explicit-any
async function failPost(svc: any, shortcode: string, reason: string): Promise<void> {
  await svc.from("posts").update({ parse_error: reason }).eq("shortcode", shortcode);
  await logStep(svc, shortcode, "error", { reason });
}

function friendlyError(msg: string): string {
  if (msg.includes("no signals")) {
    return "We couldn't read this post — Instagram may have blocked it. Try again.";
  }
  if (msg.includes("no result")) return "We couldn't make sense of this post.";
  return "Something went wrong while saving this.";
}

async function processOne(shortcode: string): Promise<void> {
  const svc = serviceClient();

  // 1. Cache lookup — already parsed → nothing to do (zero AI).
  const { data: post } = await svc.from("posts")
    .select("shortcode, parsed_at, raw_caption, raw_hashtags, location_tag, media_type, thumbnail_url, tagged")
    .eq("shortcode", shortcode).maybeSingle();
  if (post?.parsed_at) return;
  await svc.from("job_logs").delete().eq("shortcode", shortcode); // fresh run

  // 2. Cheap signals come from the client's on-device OG fetch (residential IP), stored on
  //    the post row at /save. The backend can't scrape from its blocked datacenter IP.
  let raw: RawPost = {
    shortcode,
    caption: post?.raw_caption ?? null,
    hashtags: post?.raw_hashtags ?? [],
    locationTag: post?.location_tag ?? null,
    mediaType: post?.media_type ?? null,
    thumbnailUrl: post?.thumbnail_url ?? null,
    tagged: post?.tagged ?? [],
  };
  // Fallback for backfills with no client data: try a server fetch (usually blocked from
  // datacenter — harmless, the no-fabricate guard below catches an empty result).
  if (!raw.caption && raw.hashtags.length === 0 && !raw.thumbnailUrl) {
    raw = await fetcher.fetchCheap(shortcode);
  }
  const signals = collectCheap(raw);
  await logStep(svc, shortcode, "fetch", {
    caption: signals.caption,
    hashtags: signals.hashtags,
    location_tag: signals.locationTag,
    tagged: (signals.tagged ?? []).map((t) => t.handle),
  });

  // Refuse to fabricate (spec §17): if the fetch yielded NOTHING — no caption, hashtags,
  // location tag, or thumbnail — the model would hallucinate. Fail the job honestly so it
  // retries (and is visible) instead of polluting the archive with invented entries.
  // (Most often this means the IG fetch was blocked — see the proxy/client-fetch options.)
  if (!signals.caption && signals.hashtags.length === 0 && !signals.locationTag &&
      !signals.thumbnailUrl && signals.frames.length === 0) {
    throw new Error(`no signals for ${shortcode} — IG fetch returned nothing (blocked?)`);
  }

  // 3. Route + extract: preRoute → gate → single-shot escalation, 2-call cap (§9).
  const outcome = await route(signals, fetcher);
  const result = outcome.result;
  if (!result) {
    await logStep(svc, shortcode, "error", { gate: outcome.gateReason });
    // Both attempts failed transport/format — leave unparsed for retry, don't fabricate.
    throw new Error(`extraction produced no result (${outcome.gateReason})`);
  }
  await logStep(svc, shortcode, "ai", {
    tier: outcome.plan.tier,
    mode: outcome.plan.mode,
    calls: outcome.callsUsed,
    gate: outcome.gateReason,
    input: renderContext(signals).slice(0, 1200),
    summary: result.media_summary,
    entries: result.entries.map((e) => ({
      title: e.title, location_string: e.location_string,
      domain: e.domain, specificity: e.specificity, confidence: e.confidence,
    })),
  });

  // 4. Resolve each location_string → canonical place_id (§11, deterministic).
  const resolved = await resolveEntries(result.entries);
  await logStep(svc, shortcode, "places", {
    results: result.entries.map((e, i) => ({
      query: e.location_string,
      resolved: resolved[i]?.place_id
        ? { name: resolved[i].name, place_id: resolved[i].place_id, city: resolved[i].city }
        : null,
    })),
  });

  // 5. Build embed_text + embed (§12).
  const embedded = await embedEntries(result, resolved);

  // 6. Persist ENTRIES FIRST, then flip parsed_at. parsed_at is the "done" signal the app
  //    reacts to (Realtime) — if it flips before the entries are committed, the app's
  //    instant refresh sees a parsed post with no entries: the "Saving…" card clears but
  //    no post card appears until the next refresh.
  if (embedded.length) {
    await svc.from("entries").insert(
      embedded.map((e) => ({ shortcode, needs_review: outcome.bestEffort, ...e })),
    );
  }

  await svc.from("posts").update({
    media_type: raw.mediaType,
    raw_caption: raw.caption,
    raw_hashtags: raw.hashtags,
    location_tag: raw.locationTag,
    ai_summary: result.media_summary,
    title: result.post_title ?? null,
    parse_error: null,   // a retry that succeeds clears any prior failure
    parse_version: 1,
    parse_calls: outcome.callsUsed,
    parsed_at: new Date().toISOString(),
  }).eq("shortcode", shortcode);
  await logStep(svc, shortcode, "done", {
    spots: embedded.length,
    resolved: resolved.filter((r) => r.place_id).length,
    best_effort: outcome.bestEffort,
  });

  // 7. Re-host the thumbnail to Storage — IG CDN URLs expire; the gallery needs permanence.
  await rehostThumbnail(shortcode, raw.thumbnailUrl);
}

// deno-lint-ignore no-explicit-any
async function logStep(svc: any, shortcode: string, step: string, detail: unknown): Promise<void> {
  try {
    await svc.from("job_logs").insert({ shortcode, step, detail });
  } catch (e) {
    console.warn("logStep failed", step, e);
  }
}

async function rehostThumbnail(shortcode: string, srcUrl: string | null): Promise<void> {
  if (!srcUrl?.startsWith("http")) return;
  try {
    const res = await fetch(srcUrl);
    if (!res.ok) return;
    const bytes = new Uint8Array(await res.arrayBuffer());
    const path = `${shortcode}.jpg`;
    const svc = serviceClient();
    const { error } = await svc.storage.from("thumbnails")
      .upload(path, bytes, { contentType: "image/jpeg", upsert: true });
    if (error) { console.warn("thumb upload", error); return; }
    const publicUrl =
      `${Deno.env.get("SUPABASE_URL")}/storage/v1/object/public/thumbnails/${path}`;
    await svc.from("posts").update({ thumbnail_url: publicUrl }).eq("shortcode", shortcode);
  } catch (e) {
    console.warn("rehostThumbnail failed", shortcode, e);
  }
}
