-- MANUAL rollback of 20261209090000_cp04_1_roles_and_delivery_route.sql (back to the CP04 schema + role semantics).
-- Never auto-applied; never run against a live DB without owner approval. Run BEFORE the CP04 down scripts.
-- Data: drops the route tables/events and the destination<->channel binding column. Destination rows minted for channels are KEPT but QUARANTINED
-- (disabled, mode Off, '[quarantined]' name) and refused while they have outstanding work; hub_members rows are untouched. Restores the CP04 behaviour where workspace Admin is an
-- implicit manager of every HUB and Admin/Owner may grant. Only valid while every route is legacy (switch back first, while Off).
begin;
-- Safety: a channel-minted destination must never survive as an ordinary legacy destination that could be claimed.
-- Refuse while any such destination still has outstanding work or the route is not legacy; otherwise QUARANTINE it (data kept):
-- status 'disabled', every automation mode row forced to 'off', name prefixed. Nothing is deleted.
do $q$
begin
  if exists (select 1 from contentpilot_private.sports_delivery_routes where route <> 'legacy') then
    raise exception 'rollback refused: a dynamic route is still active (switch to legacy while Off first)';
  end if;
  if exists (select 1 from public.publishing_destinations d
             where d.channel_id is not null and contentpilot_private.destination_has_outstanding(d.workspace_id, d.id)) then
    raise exception 'rollback refused: a channel destination still has queued/approved/sending/unconfirmed work';
  end if;
end $q$;
update contentpilot_private.sports_automation_modes m set mode = 'off'
 where m.destination_id in (select d.id from public.publishing_destinations d where d.channel_id is not null) and m.mode <> 'off';
update public.publishing_destinations d
   set status = 'disabled',
       name = left('[quarantined] ' || regexp_replace(d.name, '^\[quarantined\] ', ''), 100)
 where d.channel_id is not null;
drop trigger if exists sports_automation_modes_route_guard on contentpilot_private.sports_automation_modes;
drop function if exists contentpilot_private.guard_mode_route();
drop function if exists public.set_sports_delivery_route(uuid, uuid, text, uuid);
drop function if exists public.get_sports_delivery_route(uuid, uuid);
drop function if exists contentpilot_private.destination_has_outstanding(uuid, uuid);
drop table if exists contentpilot_private.sports_delivery_route_events;
drop table if exists contentpilot_private.sports_delivery_routes;
drop trigger if exists publishing_destinations_channel_immutable on public.publishing_destinations;
drop function if exists contentpilot_private.guard_destination_channel();
drop index if exists public.publishing_destinations_channel_key;
alter table public.publishing_destinations drop column if exists channel_id;
drop policy "Owner sees grants, a grantee sees own grant" on public.hub_members;
drop policy "Owner reads HUB audit" on public.hub_audit_events;
create policy "Owner/Admin see grants, a member sees own grant"
on public.hub_members for select to authenticated
using (
  public.has_workspace_role(workspace_id, array['owner', 'admin']::public.workspace_role[])
  or (user_id = (select auth.uid()) and public.is_workspace_member(workspace_id))
);
create policy "Owner/Admin read HUB audit"
on public.hub_audit_events for select to authenticated
using (public.has_workspace_role(workspace_id, array['owner', 'admin']::public.workspace_role[]));
create or replace function public.hub_access_role(p_workspace_id uuid, p_hub_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then null
    when not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) and h.status = 'active') then null
    when public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then 'manager'
    when not public.is_workspace_member(p_workspace_id) then null
    else (select m.role::text from public.hub_members m
          where (m.workspace_id, m.hub_id, m.user_id) = (p_workspace_id, p_hub_id, (select auth.uid())))
  end
$$;
create or replace function contentpilot_private.assert_hub_access(p_workspace_id uuid, p_hub_id uuid, p_min text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if public.has_hub_access(p_workspace_id, p_hub_id, p_min) then return; end if;
  if (select auth.uid()) is not null
     and public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  raise exception 'Not allowed' using errcode = '42501';
end $$;
create or replace function public.grant_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid, p_role public.hub_role)
returns void language plpgsql security definer set search_path = '' as $$
declare v_target public.workspace_role;
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can grant HUB access' using errcode = '42501';
  end if;
  perform 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) and h.status = 'active' for share;
  if not found then raise exception 'HUB not found' using errcode = 'CP404'; end if;
  select m.role into v_target from public.workspace_members m where (m.workspace_id, m.user_id) = (p_workspace_id, p_user_id);
  -- Owner/Admin already manage every HUB; an explicit row for them would only create a stale, misleading grant.
  if v_target is distinct from 'member' then raise exception 'Invalid grantee' using errcode = '22023'; end if;
  insert into public.hub_members (workspace_id, hub_id, user_id, role, granted_by)
  values (p_workspace_id, p_hub_id, p_user_id, p_role, (select auth.uid()))
  on conflict (hub_id, user_id) do update set role = excluded.role, granted_by = excluded.granted_by;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'grant_access', p_user_id, 'role:' || p_role::text);
end $$;
create or replace function public.revoke_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can revoke HUB access' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  delete from public.hub_members m where (m.workspace_id, m.hub_id, m.user_id) = (p_workspace_id, p_hub_id, p_user_id);
  if found then perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'revoke_access', p_user_id, null); end if;
end $$;
commit;
