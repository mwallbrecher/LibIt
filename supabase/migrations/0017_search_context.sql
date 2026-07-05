-- Smart-search enrichment (the project's north star).
--   entries.search_context : retrieval hooks the AI generates at ingest — the situations/
--                             needs a spot answers ("hot weather", "sunset drinks", …).
--                             Generated ONCE in the existing extraction call, cached forever.
--   places.types           : Google Place types (rooftop_bar, park, …) — ride the Places
--                             call we already make; deterministic context fallback.

alter table entries add column if not exists search_context text[];
alter table places  add column if not exists types text[];

-- NOTE: no expression index over search_context — array_to_string isn't IMMUTABLE, and at
-- personal volume the lexical scan below is cheap without one.

-- Rebuild hybrid_search: lexical leg now includes search_context.
create or replace function hybrid_search(
  p_query     text,
  p_embedding text,
  p_city      text,
  p_lng       double precision,
  p_lat       double precision,
  p_radius    double precision default 2000,
  p_limit     int default 30
)
returns table (
  id uuid, shortcode text, place_id text, domain text, item_type text,
  title text, note text, facets jsonb, specificity text, confidence real, score double precision
)
language sql stable
as $$
  with
  lexical as (
    select e.id, row_number() over (
             order by ts_rank(
               to_tsvector('simple', coalesce(e.title,'') || ' ' || coalesce(e.note,'') || ' ' ||
                 coalesce(array_to_string(e.search_context, ' '), '')),
               websearch_to_tsquery('simple', p_query)) desc,
             similarity(coalesce(e.title,''), p_query) desc) as rnk
    from entries e
    where p_query is not null and p_query <> ''
      and (to_tsvector('simple', coalesce(e.title,'') || ' ' || coalesce(e.note,'') || ' ' ||
             coalesce(array_to_string(e.search_context, ' '), ''))
             @@ websearch_to_tsquery('simple', p_query)
           or e.title % p_query)
    limit 50
  ),
  vec as (
    select e.id, row_number() over (order by e.embedding <=> p_embedding::vector) as rnk
    from entries e
    where p_embedding is not null and e.embedding is not null
    order by e.embedding <=> p_embedding::vector
    limit 50
  ),
  geo as (
    select e.id, row_number() over (
             order by case
               when pl.geom is not null and p_lat is not null
               then st_distance(pl.geom, st_setsrid(st_makepoint(p_lng, p_lat), 4326)::geography)
               else 0 end) as rnk
    from entries e
    join places pl on pl.place_id = e.place_id
    where (p_city is not null and pl.city ilike p_city)
       or (p_lat is not null and pl.geom is not null
           and st_dwithin(pl.geom, st_setsrid(st_makepoint(p_lng, p_lat), 4326)::geography, p_radius))
    limit 50
  )
  select e.id, e.shortcode, e.place_id, e.domain, e.item_type, e.title, e.note,
         e.facets, e.specificity, e.confidence,
         coalesce(1.0/(60 + l.rnk), 0)
       + coalesce(1.0/(60 + v.rnk), 0)
       + coalesce(1.0/(60 + g.rnk), 0) as score
  from entries e
  left join lexical l on l.id = e.id
  left join vec     v on v.id = e.id
  left join geo     g on g.id = e.id
  where l.id is not null or v.id is not null or g.id is not null
  order by score desc
  limit p_limit;
$$;
