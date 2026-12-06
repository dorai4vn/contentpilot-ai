-- CP03: HUB registry (owner-approved; additive only).
--  * `public.hubs` maps ONE-TO-ONE to an existing `content_projects` row (unique (workspace_id, project_id), composite FK),
--    so every existing project_id contract (Football worker, FN11/FN12, Content Studio) keeps working unchanged.
--  * Existing Football data is backfilled as an ACTIVE, NON-inert HUB (a project is "Football" when it already has
--    sports automation rows). Nothing about its mode, quota, destination, scoring, sources or windows is touched.
--  * A HUB created by CP03 is INERT: it has no automation row (so no mode other than Off, no destination, no channel,
--    no inherited credential, no RSS source, no worker target, no publishing). Triggers below make it impossible for the
--    existing automation RPCs to switch an inert HUB on. The Football worker is env-targeted at one project_id and
--    never sees a new HUB.
--  * Writes only through SECURITY DEFINER RPCs that require Owner/Admin of the target workspace (composite
--    (workspace_id, hub_id) lookups, so a HUB of another workspace is "not found"). No DELETE exists: archive keeps the
--    HUB, its project and every record. The existing (non-inert) Football HUB cannot be archived in CP03.
--  * Reads: RLS select for workspace members (active HUBs); Owner/Admin also see archived HUBs.
--  * AUTHORIZATION MODEL (approved architecture, no per-HUB ACL yet): access is WORKSPACE-level. Every workspace member
--    can see every ACTIVE HUB of the workspace (and its Content Studio project); only Owner/Admin create/edit/archive.
--    HUBs of OTHER workspaces are never visible or addressable. A HUB is a registry/organisation unit, NOT a security
--    boundary inside a workspace; per-HUB roles/isolation are not implemented and must not be claimed.
--  * The 50-HUB-per-workspace cap is NOT a security rule: it keeps the registry bounded (owner requirement "bounded
--    queries") so the Settings list (read limit == create limit) is always complete. It can be raised by a later
--    migration without data changes.
-- Rollback: supabase/rollback/20261206090000_hub_registry_down.sql (manual, never auto-applied).
begin;

create table public.hubs (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete restrict,
  project_id   uuid not null,
  name         text not null check (name = btrim(name) and char_length(name) between 1 and 100),
  slug         text not null check (slug ~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'),
  description  text check (description is null or char_length(description) <= 1000),
  status       text not null default 'active' check (status in ('active', 'archived')),
  inert        boolean not null default true,
  created_by   uuid references auth.users (id) on delete set null,
  archived_at  timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint hubs_workspace_id_id_key unique (workspace_id, id),
  constraint hubs_workspace_project_key unique (workspace_id, project_id),
  constraint hubs_workspace_slug_key unique (workspace_id, slug),
  constraint hubs_project_fkey foreign key (workspace_id, project_id)
    references public.content_projects (workspace_id, id) on delete restrict,
  constraint hubs_archived_consistent check ((status = 'archived') = (archived_at is not null)),
  constraint hubs_live_not_archived check (inert or status = 'active')
);
comment on table public.hubs is 'HUB registry (CP03): 1-1 with content_projects. inert = no automation/channel/credential.';

create trigger hubs_set_updated_at before update on public.hubs
for each row execute function public.set_updated_at();

-- Backfill: projects that already run sports automation are the existing Football HUB(s).
insert into public.hubs (workspace_id, project_id, name, slug, status, inert)
select q.workspace_id, q.project_id, left(btrim(p.name), 100),
       case when q.rn = 1 then 'football' else 'football-' || q.rn end, 'active', false
from (
  select u.workspace_id, u.project_id, row_number() over (partition by u.workspace_id order by u.project_id) rn
  from (
    select workspace_id, project_id from contentpilot_private.sports_automation_modes
    union
    select workspace_id, project_id from public.sports_news_items
  ) u
) q
join public.content_projects p on (p.workspace_id, p.id) = (q.workspace_id, q.project_id);

alter table public.hubs enable row level security;
revoke all on table public.hubs from public, anon, authenticated, service_role;
grant select on table public.hubs to authenticated;

create policy "Members view active hubs, managers view all"
on public.hubs for select to authenticated
using (
  public.is_workspace_member(workspace_id)
  and (status = 'active' or public.has_workspace_role(workspace_id, array['owner', 'admin']::public.workspace_role[]))
);

create index hubs_workspace_idx on public.hubs (workspace_id, created_at);

-- ---------------------------------------------------------------------------
-- RPCs (the only write path)
-- ---------------------------------------------------------------------------

create function public.create_hub(p_workspace_id uuid, p_name text, p_slug text, p_description text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_project uuid; v_hub uuid; v_name text := btrim(p_name);
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can create a HUB' using errcode = '42501';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100
     or p_slug is null or p_slug !~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'
     or (p_description is not null and char_length(p_description) > 1000) then
    raise exception 'Invalid HUB' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('hubs:' || p_workspace_id, 0));
  if (select count(*) from public.hubs h where h.workspace_id = p_workspace_id) >= 50 then
    raise exception 'HUB limit reached' using errcode = '54000';
  end if;
  insert into public.content_projects (workspace_id, name, description)
  values (p_workspace_id, v_name, nullif(btrim(p_description), '')) returning id into v_project;
  -- inert default true; no automation row, destination, channel or credential is created.
  insert into public.hubs (workspace_id, project_id, name, slug, description, created_by)
  values (p_workspace_id, v_project, v_name, p_slug, nullif(btrim(p_description), ''), (select auth.uid()))
  returning id into v_hub;
  return v_hub;
end $$;

create function public.update_hub(p_workspace_id uuid, p_hub_id uuid, p_name text, p_description text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_hub public.hubs; v_name text := btrim(p_name);
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can edit a HUB' using errcode = '42501';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100
     or (p_description is not null and char_length(p_description) > 1000) then
    raise exception 'Invalid HUB' using errcode = '22023';
  end if;
  select * into v_hub from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) for update;
  if not found then raise exception 'HUB not found' using errcode = 'CP404'; end if;
  if v_hub.status = 'archived' then raise exception 'HUB is archived' using errcode = '22023'; end if;
  update public.hubs set name = v_name, description = nullif(btrim(p_description), '')
   where (workspace_id, id) = (p_workspace_id, p_hub_id);
  update public.content_projects set name = v_name, description = nullif(btrim(p_description), '')
   where (workspace_id, id) = (p_workspace_id, v_hub.project_id);
end $$;

create function public.archive_hub(p_workspace_id uuid, p_hub_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_hub public.hubs;
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can archive a HUB' using errcode = '42501';
  end if;
  select * into v_hub from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id) for update;
  if not found then raise exception 'HUB not found' using errcode = 'CP404'; end if;
  if not v_hub.inert then
    raise exception 'The existing Football HUB cannot be archived' using errcode = '22023';
  end if;
  if v_hub.status = 'archived' then return; end if;
  update public.hubs set status = 'archived', archived_at = now() where (workspace_id, id) = (p_workspace_id, p_hub_id);
  -- The project (and all its data) is archived, never deleted; existing project guards then refuse new operations.
  update public.content_projects set archived_at = coalesce(archived_at, now())
   where (workspace_id, id) = (p_workspace_id, v_hub.project_id);
end $$;

revoke all on function public.create_hub(uuid, text, text, text) from public, anon, authenticated, service_role;
revoke all on function public.update_hub(uuid, uuid, text, text) from public, anon, authenticated, service_role;
revoke all on function public.archive_hub(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.create_hub(uuid, text, text, text) to authenticated;
grant execute on function public.update_hub(uuid, uuid, text, text) to authenticated;
grant execute on function public.archive_hub(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Inert guard: an inert HUB can never be switched to Semi/Auto nor get an auto-publish window, even by a direct call of
-- the existing automation RPCs. Projects that are not registered as inert HUBs (Football, legacy) are unaffected.
-- ---------------------------------------------------------------------------
create function contentpilot_private.guard_inert_hub()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Windows have no `mode` column and any window is Auto: decide from the table, never read new.mode there.
  if (tg_table_name = 'sports_auto_publish_windows' or to_jsonb(new) ->> 'mode' <> 'off')
     and exists (select 1 from public.hubs h
                 where (h.workspace_id, h.project_id) = (new.workspace_id, new.project_id) and h.inert) then
    raise exception 'An inert HUB cannot run automation' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_inert_hub() from public, anon, authenticated, service_role;

create trigger guard_inert_hub before insert or update on contentpilot_private.sports_automation_modes
for each row execute function contentpilot_private.guard_inert_hub();
create trigger guard_inert_hub before insert on contentpilot_private.sports_auto_publish_windows
for each row execute function contentpilot_private.guard_inert_hub();

-- The other writers keyed by project_id (legacy RSS / scoring / worker-run RPCs) are closed for inert HUBs too, so neither
-- an Owner/Admin nor the worker can attach RSS, scoring or runs to an inert HUB by calling them with its project_id.
-- Football (non-inert) and projects without a HUB are unaffected.
create function contentpilot_private.guard_inert_hub_scope()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.hubs h
             where (h.workspace_id, h.project_id) = (new.workspace_id, new.project_id) and h.inert) then
    raise exception 'An inert HUB has no RSS, scoring or worker activity' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_inert_hub_scope() from public, anon, authenticated, service_role;
create trigger guard_inert_hub_scope before insert on contentpilot_private.sports_rss_sources
for each row execute function contentpilot_private.guard_inert_hub_scope();
create trigger guard_inert_hub_scope before insert on public.sports_news_scoring_configs
for each row execute function contentpilot_private.guard_inert_hub_scope();
create trigger guard_inert_hub_scope before insert on contentpilot_private.sports_automation_runs
for each row execute function contentpilot_private.guard_inert_hub_scope();

-- The archived state of an inert HUB's project is owned by archive_hub: a direct UPDATE of content_projects.archived_at
-- (existing Owner/Admin column grant) can neither restore an archived HUB's project nor archive an active HUB's project.
create function contentpilot_private.guard_inert_hub_project()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is distinct from old.archived_at
     and exists (select 1 from public.hubs h
                 where (h.workspace_id, h.project_id) = (old.workspace_id, old.id) and h.inert
                   and (new.archived_at is not null) <> (h.status = 'archived')) then
    raise exception 'The archive state of a HUB project is managed by the HUB' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_inert_hub_project() from public, anon, authenticated, service_role;
create trigger guard_inert_hub_project before update on public.content_projects
for each row execute function contentpilot_private.guard_inert_hub_project();

commit;
