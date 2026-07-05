# Instagram Save & Smart-Archive — Build Spec & Implementation Prompt

> **For the coding agent:** This is the authoritative spec. The decisions in
> **§2 (Non-negotiables)** and **§17 (Anti-patterns)** are deliberate and battle-tested —
> do **not** "improve" them away. Where a model ID or price is quoted, **verify the current
> value at build time** (this market moves monthly). Build in the order of §16. Ask before
> deviating from the data model or the router design.

---

## 1. What we're building (one paragraph)

A personal app to **save Instagram posts/Reels via the iOS Share Sheet**, which then
**enriches, categorises, and archives** them into a searchable, faceted collection
("Foodspots → München → Streetfood", "Travel → NYC", "Recipes → Pasta", …). The system
extracts what's *in* the content (location, dish, cuisine, venue), resolves locations to
canonical places, and supports **hybrid semantic + geo search** so that searching
"Eisbachwelle" surfaces Munich content even when no saved post contains that word. AI cost
is kept near-zero by a **global parse cache** and a **complexity-aware model router**.

---

## 2. Non-negotiable architecture decisions

1. **Store flat entries with normalised facets — never a category tree.** Hierarchies
   ("Food → München → Streetfood") are *views* computed at query time by grouping facets,
   not a stored structure. The same entry appears under multiple lenses.
2. **One global parse, many personal saves.** Content is parsed **once per post**
   (keyed by Instagram shortcode) into a global cache; users link to it. A viral Reel
   shared by 100 users = 1 parse, served 100×.
3. **Signal *fusion*, not signal *selection*.** The LLM never decides "is the location in
   the video or the caption". We **collect all available signals into one context and
   extract once.** Robust to "sometimes here, sometimes there".
4. **Deterministic place resolution, not LLM judgement.** Extracted location *strings* go
   through a Places/Geocoding API → canonical `place_id` + coords + admin hierarchy.
   "LIC = Long Island City = Queens" is resolved in code, never by the model. This also
   gives free dedup.
5. **Complexity-aware routing with single-shot escalation.** Pick the right model tier
   **before** the first paid call. Escalate **at most once**, on the correct axis
   (more-signal *or* bigger-model). Hard cap: **2 paid model calls per item, ever.**
6. **Keys live server-side only.** No AI/scraper keys in the app binary. The Share
   Extension talks to *our* backend, never to a model API directly.
7. **Search symmetry.** Whatever resolution we run on a post at ingest, we run on the
   query at search time. That symmetry — not embeddings — is what connects a query to
   geographically-related content.

---

## 3. Stack

- **Client:** iOS app + **Share Extension** (SwiftUI/AppKit). Extension does the *minimum*.
- **Backend:** Supabase — Postgres + **pgvector** + Storage + Auth + Edge Functions.
- **Queue:** Supabase queue / a `jobs` table polled by an Edge Function worker.
- **Models (swappable via config — verify IDs/prices at build time):**
  - `FLASH_LITE = gemini-2.5-flash-lite`  — baseline (~$0.10/$0.40 per Mtok)
  - `FLASH      = gemini-2.5-flash`       — harder OCR / ambiguity (~$0.30/$2.50)
  - `PRO        = gemini-2.5-pro` (or `3.1-pro`) — landscape/landmark recognition, last resort
  - `EMBED      = <multilingual embedding model>` — **must match DE↔EN** (e.g. text-embedding-3-large,
    Gemini embedding, or Cohere multilingual — A/B them; do *not* pick an English-centric cheap model).
- **External:** a Places/Geocoding API (e.g. Google Places) for canonicalisation.

---

## 4. Data model (Postgres)

```sql
-- Canonical, deduped real-world places. Resolution target.
create table places (
  place_id      text primary key,        -- from Geocoding API
  name          text,
  lat           double precision,
  lng           double precision,
  neighborhood  text,
  city          text,
  admin_area    text,                     -- borough/region/state
  country       text,
  geom          geography(point)          -- for radius search (PostGIS optional)
);

-- Global content cache: ONE row per Instagram post, parsed once.
create table posts (
  shortcode     text primary key,         -- THE dedup key (from normalised URL)
  source_url    text not null,
  media_type    text,                     -- image | video | carousel
  raw_caption   text,                     -- never discard
  raw_hashtags  text[],
  location_tag  text,                      -- IG's own sticker/tag, often too coarse
  ai_summary    text,                      -- enriched, clean description (basis for embedding)
  parse_version int  not null default 1,   -- bump to batch-reparse old posts
  parsed_at     timestamptz
);

-- The unit of browse/search. 1..N per post (multi-spot Reels → N rows).
create table entries (
  id            uuid primary key default gen_random_uuid(),
  shortcode     text references posts(shortcode) on delete cascade,
  place_id      text references places(place_id),     -- nullable until resolved
  domain        text,                                  -- food | travel | recipe | ...
  item_type     text,                                  -- "sunset viewpoint", "ramen", ...
  title         text,
  note          text,                                  -- short useful detail ("7 train from Manhattan")
  facets        jsonb,                                  -- {cuisine, subtype, vibe, ...}
  specificity   text,                                   -- venue | neighborhood | city | unknown
  confidence    real,
  embed_text    text,                                   -- exact text that was embedded (enriched + geo)
  embedding     vector(<dim>)
);

-- Personal layer: user ↔ post. Many users → one post.
create table saves (
  user_id     uuid not null,
  shortcode   text references posts(shortcode),
  collection  text,
  notes       text,
  saved_at    timestamptz default now(),
  primary key (user_id, shortcode)         -- saving twice is idempotent
);

create index on entries using ivfflat (embedding vector_cosine_ops);
create index on entries using gin (facets);
create index on entries using gin (to_tsvector('simple', coalesce(title,'')||' '||coalesce(note,'')));
-- trigram index for rare proper nouns:
create extension if not exists pg_trgm;
create index on entries using gin (title gin_trgm_ops);
```

On save: upsert `posts` only if shortcode missing; always upsert `saves`. Facet
re-organisation by the user is **pure SQL over `entries`/`facets`** — never a new AI call.

---

## 5. Ingestion (Share Extension → backend)

The extension is dumb on purpose (Share Extensions have a ~120 MB memory ceiling and get
killed fast). It must **not** parse content or call any model.

1. Receive `public.url` (usual) or `public.image` from the Share Sheet.
2. **Normalise URL → shortcode** (see §6).
3. Read the user token from the **shared Keychain (App Group + Keychain Sharing)**.
4. `POST /save { shortcode, source_url, raw_image? }` to our backend.
5. Optimistically insert a local "pending" entry so it appears instantly; show "Saved ✓".
6. Backend enqueues an enrichment job (only if `posts.shortcode` is new) and returns.

---

## 6. URL → shortcode normalisation (the cache key)

```
normalise(url):
  strip query params (igsh, utm_*, hl, ...)
  strip www, trailing slash
  map /reel/{code}, /p/{code}, /tv/{code}  ->  {code}
  reject if not a valid IG post/reel URL    # validate before anything else
  return {code}
```

`instagram.com/reel/ABC123/?igsh=xyz` and `instagram.com/p/ABC123/` → both → `ABC123`.

---

## 7. Enrichment pipeline (worker, async)

Triggered only on **cache miss**. Runs in an Edge Function worker off the `jobs` queue.

```
1. cache lookup: SELECT * FROM posts WHERE shortcode = ?
     HIT  -> link save, DONE (zero AI cost)
     MISS -> continue
2. collect cheap signals            (§8, no paid calls)
3. route + extract                  (§9 — usually 1 paid call)
4. resolve each location string     (§11, deterministic Places API)
5. build embed_text + embed entries (§12)
6. write posts + entries (+ places) ; set parse_version, parsed_at
7. push via Realtime -> client swaps "pending" for the finished entries
```

Async so the share feels instant and a slow IG fetch never blocks the UI. Backfills /
re-parses (when `parse_version` bumps) run through the **Batch API (-50%)**.

---

## 8. Signal collection (fusion, cheap → expensive)

Gather everything available, label each by source, hand the *union* to extraction.
Cheap/structured signals first; the expensive ones are pulled **only on demand** (§9).

| # | Signal | Cost | Notes |
|---|--------|------|-------|
| 1 | Caption text | free | Usually the gold source (often contains "📍 <venue>"). |
| 2 | Hashtags | free | `#HunterSPointSouthPark` names the place directly. Underrated. |
| 3 | Location tag/sticker | free | Often only city-level; sometimes the exact venue. Separate field. |
| 4 | On-screen overlay (frames) | $$ | Needs frame sampling + vision. May be vague ("sunset spot NYC"). |
| 5 | Pinned creator comment | $$$ | The "comment SUNSET for the spot" pattern — address hidden in the creator's pinned comment. Separate fetch layer, fragile. |
| 6 | Audio transcript | $$ | If a voiceover names it. On-device `SFSpeechRecognizer` = $0; or API ~¢/min. |

**Conflict rule (give this to the model):** more specific wins. Precedence
`caption-pin > location-hashtag > location-tag > overlay > visual guess`. The model
reconciles; it does not choose a single source.

---

## 9. Model router — pre-decision + two-axis single-shot escalation  ⟵ centerpiece

Goal: **make the first paid call the right call.** Never step Flash-Lite → Flash → Pro
blindly.

### 9a. Pre-router (deterministic, ~free) — runs before any paid call

Decides tier, input mode, and frame count from the **cheap signals only**:

```
preRoute(signals) -> plan:
  # text alone resolves it -> cheapest path, often NO vision at all
  if caption has explicit place (📍 / address / venue) OR has location_hashtag:
      return { tier: FLASH_LITE, mode: TEXT_ONLY, frames: 0 }

  # vision needed but easy: clear text-overlay expected
  if media is single image with short place-mentioning caption:
      return { tier: FLASH_LITE, mode: IMAGE, frames: 1 }

  # vision-HARD up front: no usable text anywhere -> info must be purely visual,
  # or it's a landscape/landmark-recognition task -> skip the cheap tiers entirely
  if caption empty/vague AND no hashtags AND no location_tag:
      return { tier: PRO, mode: IMAGE_FRAMES, frames: k }    # e.g. identify NYC from skyline

  return { tier: FLASH_LITE, mode: IMAGE, frames: 1 }        # default
```

This alone kills most waste: easy posts go straight to Flash-Lite (or text-only, no vision),
and the genuinely visual-only ones skip Flash-Lite/Flash and go straight to Pro.

### 9b. Run extraction once

`result = extract(plan.tier, buildInputs(plan, signals))` — **forced JSON schema** on every
tier (§10). This is the first (and ideally only) paid model call.

### 9c. Quality gate

```
gate(result):
  if not valid_json(result):                          FAIL(FORMAT)
  if had_location_intent and specificity == UNKNOWN:  FAIL(LOCATION_UNRESOLVED)
  if confidence < THRESHOLD:                           FAIL(LOW_CONFIDENCE)
  if domain expects entities and entities empty:       FAIL(NO_ENTITIES)
  else                                                 PASS
```

### 9d. Single-shot escalation — pick the *axis*, not the next rung

The failure reason tells you whether you need **more signal** or a **bigger model**.
Choose the **cheapest** axis that addresses it. Escalate **once**, then stop.

| Gate reason | Axis | Action |
|-------------|------|--------|
| `LOCATION_UNRESOLVED` | **+ signal** | Pull pinned comment + location tag + 1–2 frames; **re-run same tier** (Flash-Lite). The info was missing from the input, not too hard. |
| `FORMAT` | cheap | Re-run same tier with strict/repair prompt (or Flash). |
| `LOW_CONFIDENCE` / `NO_ENTITIES` on visual content | **bigger model** | Jump to **Flash** (ambiguous OCR/dish) — or **Pro** directly if it's landscape/landmark. |
| Landscape/landmark recognition needed | **bigger model** | **Pro** (skip Flash). |

```
escalate(result, plan):
  if calls_used >= 2: return bestEffort(result)          # HARD CAP
  axis = pickAxis(result.gate_reason)
  if axis == ADD_SIGNAL:
      newInputs = plan.inputs + {pinned_comment, location_tag, frames:2}
      target    = plan.tier                              # often NO model upgrade
  else: # BIGGER_MODEL
      target    = (result.gate_reason == LANDSCAPE) ? PRO : FLASH
      newInputs = plan.inputs (+frames if PRO)
  r2 = extract(target, newInputs)
  return gate(r2)==PASS ? r2 : bestEffort(r2)            # never a 3rd paid call
```

**`bestEffort`** = persist what we have, set `specificity` honestly (e.g. `city`), flag for
optional manual fix. We store "city-level, spot unknown" rather than hallucinate a venue.

Because of the global cache, every item is paid **at most twice ever**, then served free
forever. The router exists so that's almost always *once*.

---

## 10. Extraction output contract (forced JSON schema, all tiers)

One post may yield multiple entries (multi-spot Reel). The model returns:

```json
{
  "media_summary": "clean enriched description, no emojis/CTA/hashtag noise",
  "entries": [
    {
      "domain": "travel",
      "item_type": "sunset/skyline viewpoint",
      "title": "Hunter's Point South Park",
      "location_string": "Hunter's Point South Park, Long Island City, Queens, New York",
      "specificity": "venue",            // venue | neighborhood | city | unknown
      "note": "short ferry or 7 train from Manhattan",
      "facets": { "subtype": "sunset", "vibe": "waterfront" },
      "confidence": 0.93
    }
  ]
}
```

`location_string` is a **string for the geocoder** (§11) — the model does *not* invent
`place_id`/coords. Use Gemini/Claude structured-output / function-calling so the schema is
guaranteed regardless of tier.

---

## 11. Place resolution (deterministic)

For each `entries[].location_string`:

```
resolvePlace(str):
  hit = Places/Geocoding API (str)
  upsert places(place_id, name, lat, lng, neighborhood, city, admin_area, country)
  entry.place_id = hit.place_id
```

Resolves aliases ("LIC"→Long Island City→Queens), gives canonical facets, and **dedupes**:
two posts naming the same spot differently converge on one `place_id`.

---

## 12. Embedding + indexing

- **Embed the enriched text, not the raw caption.** Build `embed_text` per entry from:
  `media_summary` + `item_type` + `title` + **resolved geo terms** ("München, Englischer
  Garten") + key facets. Clean, dense, geo-aware.
- Putting resolved place/city names *into* `embed_text` is what lets the vector itself carry
  geography.
- Model: **multilingual** (`EMBED`). DE query ↔ EN content must match. This is the one place
  to optimise for quality, not price (embeddings are nearly free).

---

## 13. Search — hybrid, with query↔ingest symmetry

Run **the same place resolution on the query** that you ran on posts. Three signals,
fused with Reciprocal Rank Fusion (or weighted score):

```
search(q):
  geo = resolvePlace(q)        # SAME Places API as ingest
        # fallback if geocoder doesn't know the POI:
        #   one tiny LLM step "Eisbachwelle = surf spot in Munich" -> geocode "Munich"
  results_lexical = FTS + trigram over entries(title, note, hashtags)   # exact rare proper nouns
  results_vector  = pgvector cosine over entries.embedding(embed(q))    # paraphrase / fuzzy / cross-lingual
  results_geo     = entries WHERE place.city = geo.city OR ST_DWithin(geom, geo, R)
  return fuse(results_lexical, results_vector, results_geo)
```

**Worked example — query "Eisbachwelle":**
- `resolvePlace` → Munich / Englischer Garten / coords.
- Munich food & sunset Reels surface via the **geo signal** (none of them say "Eisbachwelle").
- An actual Eisbachwelle Reel ranks top via **FTS** (exact rare token — where vectors are weak).
- "urban surfing" phrasing still matches via the **vector** signal.

Lexical is essential precisely because embeddings underperform on exact rare proper nouns.

---

## 14. Security

- **No keys client-side.** AI + scraper keys live only in the backend/Edge Functions.
- Share Extension reads the user token from the **shared Keychain (App Group + Keychain
  Sharing)** and calls **our** backend.
- **RLS:** `saves` readable/writable only by owner; `posts`/`entries`/`places` global-read,
  **service-role write only** (the worker writes them).
- **Per-user rate limit** on `/save` and the enrich endpoint — even solo, so a bug can't run
  up the bill. The cache is the primary cost guard regardless.
- **Validate** the URL is a real IG post/reel before any work.

---

## 15. Cost guards (in priority order)

1. **Global parse cache** — by far the biggest lever (most "new" saves are cache hits).
2. **Pre-router** — first call is usually the right (cheapest viable) tier; no staircase.
3. **2-call hard cap** per item.
4. **Batch API (-50%)** for all backfills and `parse_version` re-parses.
5. **Text-only mode** when the caption alone resolves a post (skip vision entirely).
6. **Reorg = SQL only.** Re-categorising never calls a model.

At personal volume + cache, total model spend should be a few € / month or less; optimise
for **extraction accuracy**, because a wrong extraction is cached and served forever.

---

## 16. Build order (milestones)

1. **Data model + RLS** (§4, §14).
2. **Save path:** Share Extension → `/save` → `posts`/`saves` upsert + job enqueue (§5–6).
   Stub enrichment. Verify dedup and idempotent saves.
3. **Cheap-signal extraction:** caption + hashtags + location tag → Flash-Lite text-only →
   `entries`. (Most posts resolve here.) (§8, §10)
4. **Place resolution** + `places` dedup (§11).
5. **Embeddings + hybrid search** with query↔ingest symmetry (§12–13). Ship the
   "Eisbachwelle" test as an acceptance check.
6. **Router + escalation** (§9): pre-router, quality gate, two-axis single-shot escalation,
   frame sampling, pinned-comment fetch, Pro tier for landscapes.
7. **Faceted browse UI** (views over facets; multi-lens).
8. **Batch re-parse** harness on `parse_version`.

Ship 1–5 first — it's a working product. 6 is the cost/quality optimisation layer.

---

## 17. Anti-patterns — do NOT do these

- ❌ Store categories as a tree. (Facets + views only.)
- ❌ Let the LLM choose *which source* the location is in. (Fuse all signals; extract once.)
- ❌ Resolve place aliases / "is München = Munich" in the LLM. (Geocoding API, deterministic.)
- ❌ Staircase models Flash-Lite → Flash → Pro on every hard item. (Pre-route; escalate once on the right axis; 2-call cap.)
- ❌ Put any model/scraper key in the app binary or call a model API from the client.
- ❌ Embed the raw caption (emojis, hashtags, "save this!"). (Embed the enriched, geo-augmented text.)
- ❌ Use an English-centric cheap embedding model. (Multilingual, DE↔EN.)
- ❌ Re-run AI when the user re-organises. (SQL over stored facets.)
- ❌ Hallucinate a venue when unresolved. (Store honest `specificity`, flag for manual.)
```
