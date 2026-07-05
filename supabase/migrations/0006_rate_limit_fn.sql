-- Atomic per-user rate-limit bump (spec §14). Returns the new count in the window.
-- Called by /save and the enrich endpoint via service-role.

create or replace function bump_rate_limit(p_user_id uuid, p_window_start timestamptz)
returns int
language plpgsql
as $$
declare
  c int;
begin
  insert into rate_limits (user_id, window_start, count)
    values (p_user_id, p_window_start, 1)
  on conflict (user_id, window_start)
    do update set count = rate_limits.count + 1
  returning count into c;
  return c;
end;
$$;
