-- Router bookkeeping (spec §9, §15). Track paid-call count per post and flag best-effort
-- extractions for optional manual fix (we store honest specificity, never hallucinate).

alter table posts   add column if not exists parse_calls int not null default 0;
alter table entries add column if not exists needs_review boolean not null default false;

-- Quick lens for the "flag for manual fix" queue.
create index if not exists entries_needs_review on entries (needs_review) where needs_review;
