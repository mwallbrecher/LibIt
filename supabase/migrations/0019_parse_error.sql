-- Failure state for a save: set when a job fails/times out so the app can show
-- "We couldn't save your last entry" instead of a permanent "Saving…". Null = ok/processing.
alter table posts add column if not exists parse_error text;
