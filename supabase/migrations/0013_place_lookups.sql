-- Place lookup cache (spec §15 — cache is the biggest cost lever).
-- Maps a normalized location string → an already-resolved place_id, so a venue resolved by
-- ANY user/post is reused without another Places API call (and no repeat photo charge).
-- Global by design, like posts/entries/places.

create table place_lookups (
  query      text primary key,                                  -- normalized location_string
  place_id   text references places(place_id) on delete cascade,
  created_at timestamptz not null default now()
);

alter table place_lookups enable row level security;  -- service-role only (worker writes)
