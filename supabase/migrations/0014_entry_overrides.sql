-- Per-user spot hide: remove a single spot from YOUR gallery without touching the global
-- entry (same model as post delete). Location *fixes* are global corrections (a right
-- address is right for everyone) and update entries.place_id directly via the /place fn.

create table entry_overrides (
  user_id  uuid not null,
  entry_id uuid not null references entries(id) on delete cascade,
  hidden   boolean not null default true,
  primary key (user_id, entry_id)
);

alter table entry_overrides enable row level security;
create policy eo_select_own on entry_overrides for select using (auth.uid() = user_id);
create policy eo_insert_own on entry_overrides for insert with check (auth.uid() = user_id);
create policy eo_update_own on entry_overrides for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy eo_delete_own on entry_overrides for delete using (auth.uid() = user_id);
