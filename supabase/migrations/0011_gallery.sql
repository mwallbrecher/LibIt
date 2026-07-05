-- Gallery support: popularity counts + permanent thumbnails.

-- Likes/comments parsed from the post's Open Graph data (client OG fetch). Drives the
-- "Most Popular" tab. (Reel play counts aren't reliably exposed; likes are.)
alter table posts add column if not exists likes_count    int;
alter table posts add column if not exists comments_count int;

-- Public bucket for re-hosted thumbnails. Instagram CDN URLs expire, so the worker
-- downloads og:image and stores it here permanently. Public bucket => public read;
-- the service-role worker writes.
insert into storage.buckets (id, name, public)
  values ('thumbnails', 'thumbnails', true)
  on conflict (id) do nothing;
