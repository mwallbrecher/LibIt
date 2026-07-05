-- Row Level Security (spec §14).
--   saves                 : owner-only read/write
--   posts/entries/places  : global-read, service-role write only (the worker writes them)
--
-- The service_role key bypasses RLS entirely, so the worker (running with service_role)
-- can write posts/entries/places. We add NO write policies for anon/authenticated on
-- those tables, so RLS denies their writes by default.

alter table saves   enable row level security;
alter table posts   enable row level security;
alter table entries enable row level security;
alter table places  enable row level security;

-- saves: owner-only. auth.uid() is the authenticated user (§14).
create policy saves_select_own on saves
  for select using (auth.uid() = user_id);
create policy saves_insert_own on saves
  for insert with check (auth.uid() = user_id);
create policy saves_update_own on saves
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy saves_delete_own on saves
  for delete using (auth.uid() = user_id);

-- Global-read for the shared content layer; no client write policies (service_role only).
create policy posts_read_all   on posts   for select using (true);
create policy entries_read_all on entries for select using (true);
create policy places_read_all  on places  for select using (true);
