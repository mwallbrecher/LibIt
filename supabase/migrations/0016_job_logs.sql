-- Per-post processing log: the worker records each pipeline step (signals → AI → Maps)
-- so the app can show what happened while a reel is "Saving…". Authenticated read,
-- service-role write. Cheap + ephemeral (one run's worth per post).

create table job_logs (
  id         bigint generated always as identity primary key,
  shortcode  text not null,
  step       text not null,          -- fetch | ai | places | done | error
  detail     jsonb,
  created_at timestamptz not null default now()
);

create index job_logs_shortcode on job_logs (shortcode, created_at);

alter table job_logs enable row level security;
create policy job_logs_read on job_logs for select using (true);  -- service-role writes
