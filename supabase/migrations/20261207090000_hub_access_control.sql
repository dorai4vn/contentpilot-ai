-- CP04 step 1 (security first): explicit per-HUB authorization. Additive only; nothing is backfilled, nothing is deleted.
--
-- AUTHORIZATION MODEL (new tables of CP04 ONLY; see docs/architecture/CP04_CHANNELS_AND_HUB_ACCESS.md)
--   * Workspace Owner/Admin: implicit `manager` of EVERY active HUB of THEIR workspace (computed from workspace_members; no
--     hub_members row is needed or created, and demoting them removes the access at once).
--   * Ordinary workspace member (role 'member'): NO access to any HUB's channel data by default (fail closed). Access exists
--     only through an explicit row in hub_members created by an Owner/Admin: `viewer` (read channels/groups, never secrets)
--     or `manager` (manage channels, groups and credentials of that HUB only).
--   * Outsiders (other workspaces) and anon: no access, and a foreign HUB id is never addressable (composite lookups).
--   * An ARCHIVED HUB denies everybody (including Owner/Admin) for channel data; data is kept, not deleted.
--   * Every check is (workspace_id, hub_id) composite and lives in the database (RLS + SECURITY DEFINER RPCs), not in the UI.
--   * LEGACY EXCEPTION: pre-CP04 data (Football news/automation, Content Studio, publishing_destinations, FN11/FN12) is still
--     authorized at WORKSPACE level exactly as before. CP04 does not retrofit per-HUB isolation onto it and must not claim it.
begin;

create type public.hub_role as enum ('viewer', 'manager');

create table public.hub_members (
  workspace_id uuid not null,
  hub_id       uuid not null,
  user_id      uuid not null,
  role         public.hub_role not null,
  granted_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (hub_id, user_id),
  constraint hub_members_hub_fkey foreign key (workspace_id, hub_id)
    references public.hubs (workspace_id, id) on delete restrict,
  -- the grantee must belong to the SAME workspace; leaving the workspace drops the grant (a grant is not data).
  constraint hub_members_member_fkey foreign key (workspace_id, user_id)
    references public.workspace_members (workspace_id, user_id) on delete cascade
);
comment on table public.hub_members is 'CP04: explicit per-HUB grants for ordinary workspace members. Owner/Admin are implicit managers.';
create index hub_members_user_idx on public.hub_members (user_id, workspace_id);
create trigger hub_members_set_updated_at before update on public.hub_members
for each row execute function public.set_updated_at();

-- Safe audit trail (ids and fixed action codes only: never secrets, never free text from the user).
create table public.hub_audit_events (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  hub_id       uuid not null,
  actor_id     uuid references auth.users (id) on delete set null,
  action       text not null check (action ~ '^[a-z_]{1,48}$'),
  target_id    uuid,
  detail       text check (detail is null or detail ~ '^[a-z0-9_:.-]{1,64}$'),
  created_at   timestamptz not null default now(),
  constraint hub_audit_events_hub_fkey foreign key (workspace_id, hub_id)
    references public.hubs (workspace_id, id) on delete restrict
);
create index hub_audit_events_hub_idx on public.hub_audit_events (workspace_id, hub_id, created_at desc, id);

-- ---------------------------------------------------------------------------
-- Authorization functions
-- ---------------------------------------------------------------------------
-- 'manager' | 'viewer' | null (null = no access). Archived/missing HUB => null.
create function public.hub_access_role(p_workspace_id uuid, p_hub_id uuid)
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

create function public.has_hub_access(p_workspace_id uuid, p_hub_id uuid, p_min text default 'viewer')
returns boolean language sql stable security definer set search_path = '' as $$
  select case public.hub_access_role(p_workspace_id, p_hub_id)
    when 'manager' then p_min in ('viewer', 'manager')
    when 'viewer' then p_min = 'viewer'
    else false
  end
$$;
revoke all on function public.hub_access_role(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.has_hub_access(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.hub_access_role(uuid, uuid) to authenticated;
grant execute on function public.has_hub_access(uuid, uuid, text) to authenticated;

-- Used by every CP04 RPC. 42501 = not allowed (also for a HUB the caller may not know); CP404 only for Owner/Admin
-- (who may legitimately address HUBs of their workspace) when the HUB does not exist or is archived.
create function contentpilot_private.assert_hub_access(p_workspace_id uuid, p_hub_id uuid, p_min text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if public.has_hub_access(p_workspace_id, p_hub_id, p_min) then return; end if;
  if (select auth.uid()) is not null
     and public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  raise exception 'Not allowed' using errcode = '42501';
end $$;
revoke all on function contentpilot_private.assert_hub_access(uuid, uuid, text) from public, anon, authenticated, service_role;

create function contentpilot_private.audit_hub(p_workspace_id uuid, p_hub_id uuid, p_action text, p_target uuid, p_detail text)
returns void language sql security definer set search_path = '' as $$
  insert into public.hub_audit_events (workspace_id, hub_id, actor_id, action, target_id, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), p_action, p_target, p_detail);
$$;
revoke all on function contentpilot_private.audit_hub(uuid, uuid, text, uuid, text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- RLS (read only for API roles; every write is an RPC)
-- ---------------------------------------------------------------------------
alter table public.hub_members enable row level security;
alter table public.hub_audit_events enable row level security;
revoke all on table public.hub_members, public.hub_audit_events from public, anon, authenticated, service_role;
grant select on table public.hub_members to authenticated;
grant select on table public.hub_audit_events to authenticated;

create policy "Owner/Admin see grants, a member sees own grant"
on public.hub_members for select to authenticated
using (
  public.has_workspace_role(workspace_id, array['owner', 'admin']::public.workspace_role[])
  or (user_id = (select auth.uid()) and public.is_workspace_member(workspace_id))
);
create policy "Owner/Admin read HUB audit"
on public.hub_audit_events for select to authenticated
using (public.has_workspace_role(workspace_id, array['owner', 'admin']::public.workspace_role[]));

-- ---------------------------------------------------------------------------
-- Grant / revoke (Owner/Admin only, idempotent, audited)
-- ---------------------------------------------------------------------------
create function public.grant_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid, p_role public.hub_role)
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

create function public.revoke_hub_member(p_workspace_id uuid, p_hub_id uuid, p_user_id uuid)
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

revoke all on function public.grant_hub_member(uuid, uuid, uuid, public.hub_role) from public, anon, authenticated, service_role;
revoke all on function public.revoke_hub_member(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.grant_hub_member(uuid, uuid, uuid, public.hub_role) to authenticated;
grant execute on function public.revoke_hub_member(uuid, uuid, uuid) to authenticated;

commit;
