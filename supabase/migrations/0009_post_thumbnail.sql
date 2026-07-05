-- Client-provided post signals. The iOS app fetches Instagram's Open Graph data on-device
-- (residential IP) and sends it with /save; the backend stores it instead of scraping from
-- its blocked datacenter IP. raw_caption/raw_hashtags/media_type already exist; add thumbnail.

alter table posts add column if not exists thumbnail_url text;
