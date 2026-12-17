-- CP08 phase 1 down: removes the CP08 schema (guard_mode_route is untouched by phase 1).
-- DISPOSABLE database / Owner-approved backup only. REFUSES while approvals, quota ledger/events, late evidence or audit rows exist, while any stop is active
-- (dropping it would silently lift a stop) or any HUB has send_enabled. Run BEFORE the CP07 down scripts (restrict FKs point into pq_deliveries / CP06 tables).
begin;
do $$
begin
  if exists (select 1 from public.cp08_approvals) or exists (select 1 from contentpilot_private.cp08_quota_ledger)
     or exists (select 1 from contentpilot_private.cp08_quota_events) or exists (select 1 from public.cp08_abort_late_evidence)
     or exists (select 1 from contentpilot_private.cp08_audit_log) then
    raise exception 'CP08 phase 1 down refused: approval / quota / evidence / audit data exists' using errcode = 'CP409';
  end if;
  -- a row exists only if someone configured it; any row (or any default drift) would be silently discarded by the drop
  if exists (select 1 from public.cp08_channel_automation) then
    raise exception 'CP08 phase 1 down refused: channel automation configuration exists' using errcode = 'CP409';
  end if;
  -- any stop row that is not the pristine seed (inactive, v1, no reason/actor) or any send-switch row (even false) would be silently discarded
  if exists (select 1 from public.cp08_stops where active or version <> 1 or reason_code is not null or set_by is not null) or exists (select 1 from contentpilot_private.cp08_hub_settings) then
    raise exception 'CP08 phase 1 down refused: a non-default stop or a send-switch row exists' using errcode = 'CP409';
  end if;
end $$;

drop trigger cp08_route_switch_guard on contentpilot_private.sports_delivery_routes;
drop trigger cp08_stop_seed on public.hubs;
drop trigger cp08_hub_project_pin on public.hubs;
drop function contentpilot_private.cp08_hub_project_pin();
drop trigger cp08_stop_seed on public.channel_groups;
drop trigger cp08_stop_seed on public.social_channels;
drop table public.cp08_abort_late_evidence;
drop table public.cp08_approvals;
drop table contentpilot_private.cp08_quota_events;
drop table contentpilot_private.cp08_quota_ledger;
drop table public.cp08_channel_automation;
drop table public.cp08_stops;
drop table contentpilot_private.cp08_audit_log;
drop table contentpilot_private.cp08_hub_settings;
drop function contentpilot_private.cp08_route_switch_guard();
drop function contentpilot_private.cp08_abort_late_evidence_guard();
drop function contentpilot_private.cp08_approvals_guard();
drop function contentpilot_private.cp08_quota_events_guard();
drop function contentpilot_private.cp08_quota_ledger_guard();
drop function contentpilot_private.cp08_channel_automation_guard();
drop function contentpilot_private.cp08_stop_seed();
drop function contentpilot_private.cp08_stops_guard();
drop function contentpilot_private.cp08_detail_ok(jsonb);


commit;
