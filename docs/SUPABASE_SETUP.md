# Supabase setup

Two phases: **local** (fast iteration with Docker) and **cloud** (deploy). Do local first.

---

## 0. Install the CLI + Docker

```bash
brew install supabase/tap/supabase     # macOS
supabase --version
# Docker Desktop must be running for `supabase start`.
```

---

## 1. Local stack

From the repo root (`supabase/` + `supabase/migrations/` already exist):

```bash
supabase init        # creates supabase/config.toml; keeps existing migrations. Say "N" to extras.
supabase start       # boots Postgres, Auth (GoTrue), Storage, Studio, the API gateway
```

`supabase start` prints local credentials — **save these**:

```
API URL:        http://127.0.0.1:54321
DB URL:         postgresql://postgres:postgres@127.0.0.1:54322/postgres
Studio URL:     http://127.0.0.1:54323
anon key:       eyJ...        ← public, goes in the iOS app
service_role:   eyJ...        ← SECRET, server-side only
```

Apply the schema (migrations `0001`–`0008`):

```bash
supabase db reset    # drops + recreates the local DB and runs every migration in order
```

Open Studio (`:54323`) → Table editor to confirm `places / posts / entries / saves / jobs`
exist and RLS is on.

> Extensions: the migrations `create extension … vector, pg_trgm, postgis`. These ship with
> the Supabase Postgres image, so `db reset` just works locally.

---

## 2. Secrets for Edge Functions

```bash
cp .env.example .env     # fill GEMINI_API_KEY, GOOGLE_PLACES_KEY, (optional) TIER_B_*
```

**Do NOT put `SUPABASE_URL` / `SUPABASE_*_KEY` in the functions' runtime secrets on cloud** —
Supabase injects those automatically. For *local* `functions serve` you pass them via the
env file; the values are the ones `supabase start` printed.

Local `.env` needs at minimum:

```
SUPABASE_URL=http://127.0.0.1:54321
SUPABASE_SERVICE_ROLE_KEY=<service_role from step 1>
SUPABASE_ANON_KEY=<anon from step 1>
GEMINI_API_KEY=...
GOOGLE_PLACES_KEY=...
EMBED_DIM=1536
```

Serve the functions:

```bash
supabase functions serve --env-file .env
# save:   http://127.0.0.1:54321/functions/v1/save
# worker: http://127.0.0.1:54321/functions/v1/worker
# search: http://127.0.0.1:54321/functions/v1/search
```

---

## 3. Get a test user + JWT

`/save` and `/search` require a logged-in user. Create one against local Auth:

```bash
ANON=<anon key>
curl -s -X POST 'http://127.0.0.1:54321/auth/v1/signup' \
  -H "apikey: $ANON" -H "Content-Type: application/json" \
  -d '{"email":"me@test.dev","password":"password123"}' | jq -r .access_token
```

Use that `access_token` as `Authorization: Bearer …`.

---

## 4. Drive the pipeline (the §16 acceptance path)

```bash
JWT=<access_token>

# 4a. Save a reel  → upserts posts/saves, enqueues a job
curl -X POST 'http://127.0.0.1:54321/functions/v1/save' \
  -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -d '{"source_url":"https://www.instagram.com/reel/ABC123/?igsh=x"}'

# 4b. Run the worker (drains a batch: fetch → route → extract → resolve → embed)
curl -X POST 'http://127.0.0.1:54321/functions/v1/worker' -H "Authorization: Bearer $JWT"

# 4c. Search (hybrid lexical + vector + geo, query↔ingest symmetry)
curl -X POST 'http://127.0.0.1:54321/functions/v1/search' \
  -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -d '{"q":"Eisbachwelle"}'
```

Inspect results in Studio: `posts.parsed_at` set, `posts.parse_calls` (1 = single-shot
router win), `entries` populated, `places` deduped.

---

## 5. Cloud deploy

```bash
# Create (or use an existing) project, then link:
supabase link --project-ref <your-project-ref>

# Push schema to the remote DB:
supabase db push

# Function secrets (NOT the SUPABASE_* ones — those are auto-injected):
supabase secrets set GEMINI_API_KEY=... GOOGLE_PLACES_KEY=... EMBED_DIM=1536
# optional: supabase secrets set TIER_B_FETCH_URL=... TIER_B_FETCH_TOKEN=...

# Deploy. save/search verify the user JWT (default). worker is machine-invoked:
supabase functions deploy save
supabase functions deploy search
supabase functions deploy worker --no-verify-jwt   # lock down via cron secret (step 6)
```

Enable email auth in the dashboard (Authentication → Providers).

---

## 6. Schedule the worker (pg_cron + pg_net)

In the SQL editor (or a new migration), enable the extensions and schedule a drain every
minute. Store the service-role key in Vault, don't inline it.

```sql
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.schedule('drain-jobs', '* * * * *', $$
  select net.http_post(
    url     := 'https://<project-ref>.functions.supabase.co/worker',
    headers := jsonb_build_object('Authorization', 'Bearer ' || current_setting('app.worker_token'))
  );
$$);
```

(Alternatively call the worker right after enqueue from `/save` for lower latency.)

---

## 7. Point the iOS app at the backend

Edit `ios/Shared/AppConfig.swift` and `ios/Shared/AppConfig+Supabase.swift`:

```swift
static let backendBaseURL = URL(string: "https://<project-ref>.functions.supabase.co")!  // or http://127.0.0.1:54321/functions/v1 for local
static let supabaseURL     = URL(string: "https://<project-ref>.supabase.co")!
static let supabaseAnonKey = "<anon key>"
```

Then: `cd ios && xcodegen generate && open LibIt.xcodeproj`. Set your Apple Developer team
on both targets (App Group + Keychain Sharing need a real team to provision).

---

## Google Cloud (place resolution)

`GOOGLE_PLACES_KEY` must belong to a project with the **Geocoding API enabled** and a
**billing account** linked, or geocoding returns `REQUEST_DENIED` and every `entries.place_id`
stays null (geo-search won't work). Enable it: Cloud Console → APIs & Services → Library →
"Geocoding API" → Enable. If the key is restricted, add Geocoding API to its allowlist.

## Instagram fetch (client-side)

Instagram login-walls datacenter IPs, so the **backend cannot scrape**. The iOS app fetches
the Open Graph caption/thumbnail **on-device** (residential IP) and sends it with `/save`
(`ios/Shared/InstagramOG.swift`). The worker reads those stored signals; it does not scrape.
For server-side backfills there is a best-effort fallback fetch, but it will usually be
blocked — re-parses rely on the caption already stored on the post row.

## Troubleshooting

- **`vector`/`postgis` missing on cloud** → enable under Database → Extensions, then `db push`.
- **ivfflat search returns nothing** → the index needs rows + `ANALYZE`; for tiny datasets
  cosine still works via seq scan. Tune `lists` once you have volume (see `0003_indexes.sql`).
- **`embedding` insert error** → confirm `EMBED_DIM` (1536) matches `vector(1536)` in
  `0002_tables.sql`; a mismatch rejects the insert.
- **Tier-B never fires** → expected; it's only hit on router escalations and is disabled
  until `TIER_B_FETCH_URL` is set.
```
