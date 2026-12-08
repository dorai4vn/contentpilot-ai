-- CP04.1 checkpoint 2 (additive; nothing is deleted or backfilled). See docs/architecture/CP04_1_DYNAMIC_CHANNEL_DESIGN.md.
--
-- PART A — owner-approved role semantics for the CP04 tables ONLY (hub_members, social_channels, groups, credentials, HUB audit):
--   workspace Owner  : full control of every active HUB, only Owner can grant/revoke HUB access.
--   workspace Admin  : manages Social Channels ONLY in HUBs where the Owner granted an explicit hub_members row
--                      (role 'manager' = manage, 'viewer' = read). No grant => no access (NARROWING vs CP04, where Admin was implicit
--                      manager of every HUB). No automatic broad grants are created here: admins must be granted again.
--   workspace Member : read only, only in HUBs with a grant. A legacy hub_members.role='manager' row of an ordinary member is KEPT
--                      (data preserved) but no longer carries write access: it is capped to 'viewer' at the single choke point.
--   Legacy workspace permissions (content, football news, automation, create_hub/update_hub/archive_hub) are NOT touched.
-- PART B — delivery route (legacy | dynamic) that binds the single Football News Telegram route to ONE Social Channel, with no new
--   queue (publishing_destinations is reused, one destination per channel) and no worker change yet:
--   * switching is Owner-only, only while automation is Off, under the same advisory lock as set_sports_automation_mode;
--   * blocked while the current destination has queued/sending deliveries, approved-but-unqueued requests or unknown outcomes;
--   * pending approvals keep their stored destination/version (never retargeted, never resent implicitly);
--   * a trigger on sports_automation_modes keeps mode/route/destination coordinated and, until the worker checkpoint,
--     refuses Semi/Auto on a channel-bound destination (fail closed, no fallback to legacy).
begin;

-- ---------------------------------------------------------------------------
-- PART A. Roles
-- ---------------------------------------------------------------------------
create or replace function public.hub_access_role(p_workspace_id uuid, p_hub_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then null
    when not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) and h.status = 'active') then null
    else (
      select case wm.role::text
        when 'owner' then 'manager'
        -- Admin: exactly what the Owner granted for THIS HUB (manager or viewer); nothing implicit.
        when 'admin' then (select m.role::text from public.hub_members m
                           where (m.workspace_id, m.hub_id, m.user_id) = (p_workspace_id, p_hub_id, wm.user_id))
        -- Member: read only, and only with a grant (a legacy 'manager' grant is capped to read).
        else (select 'viewer' from public.hub_members m
              where (m.workspace_id, m.hub_id, m.user_id) = (p_workspace_id, p_hub_id, wm.user_id))
      end
      from public.workspace_members wm
      where (wm.workspace_id, wm.user_id) = (p_workspace_id, (select auth.uid()))
    )
  end
$$;

-- Owner may address a missing/archived HUB (CP404); everybody else always gets 42501 (no HUB existence oracle).
create or replace function contentpilot_private.assert_hub_access(p_workspace_id uuid, p_hub_id uuid, p_min text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if public.has_hub_access(p_workspace_id, p_hub_id, p_min) then return; end if;
  if (select auth.uid()) is not null
     and public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  raise exception 'Not allowed' using errcode = '42501';
end $$;

create or replace function public.grant_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid, p_role public.hub_role)
returns void language plpgsql security definer set search_path = '' as $$
declare v_target public.workspace_role;
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can grant HUB access' using errcode = '42501';
  end if;
  perform 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) and h.status = 'active' for share;
  if not found then raise exception 'HUB not found' using errcode = 'CP404'; end if;
  select m.role into v_target from public.workspace_members m where (m.workspace_id, m.user_id) = (p_workspace_id, p_user_id);
  -- Owner never needs a grant; outsiders are refused; Member => viewer only; Admin => viewer or manager.
  if v_target is null or v_target = 'owner' or (v_target = 'member' and p_role <> 'viewer') then
    raise exception 'Invalid grantee or role' using errcode = '22023';
  end if;
  insert into public.hub_members (workspace_id, hub_id, user_id, role, granted_by)
  values (p_workspace_id, p_hub_id, p_user_id, p_role, (select auth.uid()))
  on conflict (hub_id, user_id) do update set role = excluded.role, granted_by = excluded.granted_by;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'grant_access', p_user_id, 'role:' || p_role::text);
end $$;

create or replace function public.revoke_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can revoke HUB access' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  delete from public.hub_members m where (m.workspace_id, m.hub_id, m.user_id) = (p_workspace_id, p_hub_id, p_user_id);
  if found then perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'revoke_access', p_user_id, null); end if;
end $$;

-- Grants are visible to the Owner (all) and to the grantee (own row). Audit: Owner, or a granted HUB manager (existing CP04 policy).
drop policy "Owner/Admin see grants, a member sees own grant" on public.hub_members;
create policy "Owner sees grants, a grantee sees own grant"
on public.hub_members for select to authenticated
using (
  public.has_workspace_role(workspace_id, array['owner']::public.workspace_role[])
  or (user_id = (select auth.uid()) and public.is_workspace_member(workspace_id))
);
drop policy "Owner/Admin read HUB audit" on public.hub_audit_events;
create policy "Owner reads HUB audit"
on public.hub_audit_events for select to authenticated
using (public.has_workspace_role(workspace_id, array['owner']::public.workspace_role[]));

-- ---------------------------------------------------------------------------
-- PART B. Route schema
-- ---------------------------------------------------------------------------
-- Stable unique binding destination <-> channel (one destination per channel). Not writable by API roles (column grants).
alter table public.publishing_destinations add column channel_id uuid references public.social_channels (id) on delete restrict;
create unique index publishing_destinations_channel_key on public.publishing_destinations (channel_id) where channel_id is not null;
create function contentpilot_private.guard_destination_channel()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.channel_id is distinct from old.channel_id then
    raise exception 'Destination channel binding is immutable' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger publishing_destinations_channel_immutable before update on public.publishing_destinations
for each row execute function contentpilot_private.guard_destination_channel();

create table contentpilot_private.sports_delivery_routes (
  workspace_id          uuid not null,
  project_id            uuid not null,
  route                 text not null default 'legacy' check (route in ('legacy', 'dynamic')),
  channel_id            uuid references public.social_channels (id) on delete restrict,
  destination_id        uuid,
  legacy_destination_id uuid,
  version               integer not null default 1,
  updated_by            uuid references auth.users (id) on delete set null,
  updated_at            timestamptz not null default clock_timestamp(),
  primary key (workspace_id, project_id),
  foreign key (workspace_id, project_id) references public.content_projects (workspace_id, id),
  foreign key (workspace_id, destination_id) references public.publishing_destinations (workspace_id, id),
  constraint sports_delivery_routes_binding check ((route = 'dynamic') = (channel_id is not null and destination_id is not null))
);
create table contentpilot_private.sports_delivery_route_events (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  project_id uuid not null,
  from_route text not null,
  to_route text not null,
  channel_id uuid,
  actor uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default clock_timestamp()
);
alter table contentpilot_private.sports_delivery_routes enable row level security;
alter table contentpilot_private.sports_delivery_route_events enable row level security;
revoke all on contentpilot_private.sports_delivery_routes, contentpilot_private.sports_delivery_route_events
  from public, anon, authenticated, service_role;

-- Any actor may read the effective route (no row = legacy). Workspace members only; no secrets.
create function public.get_sports_delivery_route(p_workspace_id uuid, p_project_id uuid)
returns table(route text, channel_id uuid, version integer) language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_workspace_member(p_workspace_id) then raise exception 'Workspace access denied' using errcode = '42501'; end if;
  return query select r.route, r.channel_id, r.version from contentpilot_private.sports_delivery_routes r
    where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id);
  if not found then return query select 'legacy'::text, null::uuid, 0; end if;
end $$;

-- Outstanding work on a destination (true => switching must be refused).
create function contentpilot_private.destination_has_outstanding(p_workspace_id uuid, p_destination_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_destination_id is not null and (
    exists (select 1 from public.publish_deliveries d where (d.workspace_id, d.destination_id) = (p_workspace_id, p_destination_id)
            and (d.status in ('queued', 'sending') or d.last_error_code = 'delivery_unconfirmed'))
    or exists (select 1 from public.content_publish_requests r where (r.workspace_id, r.destination_id) = (p_workspace_id, p_destination_id)
               and r.status = 'approved'
               and not exists (select 1 from public.publish_deliveries d where d.request_id = r.id and d.status in ('succeeded', 'cancelled')))
    or exists (select 1 from contentpilot_private.sports_auto_publish_deliveries a
               join public.content_publish_requests r on r.id = a.request_id
               where (r.workspace_id, r.destination_id) = (p_workspace_id, p_destination_id) and a.state in ('sending', 'uncertain'))
    or exists (select 1 from contentpilot_private.sports_auto_publish_windows w
               where (w.workspace_id, w.destination_id) = (p_workspace_id, p_destination_id) and w.starts_at <= clock_timestamp() and w.ends_at > clock_timestamp())
  )
$$;
revoke all on function contentpilot_private.destination_has_outstanding(uuid, uuid) from public, anon, authenticated, service_role;

-- Owner-only. p_route 'dynamic' needs p_channel_id (active Telegram channel with an active credential); 'legacy' = explicit rollback.
-- Mode must be Off. Same advisory lock as set_sports_automation_mode => atomic against concurrent mode changes and claims.
create function public.set_sports_delivery_route(p_workspace_id uuid, p_project_id uuid, p_route text, p_channel_id uuid default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_old contentpilot_private.sports_delivery_routes;
  v_mode contentpilot_private.sports_automation_modes;
  v_current uuid; v_new uuid; v_version integer; v_ch public.social_channels; v_now timestamptz := clock_timestamp();
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can switch the delivery route' using errcode = '42501';
  end if;
  if p_route is null or p_route not in ('legacy', 'dynamic') or (p_route = 'dynamic') <> (p_channel_id is not null) then
    raise exception 'Invalid route' using errcode = '22023';
  end if;
  perform 1 from public.content_projects p where (p.id, p.workspace_id) = (p_project_id, p_workspace_id) and p.archived_at is null;
  if not found then raise exception 'Project unavailable' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('automation:' || p_workspace_id || p_project_id, 0));
  select * into v_mode from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id) for update;
  if found and v_mode.mode <> 'off' then raise exception 'Automation must be Off' using errcode = 'CP409'; end if;
  select * into v_old from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) for update;
  v_current := case when v_old.route = 'dynamic' then v_old.destination_id else v_mode.destination_id end;
  if contentpilot_private.destination_has_outstanding(p_workspace_id, v_current) then
    raise exception 'route_blocked_outstanding' using errcode = 'CP409';
  end if;

  if p_route = 'dynamic' then
    select * into v_ch from public.social_channels c where c.id = p_channel_id and c.workspace_id = p_workspace_id for update;
    if not found or v_ch.platform <> 'telegram' or v_ch.status <> 'active' or v_ch.credential_status <> 'active'
       or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (v_ch.workspace_id, v_ch.hub_id) and h.status = 'active') then
      raise exception 'Channel is not eligible' using errcode = '22023';
    end if;
    select d.id into v_new from public.publishing_destinations d where d.channel_id = v_ch.id;
    if v_new is null then
      insert into public.publishing_destinations (workspace_id, kind, name, target_ref, channel_id)
      values (p_workspace_id, 'telegram', left('Kênh: ' || v_ch.name, 100), v_ch.target_ref, v_ch.id) returning id into v_new;
    else
      update public.publishing_destinations set status = 'active' where id = v_new;
    end if;
    if contentpilot_private.destination_has_outstanding(p_workspace_id, v_new) then
      raise exception 'route_blocked_outstanding' using errcode = 'CP409';
    end if;
    insert into contentpilot_private.sports_delivery_routes as r
      (workspace_id, project_id, route, channel_id, destination_id, legacy_destination_id, updated_by, updated_at)
    values (p_workspace_id, p_project_id, 'dynamic', v_ch.id, v_new,
            case when v_old.route = 'dynamic' then v_old.legacy_destination_id else v_mode.destination_id end, (select auth.uid()), v_now)
    on conflict (workspace_id, project_id) do update
      set route = 'dynamic', channel_id = excluded.channel_id, destination_id = excluded.destination_id,
          legacy_destination_id = case when r.route = 'dynamic' then r.legacy_destination_id else excluded.legacy_destination_id end,
          version = r.version + 1, updated_by = excluded.updated_by, updated_at = excluded.updated_at
    returning r.version into v_version;
    insert into contentpilot_private.sports_automation_modes as m (workspace_id, project_id, destination_id, mode, updated_by, updated_at)
    values (p_workspace_id, p_project_id, v_new, 'off', (select auth.uid()), v_now)
    on conflict (workspace_id, project_id) do update
      set destination_id = excluded.destination_id, version = m.version + 1, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  else
    -- Explicit rollback to legacy (while Off). Idempotent when already legacy. Never automatic.
    if v_old.route is distinct from 'dynamic' then return coalesce(v_old.version, 0); end if;
    update contentpilot_private.sports_delivery_routes r
       set route = 'legacy', channel_id = null, destination_id = null, version = r.version + 1, updated_by = (select auth.uid()), updated_at = v_now
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) returning r.version into v_version;
    if v_old.legacy_destination_id is null then
      delete from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id) and m.mode = 'off';
    else
      update contentpilot_private.sports_automation_modes m
         set destination_id = v_old.legacy_destination_id, version = m.version + 1, updated_by = (select auth.uid()), updated_at = v_now
       where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id);
    end if;
  end if;
  insert into contentpilot_private.sports_delivery_route_events (workspace_id, project_id, from_route, to_route, channel_id, actor, created_at)
  values (p_workspace_id, p_project_id, coalesce(v_old.route, 'legacy'), p_route, p_channel_id, (select auth.uid()), v_now);
  return v_version;
end $$;

-- Coordination with the existing mode setter (and any other writer): destination must match the route; no Semi/Auto on a dynamic
-- route until the worker credential path is integrated and separately verified (fail closed, never fall back to legacy).
create function contentpilot_private.guard_mode_route()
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
create trigger sports_automation_modes_route_guard before insert or update on contentpilot_private.sports_automation_modes
for each row execute function contentpilot_private.guard_mode_route();
revoke all on function contentpilot_private.guard_mode_route() from public, anon, authenticated, service_role;

revoke all on function public.get_sports_delivery_route(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.set_sports_delivery_route(uuid, uuid, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_sports_delivery_route(uuid, uuid) to authenticated;
grant execute on function public.set_sports_delivery_route(uuid, uuid, text, uuid) to authenticated;

commit;
