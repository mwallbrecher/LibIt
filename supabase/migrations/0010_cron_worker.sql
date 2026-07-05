-- Backstop scheduler: drain the jobs queue every minute (spec §7). /save also kicks the
-- worker immediately, so this mainly catches missed kicks and failed-job retries.
-- The publishable (anon) key is public by design; the worker is verify_jwt=false.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Idempotent: drop any prior schedule before (re)creating.
do $$
begin
  perform cron.unschedule('drain-jobs');
exception when others then null;
end $$;

select cron.schedule('drain-jobs', '* * * * *', $cron$
  select net.http_post(
    url := 'https://zmcqrwchcghmwfozdxqu.supabase.co/functions/v1/worker',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', 'sb_publishable_iHxdRNiADYBzlLuUVMtmeA_eBqIBSwf',
      'Authorization', 'Bearer sb_publishable_iHxdRNiADYBzlLuUVMtmeA_eBqIBSwf'
    ),
    body := '{}'::jsonb
  );
$cron$);
