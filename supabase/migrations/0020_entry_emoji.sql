-- Per-entry emoji: the AI picks the most fitting icon per spot (museum → 🎨, rooftop → 🌇),
-- instead of one broad domain emoji everywhere.
alter table entries add column if not exists emoji text;
