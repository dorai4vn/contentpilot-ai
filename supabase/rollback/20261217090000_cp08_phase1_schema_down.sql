-- CP08 phase 1 down: removes the CP08 schema and restores the CP04.1 guard_mode_route() body byte for byte.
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
  if exists (select 1 from public.cp08_stops where active) or exists (select 1 from contentpilot_private.cp08_hub_settings where send_enabled) then
    raise exception 'CP08 phase 1 down refused: an active stop or an enabled send switch exists' using errcode = 'CP409';
  end if;
end $$;

drop trigger cp08_route_switch_guard on contentpilot_private.sports_delivery_routes;
drop trigger cp08_stop_seed on public.hubs;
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

-- CP04.1 body (20261209150000_cp04_1_dynamic_activation.sql), restored exactly
create or replace function contentpilot_private.guard_mode_route()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r contentpilot_private.sports_delivery_routes; v_channel uuid; c public.social_channels; d public.publishing_destinations;
begin
  select * into r from contentpilot_private.sports_delivery_routes x where (x.workspace_id, x.project_id) = (new.workspace_id, new.project_id);
  select d2.channel_id into v_channel from public.publishing_destinations d2 where (d2.workspace_id, d2.id) = (new.workspace_id, new.destination_id);
  if r.route = 'dynamic' then
    if new.destination_id is distinct from r.destination_id then
      raise exception 'Destination must match the dynamic route' using errcode = 'CP409';
    end if;
    if new.mode <> 'off' then
      select * into d from public.publishing_destinations x where (x.workspace_id, x.id) = (new.workspace_id, new.destination_id);
      select * into c from public.social_channels x where x.id = r.channel_id and x.workspace_id = r.workspace_id;
      if d.id is null or c.id is null or d.channel_id is distinct from c.id or d.kind <> 'telegram' or d.status <> 'active'
         or c.platform <> 'telegram' or c.status <> 'active' or not c.enabled or c.target_ref <> d.target_ref
         or c.credential_status <> 'active'
         or not exists (select 1 from public.channel_credentials k where k.channel_id = c.id and k.revoked_at is null
                          and k.version = c.credential_version and k.ciphertext is not null)
         or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active') then
        raise exception 'Dynamic route delivery is not available' using errcode = 'CP503';
      end if;
    end if;
  elsif v_channel is not null then
    raise exception 'A channel destination requires the dynamic route' using errcode = 'CP409';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_mode_route() from public, anon, authenticated, service_role;

commit;
