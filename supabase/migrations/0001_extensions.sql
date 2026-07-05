-- Extensions required by the schema.
-- (spec §4, §13) — verify availability on your Supabase plan at build time.

create extension if not exists "pgcrypto";   -- gen_random_uuid()
create extension if not exists vector;        -- pgvector: entries.embedding
create extension if not exists pg_trgm;       -- trigram index for rare proper nouns
create extension if not exists postgis;       -- places.geom + ST_DWithin radius search
