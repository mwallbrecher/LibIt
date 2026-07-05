// POST /search  (spec §13)  { "q": "Eisbachwelle", "limit": 30 }
//
// Hybrid lexical + vector + geo with query↔ingest symmetry. Auth required so we only ever
// run for a signed-in user; results are global content (RLS allows global read of entries).

import { json, preflight } from "../_shared/http.ts";
import { getUserId } from "../_shared/db.ts";
import { search } from "../_shared/search_core.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return preflight();
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const userId = await getUserId(req);
  if (!userId) return json({ error: "unauthorized" }, 401);

  let body: { q?: string; limit?: number };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  const q = (body.q ?? "").trim();
  if (!q) return json({ error: "missing q" }, 400);

  try {
    const hits = await search(q, Math.min(body.limit ?? 30, 100));
    return json({ q, hits });
  } catch (e) {
    console.error("search error", e);
    return json({ error: "search_failed" }, 500);
  }
});
