-- CP08 phase 3 down: drops the 10 phase-3 functions and the private cp08_quota_caps table (no existing table/constraint/trigger/function was touched). Configured caps are lost on down (re-enter explicitly).
-- DISPOSABLE database / Owner-approved backup only. Stop rows, channel-automation rows, quota ledger/events and audit rows written through these functions are
-- retained business data and stay valid for the phase-1/2 schema (nothing here deletes them). Run BEFORE the phase-2 down, the phase-1 down and the CP07 down scripts.
begin;
drop table contentpilot_private.cp08_quota_caps;
drop function public.cp08_set_channel_automation_bulk(jsonb);
drop function public.cp08_set_channel_automation(uuid, integer, jsonb);
drop function public.cp08_effective_stop(uuid);
drop function public.cp08_clear_stop(text, uuid, integer);
drop function public.cp08_set_stop(text, uuid, integer, text);
drop function contentpilot_private.cp08_quota_reserve(uuid, integer);
drop function contentpilot_private.cp08_fn12_used(uuid, uuid, date);
drop function contentpilot_private.cp08_legacy_claims(uuid, uuid, date);
drop function contentpilot_private.cp08_channel_config_apply(uuid, integer, jsonb);
drop function contentpilot_private.cp08_stop_write(text, uuid, integer, boolean, text);
commit;
