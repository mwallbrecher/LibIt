-- Enrichment job queue (spec §3 "a jobs table polled by an Edge Function worker", §7).
-- Enqueued by /save only on cache miss; drained by the worker.

create table jobs (
  id            uuid primary key default gen_random_uuid(),
  shortcode     text not null references posts(shortcode) on delete cascade,
  status        text not null default 'pending',   -- pending | running | done | failed
  attempts      int  not null default 0,
  last_error    text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- One live job per post: don't enqueue a second enrichment while one is pending/running.
create unique index jobs_one_live_per_shortcode
  on jobs (shortcode) where status in ('pending', 'running');

create index jobs_pending on jobs (created_at) where status = 'pending';

-- Atomically claim the next pending job (worker concurrency-safe via SKIP LOCKED).
create or replace function claim_next_job()
returns jobs
language plpgsql
as $$
declare
  j jobs;
begin
  select * into j from jobs
    where status = 'pending'
    order by created_at
    for update skip locked
    limit 1;
  if not found then
    return null;
  end if;
  update jobs
    set status = 'running', attempts = attempts + 1, updated_at = now()
    where id = j.id
    returning * into j;
  return j;
end;
$$;

-- jobs are service-role only: lock down, add no client policies.
alter table jobs enable row level security;

-- Per-user rate limit ledger (spec §14): a bug can't run up the bill even solo.
-- The cache is the primary cost guard; this is the backstop.
create table rate_limits (
  user_id     uuid not null,
  window_start timestamptz not null,
  count       int not null default 0,
  primary key (user_id, window_start)
);
alter table rate_limits enable row level security;  -- service-role only
