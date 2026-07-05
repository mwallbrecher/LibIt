-- Indexes (spec §4). Three search signals + geo (§13).

-- Vector similarity (cosine). ivfflat needs ANALYZE + data to build good lists;
-- tune `lists` ~ sqrt(rowcount) once the table has volume.
create index entries_embedding_ivfflat
  on entries using ivfflat (embedding vector_cosine_ops) with (lists = 100);

-- Facet filtering / faceted browse views (§7, §17).
create index entries_facets_gin on entries using gin (facets);

-- Full-text search over the human-readable fields (§13 lexical signal).
create index entries_fts_gin
  on entries using gin (to_tsvector('simple', coalesce(title,'') || ' ' || coalesce(note,'')));

-- Trigram index for rare proper nouns where vectors are weak (§13).
create index entries_title_trgm on entries using gin (title gin_trgm_ops);

-- Geo radius search (§13 geo signal).
create index places_geom_gist on places using gist (geom);

-- Lookups by post.
create index entries_shortcode on entries (shortcode);
create index saves_shortcode on saves (shortcode);
