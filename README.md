# LibIt — Instagram Save & Smart-Archive

Save Instagram posts/Reels via the iOS Share Sheet → enrich, categorise, and archive into
a faceted, hybrid (semantic + geo) searchable collection. AI cost held near-zero by a global
parse cache + complexity-aware model router.

See [`ig-archive-build-spec.md`](./ig-archive-build-spec.md) for the authoritative design.
Implementation plan: `~/.claude/plans/review-the-md-file-soft-stardust.md`.

## Layout

```
supabase/migrations   SQL schema, indexes, RLS, jobs queue (M1)
supabase/functions    Edge Functions: /save, /worker, /search
supabase/functions/_shared   the pipeline modules (normalise, fetch, signals, router, extract, places, embed, search)
ios                   SwiftUI app + dumb Share Extension (XcodeGen)
```

## Backend setup (local)

```bash
# 1. Install the Supabase CLI, then in repo root:
supabase init          # generates supabase/config.toml (keeps existing migrations)
supabase start         # local Postgres + Auth + Storage
supabase db reset      # applies migrations in supabase/migrations

# 2. Secrets (server-side only — see .env.example)
cp .env.example .env   # fill in keys
supabase functions serve --env-file .env

# 3. Drive the pipeline with a seed shortcode before wiring iOS:
curl -X POST http://localhost:54321/functions/v1/save \
  -H "Authorization: Bearer <user-jwt>" -H "Content-Type: application/json" \
  -d '{"source_url":"https://www.instagram.com/reel/ABC123/"}'
```

## Running the worker

The worker drains the `jobs` queue. Invoke it on a schedule (it processes a batch per call):

```bash
# locally, after enqueuing a save:
curl -X POST http://localhost:54321/functions/v1/worker -H "Authorization: Bearer <service-or-user-jwt>"

# in prod: schedule with pg_cron (every minute) to call the worker function via pg_net,
# or an external cron hitting the function URL.
```

## Acceptance tests (plan verification)

1. **Dedup/idempotency:** `POST /save` the same reel twice → one `posts` row, one `saves`
   row, exactly one `jobs` row. A second user saving it adds a `saves` row, no new job.
2. **Cheap path:** a caption containing `📍 <venue>` → one text-only Flash-Lite call →
   `entries.specificity = 'venue'`.
3. **Place dedup:** entries whose `location_string` is "LIC" vs "Long Island City" resolve
   to the **same** `places.place_id`.
4. **Search symmetry (the §13 test):**
   ```bash
   curl -X POST .../functions/v1/search -H "Authorization: Bearer <jwt>" \
     -H "Content-Type: application/json" -d '{"q":"Eisbachwelle"}'
   ```
   Munich content surfaces via **geo**, an actual Eisbachwelle reel tops via **FTS**,
   "urban surfing" phrasing matches via **vector**.

## Router (M6, built)

`worker/index.ts` step 3 calls `route()` in `_shared/router.ts`:
- **preRoute** (§9a): explicit place → Flash-Lite text-only; no text anywhere → Pro
  IMAGE_FRAMES; else Flash-Lite single-image.
- **gate** (§9c): FORMAT / LOCATION_UNRESOLVED / LOW_CONFIDENCE / NO_ENTITIES / PASS.
- **escalate** (§9d): single-shot on the right axis — `ADD_SIGNAL` (Tier-B comments +
  frames, same tier), `REPAIR` (same tier), or `BIGGER_MODEL` (Flash, or Pro for landmark).
  **Hard cap 2 paid calls/item**; else best-effort → `entries.needs_review = true`.

**Tier-B fetch** (comments + frames) is delegated via `TIER_B_FETCH_URL` (the Edge runtime
can't run ffmpeg). Point it at your own authed-session container or a managed scraper; leave
unset to disable (router falls back to best-effort). Fires only on rare escalations.

## Not yet built (per plan)

- **M7–8:** faceted browse views (SQL over `facets`) + Batch-API re-parse on `parse_version`.

## Embedding dimension

`entries.embedding` is locked to **`vector(1536)`** (see `0002_tables.sql`). It must match
`EMBED_DIM`. Changing it means re-embedding every row + rebuilding the ivfflat index.

## Cost guards (spec §15)

Global parse cache → pre-router → 2-call hard cap → Batch API for re-parses → text-only mode
→ reorg is SQL only. Most "new" saves are cache hits and cost **zero** AI.
