// POST /save  (spec §5, §6)
//
// The Share Extension is dumb: it sends a URL (and optionally a raw image). This function:
//   1. validates + normalises the URL → shortcode (reject non-IG before any work, §14)
//   2. rate-limits per user (§14)
//   3. upserts `posts` ONLY if the shortcode is new (cache miss → enqueue enrichment)
//   4. always upserts `saves` (idempotent: PK (user_id, shortcode))
//   5. returns fast — enrichment runs async in the worker (§7)
//
// We never parse content or call a model here.

import { json, preflight } from "../_shared/http.ts";
import { serviceClient, getUserId, userClient } from "../_shared/db.ts";
import { allow } from "../_shared/ratelimit.ts";
import { normalise, canonicalUrl, InvalidInstagramUrl } from "../_shared/normalise.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return preflight();
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const userId = await getUserId(req);
  if (!userId) return json({ error: "unauthorized" }, 401);

  let body: {
    source_url?: string;
    collection?: string;
    notes?: string;
    caption?: string;
    hashtags?: string[];
    thumbnail_url?: string;
    media_type?: string;
    likes_count?: number;
    comments_count?: number;
    tagged?: Array<{ handle: string; name?: string; bio?: string }>;
  };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  if (!body.source_url) return json({ error: "missing source_url" }, 400);

  // 1. Validate + normalise (throws on non-IG URLs).
  let shortcode: string;
  try {
    shortcode = normalise(body.source_url);
  } catch (e) {
    if (e instanceof InvalidInstagramUrl) return json({ error: "invalid_url" }, 422);
    throw e;
  }

  const svc = serviceClient();

  // 2. Rate limit.
  if (!(await allow(svc, userId))) return json({ error: "rate_limited" }, 429);

  // 3. Cache check + conditional post insert. The unique PK makes this a no-op on hit.
  const { data: existing } = await svc
    .from("posts")
    .select("shortcode, parsed_at")
    .eq("shortcode", shortcode)
    .maybeSingle();

  const isNew = !existing;
  if (isNew) {
    // Store the client's on-device OG fetch (residential IP) so the worker never has to
    // scrape from the blocked datacenter IP.
    const { error: insErr } = await svc.from("posts").insert({
      shortcode,
      source_url: canonicalUrl(shortcode),
      raw_caption: body.caption ?? null,
      raw_hashtags: body.hashtags ?? [],
      media_type: body.media_type ?? null,
      thumbnail_url: body.thumbnail_url ?? null,
      likes_count: body.likes_count ?? null,
      comments_count: body.comments_count ?? null,
      tagged: body.tagged ?? null,
    });
    // Ignore unique-violation races (another save inserted it first).
    if (insErr && insErr.code !== "23505") {
      console.error("posts insert", insErr);
      return json({ error: "db_error" }, 500);
    }
  }

  // 4. Always upsert the personal save (idempotent). Use the user-scoped client so RLS
  //    confirms the caller owns the row (§14).
  const supa = userClient(req);
  const { error: saveErr } = await supa.from("saves").upsert(
    {
      user_id: userId,
      shortcode,
      collection: body.collection ?? null,
      notes: body.notes ?? null,
    },
    { onConflict: "user_id,shortcode" },
  );
  if (saveErr) {
    console.error("saves upsert", saveErr);
    return json({ error: "db_error" }, 500);
  }

  // 5. Enqueue enrichment only on a genuine cache miss. The partial unique index
  //    (one live job per shortcode) absorbs duplicate enqueues.
  let enqueued = false;
  if (isNew) {
    const { error: jobErr } = await svc.from("jobs").insert({ shortcode });
    if (jobErr && jobErr.code !== "23505") console.error("jobs insert", jobErr);
    else enqueued = !jobErr;
  }

  // Kick the worker immediately so the post processes in seconds, not on the next cron
  // tick. Fire-and-forget; pg_cron is the backstop if this misses.
  if (enqueued) kickWorker();

  // already-parsed posts return their entries immediately (cache hit, zero AI).
  return json({ shortcode, cache_hit: !isNew, enqueued, parsed: !!existing?.parsed_at });
});

/** Fire-and-forget invoke of the worker (verify_jwt=false). Kept alive past the response. */
function kickWorker(): void {
  const url = `${Deno.env.get("SUPABASE_URL")}/functions/v1/worker`;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const p = fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey: anon, Authorization: `Bearer ${anon}` },
    body: "{}",
  }).catch((e) => console.warn("kickWorker failed", e));
  // EdgeRuntime.waitUntil keeps the request alive after we return the response.
  try {
    // deno-lint-ignore no-explicit-any
    (globalThis as any).EdgeRuntime?.waitUntil(p);
  } catch { /* not on Edge runtime — best effort */ }
}
