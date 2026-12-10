-- MANUAL rollback of 20261211100000_cp06_variant_selection.sql (disposable DB / Owner-approved only). Run BEFORE the core CP06 down script.
-- Does not delete data: the RPC and helper are the only objects this migration adds.
begin;
drop function if exists public.create_variant_selection(uuid, uuid, uuid, uuid[], text, text, text, text);
drop function if exists contentpilot_private.cv_pinned_facts(uuid, integer[]);
commit;
