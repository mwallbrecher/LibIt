-- Core data model (spec §4). Do NOT "improve" this shape (spec §2, §17):
--   * flat entries + facet views, never a category tree
--   * one global parse per post (shortcode is THE dedup key)
--   * places are the canonical resolution target (deterministic dedup)
--
-- EMBEDDING DIMENSION IS LOCKED HERE.
-- entries.embedding is vector(1536). This MUST match the output dimension requested
-- from the embedding model (gemini-embedding-001 supports Matryoshka truncation to 1536).
-- Changing it later requires a re-embed of every row + an ivfflat index rebuild.

-- Canonical, deduped real-world places. Resolution target (§11).
create table places (
  place_id      text primary key,            -- from Geocoding API
  name          text,
  lat           double precision,
  lng           double precision,
  neighborhood  text,
  city          text,
  admin_area    text,                         -- borough/region/state
  country       text,
  geom          geography(point)              -- for radius search (ST_DWithin)
);

-- Global content cache: ONE row per Instagram post, parsed once (§2.2).
create table posts (
  shortcode     text primary key,             -- THE dedup key (from normalised URL, §6)
  source_url    text not null,
  media_type    text,                         -- image | video | carousel
  raw_caption   text,                         -- never discard
  raw_hashtags  text[],
  location_tag  text,                         -- IG's own sticker/tag, often too coarse
  ai_summary    text,                         -- enriched clean description (basis for embedding)
  parse_version int  not null default 1,      -- bump to batch-reparse old posts (§7, §15.4)
  parsed_at     timestamptz
);

-- The unit of browse/search. 1..N per post (multi-spot Reels → N rows).
create table entries (
  id            uuid primary key default gen_random_uuid(),
  shortcode     text references posts(shortcode) on delete cascade,
  place_id      text references places(place_id),   -- nullable until resolved
  domain        text,                                -- food | travel | recipe | ...
  item_type     text,                                -- "sunset viewpoint", "ramen", ...
  title         text,
  note          text,                                -- short useful detail ("7 train from Manhattan")
  facets        jsonb,                               -- {cuisine, subtype, vibe, ...}
  specificity   text,                                -- venue | neighborhood | city | unknown
  confidence    real,
  embed_text    text,                                -- exact text that was embedded (enriched + geo)
  embedding     vector(1536)
);

-- Personal layer: user ↔ post. Many users → one post (§2.2).
create table saves (
  user_id     uuid not null,
  shortcode   text references posts(shortcode),
  collection  text,
  notes       text,
  saved_at    timestamptz default now(),
  primary key (user_id, shortcode)            -- saving twice is idempotent
);
