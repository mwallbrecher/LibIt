// POST /place — manual location correction (keys stay server-side, spec §14).
//   { "action": "search", "q": "le coucou new york" }      → { candidates: [...] }
//   { "action": "fix", "entry_id": "...", "place_id": "..." } → { ok, place }
//
// A fix is a GLOBAL correction (a right address is right for everyone) — it updates
// entries.place_id. We require the caller to have saved the post, as a light guard.

import { json, preflight } from "../_shared/http.ts";
import { getUserId, serviceClient, userClient } from "../_shared/db.ts";
import { extractAddress, resolveAddress, resolveByPlaceId, searchCandidates } from "../_shared/places.ts";

interface Tagged { handle: string; name?: string; bio?: string }

/** Fire-and-forget worker kick (verify_jwt=false), kept alive past the response. */
function kickWorker(): void {
  const url = `${Deno.env.get("SUPABASE_URL")}/functions/v1/worker`;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const p = fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey: anon, Authorization: `Bearer ${anon}` },
    body: "{}",
  }).catch((e) => console.warn("kickWorker", e));
  try {
    // deno-lint-ignore no-explicit-any
    (globalThis as any).EdgeRuntime?.waitUntil(p);
  } catch { /* not on Edge runtime */ }
}

// Best-matching tagged account for an unresolved spot title (by token overlap), or the
// only one if there's a single tag.
function bestBio(title: string, tagged: Tagged[]): Tagged | null {
  const tok = (s: string) =>
    new Set(s.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 1));
  const t = tok(title);
  let best: Tagged | null = null, score = 0;
  for (const a of tagged) {
    const n = tok(`${a.handle} ${a.name ?? ""}`);
    let shared = 0;
    for (const w of t) if (n.has(w)) shared++;
    const s = t.size ? shared / t.size : 0;
    if (s > score) { score = s; best = a; }
  }
  return score >= 0.34 ? best : (tagged.length === 1 ? tagged[0] : null);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return preflight();
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const userId = await getUserId(req);
  if (!userId) return json({ error: "unauthorized" }, 401);

  let body: {
    action?: string;
    q?: string;
    title?: string;
    entry_id?: string;
    place_id?: string;
    shortcode?: string;
    tagged?: Tagged[];
  };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }

  if (body.action === "search") {
    const q = (body.q ?? "").trim();
    if (!q) return json({ error: "missing q" }, 400);
    return json({ candidates: await searchCandidates(q) });
  }

  if (body.action === "fix") {
    if (!body.entry_id || !body.place_id) return json({ error: "missing entry_id/place_id" }, 400);
    const svc = serviceClient();

    // The entry exists, and the caller saved its post (ownership guard).
    const { data: entry } = await svc.from("entries").select("shortcode")
      .eq("id", body.entry_id).maybeSingle();
    if (!entry) return json({ error: "entry_not_found" }, 404);
    const { data: save } = await userClient(req).from("saves").select("shortcode")
      .eq("shortcode", entry.shortcode).maybeSingle();
    if (!save) return json({ error: "forbidden" }, 403);

    const place = await resolveByPlaceId(body.place_id);
    if (!place.place_id) return json({ error: "resolve_failed" }, 422);

    const { error } = await svc.from("entries")
      .update({ place_id: place.place_id, needs_review: false })
      .eq("id", body.entry_id);
    if (error) return json({ error: "db_error" }, 500);
    return json({ ok: true, place });
  }

  // Fallback enrichment: client supplies tagged-account bios; we try to resolve the post's
  // UNRESOLVED spots from an address in a matching bio (no name gate — addresses won't match
  // venue names). Only touches entries that have no place_id.
  if (body.action === "tagged") {
    const shortcode = body.shortcode;
    const tagged = body.tagged ?? [];
    if (!shortcode) return json({ error: "missing shortcode" }, 400);
    const svc = serviceClient();
    const { data: save } = await userClient(req).from("saves").select("shortcode")
      .eq("shortcode", shortcode).maybeSingle();
    if (!save) return json({ error: "forbidden" }, 403);

    await svc.from("posts").update({ tagged }).eq("shortcode", shortcode);
    const { data: unresolved } = await svc.from("entries")
      .select("id,title").eq("shortcode", shortcode).is("place_id", null);

    let resolved = 0;
    for (const e of unresolved ?? []) {
      const match = bestBio(e.title ?? "", tagged);
      const addr = match?.bio ? extractAddress(match.bio) : null;
      if (!addr) continue;
      const place = await resolveAddress(addr);
      if (place.place_id) {
        await svc.from("entries").update({ place_id: place.place_id, needs_review: false })
          .eq("id", e.id);
        resolved++;
      }
    }
    return json({ resolved });
  }

  // Retry a failed/stuck save: reset it and re-enqueue.
  if (body.action === "retry") {
    const shortcode = body.shortcode;
    if (!shortcode) return json({ error: "missing shortcode" }, 400);
    const svc = serviceClient();
    const { data: save } = await userClient(req).from("saves").select("shortcode")
      .eq("shortcode", shortcode).maybeSingle();
    if (!save) return json({ error: "forbidden" }, 403);

    await svc.from("entries").delete().eq("shortcode", shortcode);
    await svc.from("jobs").delete().eq("shortcode", shortcode); // drop old failed/running rows
    await svc.from("posts").update({ parsed_at: null, parse_error: null, parse_calls: 0 })
      .eq("shortcode", shortcode);
    await svc.from("jobs").insert({ shortcode });
    kickWorker();
    return json({ ok: true });
  }

  // Manual salvage: user picks a place for a post that couldn't be resolved automatically.
  if (body.action === "manual") {
    const { shortcode, place_id, title } = body;
    if (!shortcode || !place_id) return json({ error: "missing shortcode/place_id" }, 400);
    const svc = serviceClient();
    const { data: save } = await userClient(req).from("saves").select("shortcode")
      .eq("shortcode", shortcode).maybeSingle();
    if (!save) return json({ error: "forbidden" }, 403);

    const place = await resolveByPlaceId(place_id);
    if (!place.place_id) return json({ error: "resolve_failed" }, 422);
    await svc.from("entries").insert({
      shortcode, place_id: place.place_id, domain: "other", item_type: "place",
      title: title ?? place.name ?? "Saved place", specificity: "venue",
      confidence: 1, needs_review: false,
    });
    // Post is now usable → leaves the failed state.
    await svc.from("posts").update({ parsed_at: new Date().toISOString(), parse_error: null })
      .eq("shortcode", shortcode);
    return json({ ok: true, place });
  }

  return json({ error: "unknown_action" }, 400);
});
