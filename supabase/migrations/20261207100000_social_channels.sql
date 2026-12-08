-- CP04 step 2: dynamic social channels, groups and encrypted credentials, scoped by (workspace_id, hub_id).
-- Depends on 20261207090000_hub_access_control.sql (explicit per-HUB authorization), which is enforced here in RLS and in
-- EVERY RPC. Additive only. Nothing is read from ENV, nothing is inherited or backfilled, nothing is deleted.
--
--  * Every new table carries (workspace_id, hub_id) and composite FKs: channels -> hubs, groups -> hubs,
--    group members -> (groups, channels) of the SAME hub, credentials -> channels of the same hub. A row can therefore never
--    mix HUBs or workspaces; the database refuses it even for a superuser-less caller that skipped an RPC check.
--  * Channels are DISABLED by default and cannot be enabled in CP04 (check constraint). They are not destinations: no
--    publishing_destinations row, no automation row, no publisher/worker wiring. A later milestone (CP08) must relax the
--    constraint explicitly. HUB "inert" guarantees of CP03 remain true.
--  * Credentials: the database stores ONLY ciphertext produced by the app server (AES-256-GCM, key from server ENV, bound to
--    workspace/hub/channel/version). The database cannot decrypt (no key, no Vault), no role can SELECT the table, and no RPC
--    returns plaintext. get_channel_credential_ciphertext returns opaque ciphertext to a HUB manager for the server-only
--    health check; it is useless without the server key.
--  * Writes only through SECURITY DEFINER RPCs (search_path = ''), each starting with assert_hub_access. No DELETE anywhere:
--    channels/groups are archived, credentials are revoked (ciphertext wiped, metadata kept).
begin;

create table public.channel_groups (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  hub_id       uuid not null,
  name         text not null check (name = btrim(name) and char_length(name) between 1 and 100),
  platform     text check (platform in ('telegram', 'discord', 'facebook')),
  brand        text check (brand is null or (brand = btrim(brand) and char_length(brand) between 1 and 100)),
  status       text not null default 'active' check (status in ('active', 'archived')),
  created_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint channel_groups_hub_id_key unique (workspace_id, hub_id, id),
  constraint channel_groups_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create unique index channel_groups_name_key on public.channel_groups (workspace_id, hub_id, lower(name));
create index channel_groups_list_idx on public.channel_groups (workspace_id, hub_id, created_at, id);
create trigger channel_groups_set_updated_at before update on public.channel_groups for each row execute function public.set_updated_at();

create table public.social_channels (
  id                uuid primary key default gen_random_uuid(),
  workspace_id      uuid not null,
  hub_id            uuid not null,
  platform          text not null check (platform in ('telegram', 'discord', 'facebook')),
  name              text not null check (name = btrim(name) and char_length(name) between 1 and 100),
  -- Public identifier only (chat / channel / page id), same shapes as the existing publisher adapters. Never a secret.
  target_ref        text not null,
  status            text not null default 'active' check (status in ('active', 'archived')),
  enabled           boolean not null default false,
  credential_status text not null default 'none' check (credential_status in ('none', 'active', 'revoked')),
  credential_version integer not null default 0 check (credential_version >= 0),
  credential_updated_at timestamptz,
  health_status     text not null default 'unknown' check (health_status in ('unknown', 'ok', 'degraded', 'failing')),
  health_code       text check (health_code is null or health_code ~ '^[a-z_]{1,40}$'),
  identity_status   text not null default 'unknown' check (identity_status in ('unknown', 'ok', 'failed')),
  target_status     text not null default 'unknown' check (target_status in ('unknown', 'ok', 'failed')),
  publish_permission text not null default 'unverified' check (publish_permission in ('unverified', 'indicated', 'denied')),
  last_health_at    timestamptz,
  created_by        uuid references auth.users (id) on delete set null,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint social_channels_hub_id_key unique (workspace_id, hub_id, id),
  constraint social_channels_target_key unique (workspace_id, hub_id, platform, target_ref),
  constraint social_channels_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  constraint social_channels_target_shape check (
    (platform = 'telegram' and target_ref ~ '^-100[0-9]{5,18}$')
    or (platform in ('discord', 'facebook') and target_ref ~ '^[0-9]{5,25}$')),
  -- CP04: no channel may be enabled. Enabling belongs to a later, separately approved milestone.
  constraint social_channels_not_enabled check (not enabled),
  constraint social_channels_credential_consistent check ((credential_status = 'none') = (credential_version = 0))
);
create index social_channels_list_idx on public.social_channels (workspace_id, hub_id, created_at, id);
create trigger social_channels_set_updated_at before update on public.social_channels for each row execute function public.set_updated_at();

create table public.channel_group_members (
  workspace_id uuid not null,
  hub_id       uuid not null,
  group_id     uuid not null,
  channel_id   uuid not null,
  added_by     uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  primary key (group_id, channel_id),
  constraint channel_group_members_group_fkey foreign key (workspace_id, hub_id, group_id)
    references public.channel_groups (workspace_id, hub_id, id) on delete restrict,
  constraint channel_group_members_channel_fkey foreign key (workspace_id, hub_id, channel_id)
    references public.social_channels (workspace_id, hub_id, id) on delete restrict
);
create index channel_group_members_channel_idx on public.channel_group_members (workspace_id, hub_id, channel_id);

create table public.channel_credentials (
  workspace_id uuid not null,
  hub_id       uuid not null,
  channel_id   uuid primary key,
  version      integer not null check (version >= 1),
  key_id       text check (key_id is null or key_id ~ '^[a-z0-9]{4,32}$'),
  ciphertext   text check (ciphertext is null or char_length(ciphertext) between 40 and 4096),
  created_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  rotated_at   timestamptz,
  revoked_at   timestamptz,
  constraint channel_credentials_channel_fkey foreign key (workspace_id, hub_id, channel_id)
    references public.social_channels (workspace_id, hub_id, id) on delete restrict,
  -- revoked <=> ciphertext wiped
  constraint channel_credentials_revoked_wiped check ((revoked_at is null) = (ciphertext is not null) and (ciphertext is null) = (key_id is null))
);

-- Group/channel platform consistency and "only active rows" for membership changes.
create function contentpilot_private.guard_group_member()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_group public.channel_groups; v_channel public.social_channels;
begin
  select * into v_group from public.channel_groups g where (g.workspace_id, g.hub_id, g.id) = (new.workspace_id, new.hub_id, new.group_id);
  select * into v_channel from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (new.workspace_id, new.hub_id, new.channel_id);
  if v_group.status <> 'active' or v_channel.status <> 'active'
     or (v_group.platform is not null and v_group.platform <> v_channel.platform) then
    raise exception 'Channel cannot join this group' using errcode = '22023';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.guard_group_member() from public, anon, authenticated, service_role;
create trigger guard_group_member before insert on public.channel_group_members for each row execute function contentpilot_private.guard_group_member();

-- ---------------------------------------------------------------------------
-- RLS: reads need a HUB grant (viewer+). No API role can write directly; credentials are not readable at all.
-- ---------------------------------------------------------------------------
alter table public.channel_groups enable row level security;
alter table public.social_channels enable row level security;
alter table public.channel_group_members enable row level security;
alter table public.channel_credentials enable row level security;
revoke all on table public.channel_groups, public.social_channels, public.channel_group_members, public.channel_credentials
  from public, anon, authenticated, service_role;
grant select on table public.channel_groups, public.social_channels, public.channel_group_members to authenticated;

create policy "HUB viewers read groups" on public.channel_groups for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read channels" on public.social_channels for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read group members" on public.channel_group_members for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
-- channel_credentials: RLS on, no policy, no grant => unreadable through the API for every role.

-- audit rows of a HUB are also readable by its managers (replaces nothing; policies are OR-ed)
create policy "HUB managers read HUB audit" on public.hub_audit_events for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'manager'));

-- ---------------------------------------------------------------------------
-- Channel RPCs
-- ---------------------------------------------------------------------------
create function public.create_channel(p_workspace_id uuid, p_hub_id uuid, p_platform text, p_name text, p_target_ref text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := btrim(p_name); v_target text := btrim(p_target_ref);
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_platform not in ('telegram', 'discord', 'facebook') or v_name is null or char_length(v_name) not between 1 and 100
     or v_target is null
     or not ((p_platform = 'telegram' and v_target ~ '^-100[0-9]{5,18}$') or (p_platform in ('discord', 'facebook') and v_target ~ '^[0-9]{5,25}$')) then
    raise exception 'Invalid channel' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('channels:' || p_hub_id, 0));
  if (select count(*) from public.social_channels c where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id)) >= 1000 then
    raise exception 'Channel limit reached' using errcode = '54000';
  end if;
  insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref, created_by)
  values (p_workspace_id, p_hub_id, p_platform, v_name, v_target, (select auth.uid())) returning id into v_id;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'channel_created', v_id, 'platform:' || p_platform);
  return v_id;
end $$;

create function public.update_channel(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_name text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_name text := btrim(p_name);
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if v_name is null or char_length(v_name) not between 1 and 100 then raise exception 'Invalid channel' using errcode = '22023'; end if;
  update public.social_channels set name = v_name
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id) and status = 'active';
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
end $$;

-- Bulk archive / restore: at most 100 ids, all-or-nothing (any id outside this HUB aborts the whole call).
create function public.set_channels_status(p_workspace_id uuid, p_hub_id uuid, p_channel_ids uuid[], p_status text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_ids uuid[]; v_count integer;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_status not in ('active', 'archived') or p_channel_ids is null or cardinality(p_channel_ids) not between 1 and 100 then
    raise exception 'Invalid bulk request' using errcode = '22023';
  end if;
  select array_agg(distinct x) into v_ids from unnest(p_channel_ids) x;
  update public.social_channels c set status = p_status
   where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id) and c.id = any (v_ids) and c.status <> p_status;
  get diagnostics v_count = row_count;
  if (select count(*) from public.social_channels c where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id) and c.id = any (v_ids)) <> cardinality(v_ids) then
    raise exception 'Channel not found' using errcode = 'CP404';
  end if;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'channels_' || p_status, null, 'count:' || v_count);
  return v_count;
end $$;

-- ---------------------------------------------------------------------------
-- Group RPCs
-- ---------------------------------------------------------------------------
create function public.create_channel_group(p_workspace_id uuid, p_hub_id uuid, p_name text, p_platform text default null, p_brand text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := btrim(p_name); v_brand text := nullif(btrim(p_brand), '');
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if v_name is null or char_length(v_name) not between 1 and 100 or (v_brand is not null and char_length(v_brand) > 100)
     or (p_platform is not null and p_platform not in ('telegram', 'discord', 'facebook')) then
    raise exception 'Invalid group' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('groups:' || p_hub_id, 0));
  if (select count(*) from public.channel_groups g where (g.workspace_id, g.hub_id) = (p_workspace_id, p_hub_id)) >= 200 then
    raise exception 'Group limit reached' using errcode = '54000';
  end if;
  insert into public.channel_groups (workspace_id, hub_id, name, platform, brand, created_by)
  values (p_workspace_id, p_hub_id, v_name, p_platform, v_brand, (select auth.uid())) returning id into v_id;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'group_created', v_id, null);
  return v_id;
end $$;

create function public.set_channel_group_status(p_workspace_id uuid, p_hub_id uuid, p_group_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_status not in ('active', 'archived') then raise exception 'Invalid group' using errcode = '22023'; end if;
  update public.channel_groups set status = p_status where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_group_id);
  if not found then raise exception 'Group not found' using errcode = 'CP404'; end if;
end $$;

-- Bulk membership change (<= 100 channels), all-or-nothing. Channels and group must belong to this HUB.
create function public.change_group_members(p_workspace_id uuid, p_hub_id uuid, p_group_id uuid, p_channel_ids uuid[], p_action text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_ids uuid[]; v_count integer;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_action not in ('add', 'remove') or p_channel_ids is null or cardinality(p_channel_ids) not between 1 and 100 then
    raise exception 'Invalid bulk request' using errcode = '22023';
  end if;
  perform 1 from public.channel_groups g where (g.workspace_id, g.hub_id, g.id) = (p_workspace_id, p_hub_id, p_group_id) for share;
  if not found then raise exception 'Group not found' using errcode = 'CP404'; end if;
  select array_agg(distinct x) into v_ids from unnest(p_channel_ids) x;
  if (select count(*) from public.social_channels c where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id) and c.id = any (v_ids)) <> cardinality(v_ids) then
    raise exception 'Channel not found' using errcode = 'CP404';
  end if;
  if p_action = 'add' then
    insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id, added_by)
    select p_workspace_id, p_hub_id, p_group_id, x, (select auth.uid()) from unnest(v_ids) x on conflict do nothing;
  else
    delete from public.channel_group_members m
     where (m.workspace_id, m.hub_id, m.group_id) = (p_workspace_id, p_hub_id, p_group_id) and m.channel_id = any (v_ids);
  end if;
  get diagnostics v_count = row_count;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'group_members_' || p_action, p_group_id, 'count:' || v_count);
  return v_count;
end $$;

-- ---------------------------------------------------------------------------
-- Credential lifecycle (ciphertext only)
-- ---------------------------------------------------------------------------
-- Create or rotate. The app encrypts with AAD = workspace|hub|channel|version, so it first needs the NEXT version number.
create function public.next_credential_version(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare v_version integer;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  select c.credential_version + 1 into v_version from public.social_channels c
   where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id) and c.status = 'active';
  if v_version is null then raise exception 'Channel not found' using errcode = 'CP404'; end if;
  return v_version;
end $$;

create function public.store_channel_credential(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_version integer, p_key_id text, p_ciphertext text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_channel public.social_channels;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_key_id is null or p_key_id !~ '^[a-z0-9]{4,32}$' or p_ciphertext is null or char_length(p_ciphertext) not between 40 and 4096 then
    raise exception 'Invalid credential' using errcode = '22023';
  end if;
  select * into v_channel from public.social_channels c
   where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id) and c.status = 'active' for update;
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
  -- Optimistic: the ciphertext is bound to exactly the next version; a concurrent rotation makes this fail, never overwrite.
  if p_version is distinct from v_channel.credential_version + 1 then raise exception 'Version conflict' using errcode = '40001'; end if;
  insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext, created_by)
  values (p_workspace_id, p_hub_id, p_channel_id, p_version, p_key_id, p_ciphertext, (select auth.uid()))
  on conflict (channel_id) do update
    set version = excluded.version, key_id = excluded.key_id, ciphertext = excluded.ciphertext, rotated_at = now(), revoked_at = null;
  update public.social_channels set credential_status = 'active', credential_version = p_version, credential_updated_at = now(),
    health_status = 'unknown', health_code = null, identity_status = 'unknown', target_status = 'unknown', publish_permission = 'unverified', last_health_at = null
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id);
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, case when p_version = 1 then 'credential_created' else 'credential_rotated' end, p_channel_id, 'version:' || p_version);
end $$;

create function public.revoke_channel_credential(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  update public.channel_credentials set ciphertext = null, key_id = null, revoked_at = now()
   where (workspace_id, hub_id, channel_id) = (p_workspace_id, p_hub_id, p_channel_id) and revoked_at is null;
  if not found then raise exception 'Credential not found' using errcode = 'CP404'; end if;
  update public.social_channels set credential_status = 'revoked', credential_updated_at = now(), health_status = 'unknown', health_code = null,
    identity_status = 'unknown', target_status = 'unknown', publish_permission = 'unverified'
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id);
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'credential_revoked', p_channel_id, null);
end $$;

-- Opaque ciphertext for the server-only health check (a HUB manager's own server session). NOT plaintext: the database holds no key.
create function public.read_channel_credential_ciphertext(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid)
returns table (version integer, key_id text, ciphertext text) language plpgsql stable security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  return query select k.version, k.key_id, k.ciphertext from public.channel_credentials k
    join public.social_channels c on (c.workspace_id, c.hub_id, c.id) = (k.workspace_id, k.hub_id, k.channel_id)
   where (k.workspace_id, k.hub_id, k.channel_id) = (p_workspace_id, p_hub_id, p_channel_id)
     and k.revoked_at is null and c.status = 'active';
end $$;

-- Safe health result written by the server after a read-only check. Fixed vocabularies only; it is informational and must
-- never be used as an authorization or publish gate.
create function public.record_channel_health(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_health text, p_code text,
  p_identity text, p_target text, p_publish text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_health not in ('ok', 'degraded', 'failing') or p_identity not in ('ok', 'failed') or p_target not in ('ok', 'failed')
     or p_publish not in ('unverified', 'indicated', 'denied') or (p_code is not null and p_code !~ '^[a-z_]{1,40}$') then
    raise exception 'Invalid health result' using errcode = '22023';
  end if;
  update public.social_channels set health_status = p_health, health_code = p_code, identity_status = p_identity,
    target_status = p_target, publish_permission = p_publish, last_health_at = now()
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id) and status = 'active';
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.create_channel(uuid,uuid,text,text,text)', 'public.update_channel(uuid,uuid,uuid,text)',
    'public.set_channels_status(uuid,uuid,uuid[],text)', 'public.create_channel_group(uuid,uuid,text,text,text)',
    'public.set_channel_group_status(uuid,uuid,uuid,text)', 'public.change_group_members(uuid,uuid,uuid,uuid[],text)',
    'public.next_credential_version(uuid,uuid,uuid)', 'public.store_channel_credential(uuid,uuid,uuid,integer,text,text)',
    'public.revoke_channel_credential(uuid,uuid,uuid)', 'public.read_channel_credential_ciphertext(uuid,uuid,uuid)',
    'public.record_channel_health(uuid,uuid,uuid,text,text,text,text,text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;
