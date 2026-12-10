-- MANUAL rollback of 20261211100000_cp06_variant_selection.sql (disposable DB / Owner-approved only). Run BEFORE the core CP06 down script.
-- Does not delete data. cv_selection_channels.snapshot_id stays NULLABLE (a backward-compatible relaxation; the core down drops the table anyway).
begin;
drop function if exists public.create_variant_selection(uuid, uuid, uuid, uuid[], text, text, text, text);
drop function if exists contentpilot_private.cv_pinned_facts(uuid, integer[]);
alter table public.cv_selection_channels drop constraint if exists cv_selection_channels_snapshot_null_check;
commit;
