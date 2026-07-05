-- Richer place details from the Places API (shown on spot cards).
alter table places add column if not exists rating       real;
alter table places add column if not exists rating_count int;
alter table places add column if not exists price_level  text;   -- "$".."$$$$" / "Free"
alter table places add column if not exists hours        text[]; -- weekday descriptions
alter table places add column if not exists maps_uri     text;   -- Google Maps deep link
alter table places add column if not exists photo_url    text;   -- Google-hosted photo (key-free)
