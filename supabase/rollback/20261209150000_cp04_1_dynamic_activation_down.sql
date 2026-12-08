-- MANUAL rollback of 20261209150000_cp04_1_dynamic_activation.sql. Never auto-applied. Restores the Off-only (CP503) guard.
-- Refused while any dynamic route is not Off (set it Off first - the emergency stop). No data is changed.
begin;
do $q$
begin
  if exists (select 1 from contentpilot_private.sports_delivery_routes r
             join contentpilot_private.sports_automation_modes m on (m.workspace_id, m.project_id) = (r.workspace_id, r.project_id)
             where r.route = 'dynamic' and m.mode <> 'off') then
    raise exception 'rollback refused: a dynamic route is not Off';
  end if;
end $q$;
create or replace function contentpilot_private.guard_mode_route()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r contentpilot_private.sports_delivery_routes; v_channel uuid;
begin
  select * into r from contentpilot_private.sports_delivery_routes x where (x.workspace_id, x.project_id) = (new.workspace_id, new.project_id);
  select d.channel_id into v_channel from public.publishing_destinations d where (d.workspace_id, d.id) = (new.workspace_id, new.destination_id);
  if r.route = 'dynamic' then
    if new.destination_id is distinct from r.destination_id then
      raise exception 'Destination must match the dynamic route' using errcode = 'CP409';
    end if;
    if new.mode <> 'off' then
      raise exception 'Dynamic route delivery is not enabled yet' using errcode = 'CP503';
    end if;
  elsif v_channel is not null then
    raise exception 'A channel destination requires the dynamic route' using errcode = 'CP409';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_mode_route() from public, anon, authenticated, service_role;
commit;
