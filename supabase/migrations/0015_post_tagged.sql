-- Tagged-account bios (client fetches the @handle profiles on-device, residential IP).
-- Fed to the model as an extra resolution signal — a venue account's bio often holds the
-- address the caption omits.  [{ handle, name, bio }]
alter table posts add column if not exists tagged jsonb;
