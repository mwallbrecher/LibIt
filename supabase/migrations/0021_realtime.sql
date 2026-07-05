-- Realtime push: the app subscribes to posts changes so "Saving…" flips to the finished
-- entries the INSTANT the worker sets parsed_at — push-driven, not polled.
do $$
begin
  alter publication supabase_realtime add table posts;
exception when duplicate_object then null;  -- already added
end $$;
