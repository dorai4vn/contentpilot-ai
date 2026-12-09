-- CP05: Platform Intelligence & Content Profiles (additive only; configuration only). See
-- docs/architecture/CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES.md.
--
--  * `content_profiles` (mutable pointer) + `content_profile_revisions` (IMMUTABLE: update/delete/truncate are refused by trigger and
--    no API role holds those privileges). Scope HUB -> Platform -> Brand -> Channel, each bound by composite FKs to the SAME
--    (workspace, hub) and, for channels, to the channel's own platform. One profile per target (unique index): no ambiguity.
--  * Brand is EXPLICIT: `channel_brand_assignments` has channel_id as primary key (a channel has at most one brand). A brand is never
--    inferred from group membership or from channel_groups.brand free text.
--  * EDITORIAL rules (stored, bounded, typed, normalised) are distinct from SYSTEM rules (code constants; only their policy
--    version + sha256 are registered here in `content_policy_versions`). Owner-only: mandatory flag, per-rule enabled flag,
--    HUB-wide `editorial_disabled`, restore defaults. Admin edits ordinary values only, never owner-controlled parts (enforced in
--    every RPC, so stale writes, direct RPC calls and lower scopes cannot bypass it).
--  * `content_profile_snapshots`: immutable reference to ALL ancestor (profile, revision) pairs + policy version/hash + channel,
--    ready for the CP06 `profile_revision_id` contract. No variant, job, queue or publisher is created or touched.
--  * ACL reuses CP04.1 `hub_access_role`: Owner = manager everywhere; Admin only where granted; Member read where granted; archived HUB denies all.
--  * Every write is a SECURITY DEFINER RPC (search_path = '') beginning with assert_hub_access; API roles have SELECT only (RLS).
-- Rollback: supabase/rollback/20261210090000_cp05_content_profiles_down.sql (manual, disposable DB only).
begin;

-- Needed so a profile/snapshot can reference (channel, platform) together by composite FK.
alter table public.social_channels add constraint social_channels_hub_id_platform_key unique (workspace_id, hub_id, id, platform);

-- ---------------------------------------------------------------------------
-- Policy registry (system rules live in code; the catalogue hash is registered by migration only)
-- ---------------------------------------------------------------------------
create table public.content_policy_versions (
  policy_version text primary key check (policy_version ~ '^[a-z0-9][a-z0-9._-]{2,39}$'),
  policy_hash    text not null check (policy_hash ~ '^[0-9a-f]{64}$'),
  registered_at  timestamptz not null default now(),
  constraint content_policy_versions_pair_key unique (policy_version, policy_hash)
);
insert into public.content_policy_versions (policy_version, policy_hash)
values ('cp05-2026-12-08', '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc');

create function contentpilot_private.refuse_change() returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'Immutable record' using errcode = '42501';
end $$;
revoke all on function contentpilot_private.refuse_change() from public, anon, authenticated, service_role;
create trigger content_policy_versions_immutable before update or delete on public.content_policy_versions
for each row execute function contentpilot_private.refuse_change();
create trigger content_policy_versions_no_truncate before truncate on public.content_policy_versions
for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table public.channel_brand_assignments (
  workspace_id uuid not null,
  hub_id       uuid not null,
  channel_id   uuid primary key,
  brand_key    text not null check (brand_key ~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'),
  assigned_by  uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint channel_brand_assignments_channel_fkey foreign key (workspace_id, hub_id, channel_id)
    references public.social_channels (workspace_id, hub_id, id) on delete restrict
);
create index channel_brand_assignments_brand_idx on public.channel_brand_assignments (workspace_id, hub_id, brand_key);
create trigger channel_brand_assignments_set_updated_at before update on public.channel_brand_assignments
for each row execute function public.set_updated_at();

create table public.content_profiles (
  id               uuid primary key default gen_random_uuid(),
  workspace_id     uuid not null,
  hub_id           uuid not null,
  scope            text not null check (scope in ('hub', 'platform', 'brand', 'channel')),
  platform         text check (platform in ('telegram', 'discord', 'facebook')),
  brand_key        text check (brand_key ~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'),
  channel_id       uuid,
  name             text not null check (name = btrim(name) and char_length(name) between 1 and 100),
  status           text not null default 'active' check (status in ('active', 'archived')),
  current_revision integer not null default 0 check (current_revision >= 0),
  created_by       uuid references auth.users (id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint content_profiles_hub_id_key unique (workspace_id, hub_id, id),
  constraint content_profiles_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  -- channel scope: the profile's platform is the channel's own platform (same workspace + HUB + platform), enforced by the FK.
  constraint content_profiles_channel_fkey foreign key (workspace_id, hub_id, channel_id, platform)
    references public.social_channels (workspace_id, hub_id, id, platform) on delete restrict,
  constraint content_profiles_scope_shape check (
    (scope = 'hub' and platform is null and brand_key is null and channel_id is null)
    or (scope = 'platform' and platform is not null and brand_key is null and channel_id is null)
    or (scope = 'brand' and brand_key is not null and platform is null and channel_id is null)
    or (scope = 'channel' and channel_id is not null and platform is not null and brand_key is null))
);
-- One profile per target, ever (archived keeps the slot): deterministic, never ambiguous.
create unique index content_profiles_target_key on public.content_profiles
  (workspace_id, hub_id, scope, coalesce(platform, ''), coalesce(brand_key, ''), coalesce(channel_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index content_profiles_list_idx on public.content_profiles (workspace_id, hub_id, scope, created_at, id);
create trigger content_profiles_set_updated_at before update on public.content_profiles
for each row execute function public.set_updated_at();

create table public.content_profile_revisions (
  workspace_id uuid not null,
  hub_id       uuid not null,
  profile_id   uuid not null,
  revision     integer not null check (revision >= 1),
  kind         text not null check (kind in ('create', 'edit', 'rule_toggle', 'editorial_all_off', 'editorial_all_on', 'restore_defaults')),
  rules        jsonb not null check (jsonb_typeof(rules) = 'object' and pg_column_size(rules) <= 8192),
  rules_hash   text not null check (rules_hash ~ '^[0-9a-f]{64}$'),
  created_by   uuid references auth.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  primary key (profile_id, revision),
  constraint content_profile_revisions_ref_key unique (workspace_id, hub_id, profile_id, revision),
  constraint content_profile_revisions_profile_fkey foreign key (workspace_id, hub_id, profile_id)
    references public.content_profiles (workspace_id, hub_id, id) on delete restrict
);
create trigger content_profile_revisions_immutable before update or delete on public.content_profile_revisions
for each row execute function contentpilot_private.refuse_change();
create trigger content_profile_revisions_no_truncate before truncate on public.content_profile_revisions
for each statement execute function contentpilot_private.refuse_change();

create table public.content_profile_snapshots (
  id                   uuid primary key default gen_random_uuid(),
  workspace_id         uuid not null,
  hub_id               uuid not null,
  channel_id           uuid not null,
  platform             text not null,
  brand_key            text,
  hub_profile_id       uuid, hub_revision       integer,
  platform_profile_id  uuid, platform_revision  integer,
  brand_profile_id     uuid, brand_revision     integer,
  channel_profile_id   uuid, channel_revision   integer,
  policy_version       text not null,
  policy_hash          text not null,
  ancestry_hash        text not null check (ancestry_hash ~ '^[0-9a-f]{64}$'),
  created_by           uuid references auth.users (id) on delete set null,
  created_at           timestamptz not null default now(),
  constraint content_profile_snapshots_ancestry_key unique (workspace_id, hub_id, ancestry_hash),
  constraint content_profile_snapshots_channel_fkey foreign key (workspace_id, hub_id, channel_id, platform)
    references public.social_channels (workspace_id, hub_id, id, platform) on delete restrict,
  constraint content_profile_snapshots_policy_fkey foreign key (policy_version, policy_hash)
    references public.content_policy_versions (policy_version, policy_hash) on delete restrict,
  constraint content_profile_snapshots_hub_rev_fkey foreign key (workspace_id, hub_id, hub_profile_id, hub_revision)
    references public.content_profile_revisions (workspace_id, hub_id, profile_id, revision) on delete restrict,
  constraint content_profile_snapshots_platform_rev_fkey foreign key (workspace_id, hub_id, platform_profile_id, platform_revision)
    references public.content_profile_revisions (workspace_id, hub_id, profile_id, revision) on delete restrict,
  constraint content_profile_snapshots_brand_rev_fkey foreign key (workspace_id, hub_id, brand_profile_id, brand_revision)
    references public.content_profile_revisions (workspace_id, hub_id, profile_id, revision) on delete restrict,
  constraint content_profile_snapshots_channel_rev_fkey foreign key (workspace_id, hub_id, channel_profile_id, channel_revision)
    references public.content_profile_revisions (workspace_id, hub_id, profile_id, revision) on delete restrict,
  constraint content_profile_snapshots_pairs check (
    (hub_profile_id is null) = (hub_revision is null) and (platform_profile_id is null) = (platform_revision is null)
    and (brand_profile_id is null) = (brand_revision is null) and (channel_profile_id is null) = (channel_revision is null)),
  constraint content_profile_snapshots_has_ancestor check (
    hub_profile_id is not null or platform_profile_id is not null or brand_profile_id is not null or channel_profile_id is not null)
);
create index content_profile_snapshots_channel_idx on public.content_profile_snapshots (workspace_id, hub_id, channel_id, created_at desc, id);
create trigger content_profile_snapshots_immutable before update or delete on public.content_profile_snapshots
for each row execute function contentpilot_private.refuse_change();
create trigger content_profile_snapshots_no_truncate before truncate on public.content_profile_snapshots
for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- RLS: SELECT only, HUB viewers+ (hub_access_role). No direct write for any API role.
-- ---------------------------------------------------------------------------
alter table public.content_policy_versions enable row level security;
alter table public.channel_brand_assignments enable row level security;
alter table public.content_profiles enable row level security;
alter table public.content_profile_revisions enable row level security;
alter table public.content_profile_snapshots enable row level security;
revoke all on table public.content_policy_versions, public.channel_brand_assignments, public.content_profiles,
  public.content_profile_revisions, public.content_profile_snapshots from public, anon, authenticated, service_role;
grant select on table public.content_policy_versions, public.channel_brand_assignments, public.content_profiles,
  public.content_profile_revisions, public.content_profile_snapshots to authenticated;

create policy "Signed-in users read policy versions" on public.content_policy_versions for select to authenticated using (true);
create policy "HUB viewers read brand assignments" on public.channel_brand_assignments for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read content profiles" on public.content_profiles for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read profile revisions" on public.content_profile_revisions for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read profile snapshots" on public.content_profile_snapshots for select to authenticated
using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

-- ---------------------------------------------------------------------------
-- Private helpers
-- ---------------------------------------------------------------------------
create function contentpilot_private.sha256_hex(p_text text) returns text language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_text, 'UTF8')), 'hex')
$$;

-- Validates AND normalises editorial rules (bounded, typed). Anything unknown or out of bounds => 22023. Never echoes values.
create function contentpilot_private.normalize_profile_rules(p_rules jsonb, p_scope text)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare
  v_key text; v_entry jsonb; v_val jsonb; v_fields jsonb := '{}'::jsonb; v_out jsonb; v_disabled boolean := false;
  v_term jsonb; v_text text; v_num numeric;
begin
  if p_rules is null or jsonb_typeof(p_rules) <> 'object' or p_scope not in ('hub', 'platform', 'brand', 'channel')
     or exists (select 1 from jsonb_object_keys(p_rules) k where k not in ('schema', 'editorial_disabled', 'fields'))
     or p_rules -> 'schema' is distinct from '1'::jsonb
     or jsonb_typeof(coalesce(p_rules -> 'fields', '{}'::jsonb)) <> 'object' then
    raise exception 'Invalid profile rules' using errcode = '22023';
  end if;
  if p_rules ? 'editorial_disabled' then
    if jsonb_typeof(p_rules -> 'editorial_disabled') <> 'boolean' then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
    v_disabled := (p_rules ->> 'editorial_disabled')::boolean;
    if v_disabled and p_scope <> 'hub' then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
  end if;
  for v_key, v_entry in select * from jsonb_each(coalesce(p_rules -> 'fields', '{}'::jsonb)) loop
    if jsonb_typeof(v_entry) <> 'object' or not (v_entry ? 'value')
       or exists (select 1 from jsonb_object_keys(v_entry) k where k not in ('value', 'mandatory', 'enabled'))
       or (v_entry ? 'mandatory' and jsonb_typeof(v_entry -> 'mandatory') <> 'boolean')
       or (v_entry ? 'enabled' and jsonb_typeof(v_entry -> 'enabled') <> 'boolean') then
      raise exception 'Invalid profile rules' using errcode = '22023';
    end if;
    v_val := v_entry -> 'value';
    if v_key in ('language', 'audience', 'tone', 'hook', 'format', 'emoji', 'cta') then
      if jsonb_typeof(v_val) <> 'string' then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
      v_text := v_val #>> '{}';
      if v_text ~ '[[:cntrl:]]' or char_length(v_text) not between 1 and 200
         or (v_key = 'language' and v_text !~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$')
         or (v_key = 'tone' and v_text not in ('neutral', 'direct', 'energetic', 'community', 'editorial', 'careful'))
         or (v_key = 'hook' and v_text not in ('none', 'question', 'fact', 'statement'))
         or (v_key = 'format' and v_text not in ('plain', 'markdown'))
         or (v_key = 'emoji' and v_text not in ('none', 'minimal', 'contextual'))
         or (v_key = 'cta' and v_text not in ('none', 'soft', 'direct')) then
        raise exception 'Invalid profile rules' using errcode = '22023';
      end if;
    elsif v_key in ('target_length', 'hashtags_max') then
      if jsonb_typeof(v_val) <> 'number' then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
      v_num := (v_val #>> '{}')::numeric;
      if v_num <> trunc(v_num) or (v_key = 'target_length' and v_num not between 1 and 4096)
         or (v_key = 'hashtags_max' and v_num not between 0 and 10) then
        raise exception 'Invalid profile rules' using errcode = '22023';
      end if;
    elsif v_key in ('preferred_terms', 'avoided_terms') then
      if jsonb_typeof(v_val) <> 'array' or jsonb_array_length(v_val) > 20 then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
      for v_term in select * from jsonb_array_elements(v_val) loop
        if jsonb_typeof(v_term) <> 'string' then raise exception 'Invalid profile rules' using errcode = '22023'; end if;
        v_text := v_term #>> '{}';
        if v_text ~ '[[:cntrl:]]' or v_text <> btrim(v_text) or char_length(v_text) not between 1 and 40 then
          raise exception 'Invalid profile rules' using errcode = '22023';
        end if;
      end loop;
    else
      raise exception 'Invalid profile rules' using errcode = '22023';
    end if;
    v_fields := v_fields || jsonb_build_object(v_key, jsonb_build_object(
      'value', v_val, 'mandatory', coalesce((v_entry ->> 'mandatory')::boolean, false), 'enabled', coalesce((v_entry ->> 'enabled')::boolean, true)));
  end loop;
  v_out := jsonb_build_object('schema', 1, 'fields', v_fields);
  if p_scope = 'hub' then v_out := v_out || jsonb_build_object('editorial_disabled', v_disabled); end if;
  return v_out;
end $$;

-- Non-owner edits may change ORDINARY values only. Owner-controlled parts (mandatory flag, enabled flag, mandatory values,
-- editorial_disabled) must be identical to the previous revision: 42501 otherwise.
create function contentpilot_private.assert_ordinary_edit(p_prev jsonb, p_new jsonb)
returns void language plpgsql immutable set search_path = '' as $$
declare v_key text; v_p jsonb; v_n jsonb;
begin
  if coalesce((p_prev ->> 'editorial_disabled')::boolean, false) <> coalesce((p_new ->> 'editorial_disabled')::boolean, false) then
    raise exception 'Owner-controlled change' using errcode = '42501';
  end if;
  for v_key in select k from (select jsonb_object_keys(p_prev -> 'fields') k union select jsonb_object_keys(p_new -> 'fields')) u loop
    v_p := p_prev -> 'fields' -> v_key; v_n := p_new -> 'fields' -> v_key;
    if v_p is not null and (v_p ->> 'mandatory')::boolean and v_n is distinct from v_p then raise exception 'Owner-controlled change' using errcode = '42501'; end if;
    if v_n is not null and (v_n ->> 'mandatory')::boolean and v_n is distinct from v_p then raise exception 'Owner-controlled change' using errcode = '42501'; end if;
    if v_n is not null and (v_n ->> 'enabled')::boolean is distinct from coalesce((v_p ->> 'enabled')::boolean, true) then
      raise exception 'Owner-controlled change' using errcode = '42501';
    end if;
    -- removing a disabled entry would silently re-enable it
    if v_n is null and v_p is not null and not (v_p ->> 'enabled')::boolean then raise exception 'Owner-controlled change' using errcode = '42501'; end if;
  end loop;
end $$;

-- Editorial PRESET defaults (proposed defaults, NOT platform mandates; nothing mandatory). Single source of truth for "restore defaults".
create function contentpilot_private.default_profile_rules(p_scope text, p_platform text)
returns jsonb language sql immutable set search_path = '' as $$
  select case
    when p_scope = 'hub' then '{"schema":1,"fields":{},"editorial_disabled":false}'::jsonb
    when p_scope = 'platform' and p_platform = 'telegram' then '{"schema":1,"fields":{
      "tone":{"value":"direct","mandatory":false,"enabled":true},"hook":{"value":"fact","mandatory":false,"enabled":true},
      "target_length":{"value":600,"mandatory":false,"enabled":true},"format":{"value":"plain","mandatory":false,"enabled":true},
      "emoji":{"value":"contextual","mandatory":false,"enabled":true},"hashtags_max":{"value":2,"mandatory":false,"enabled":true},
      "cta":{"value":"none","mandatory":false,"enabled":true}}}'::jsonb
    when p_scope = 'platform' and p_platform = 'discord' then '{"schema":1,"fields":{
      "tone":{"value":"community","mandatory":false,"enabled":true},"hook":{"value":"question","mandatory":false,"enabled":true},
      "target_length":{"value":900,"mandatory":false,"enabled":true},"format":{"value":"markdown","mandatory":false,"enabled":true},
      "emoji":{"value":"contextual","mandatory":false,"enabled":true},"hashtags_max":{"value":0,"mandatory":false,"enabled":true},
      "cta":{"value":"soft","mandatory":false,"enabled":true}}}'::jsonb
    when p_scope = 'platform' and p_platform = 'facebook' then '{"schema":1,"fields":{
      "tone":{"value":"careful","mandatory":false,"enabled":true},"hook":{"value":"statement","mandatory":false,"enabled":true},
      "target_length":{"value":700,"mandatory":false,"enabled":true},"format":{"value":"plain","mandatory":false,"enabled":true},
      "emoji":{"value":"minimal","mandatory":false,"enabled":true},"hashtags_max":{"value":3,"mandatory":false,"enabled":true},
      "cta":{"value":"soft","mandatory":false,"enabled":true}}}'::jsonb
    else '{"schema":1,"fields":{}}'::jsonb
  end
$$;

-- Appends the next revision (caller holds the profile row lock). The ONLY place that writes revisions.
create function contentpilot_private.append_profile_revision(p_profile_id uuid, p_rules jsonb, p_kind text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_next integer;
begin
  select * into v_p from public.content_profiles p where p.id = p_profile_id;
  v_next := v_p.current_revision + 1;
  insert into public.content_profile_revisions (workspace_id, hub_id, profile_id, revision, kind, rules, rules_hash, created_by)
  values (v_p.workspace_id, v_p.hub_id, v_p.id, v_next, p_kind, p_rules,
          contentpilot_private.sha256_hex(p_rules::text), (select auth.uid()));
  update public.content_profiles set current_revision = v_next where id = p_profile_id;
  return v_next;
end $$;

-- Deterministic ancestor resolution for ONE channel (shared by the read RPC and the snapshot writer).
-- No silent fallback: unknown/archived channel => CP404; an ARCHIVED ancestor profile => 22023 (never skipped).
-- A missing scope is simply absent. Caller must already have asserted HUB access.
create function contentpilot_private.channel_profile_ancestors(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid)
returns table (o_scope text, o_profile_id uuid, o_revision integer, o_rules_hash text, o_rules jsonb, o_platform text, o_brand_key text)
language plpgsql stable security definer set search_path = '' as $$
declare v_ch public.social_channels; v_brand text;
begin
  select * into v_ch from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id);
  if not found or v_ch.status <> 'active' then raise exception 'Channel not found' using errcode = 'CP404'; end if;
  select a.brand_key into v_brand from public.channel_brand_assignments a where a.channel_id = p_channel_id and (a.workspace_id, a.hub_id) = (p_workspace_id, p_hub_id);
  if exists (select 1 from public.content_profiles p where (p.workspace_id, p.hub_id) = (p_workspace_id, p_hub_id) and p.status = 'archived'
             and (p.scope = 'hub' or (p.scope = 'platform' and p.platform = v_ch.platform)
                  or (p.scope = 'brand' and p.brand_key = v_brand) or (p.scope = 'channel' and p.channel_id = p_channel_id))) then
    raise exception 'Ancestor profile archived' using errcode = '22023';
  end if;
  -- Fail closed: an assignment must point at an existing ACTIVE brand profile of this HUB (never a dangling/foreign brand) ...
  if v_brand is not null and not exists (select 1 from public.content_profiles p where (p.workspace_id, p.hub_id) = (p_workspace_id, p_hub_id)
                                          and p.scope = 'brand' and p.brand_key = v_brand and p.status = 'active') then
    raise exception 'Invalid brand assignment' using errcode = '22023';
  end if;
  -- ... and at least one profile must apply (no profile => no effective policy, never an implicit empty one).
  if not exists (select 1 from public.content_profiles p where (p.workspace_id, p.hub_id) = (p_workspace_id, p_hub_id) and p.status = 'active'
                 and (p.scope = 'hub' or (p.scope = 'platform' and p.platform = v_ch.platform)
                      or (p.scope = 'brand' and p.brand_key = v_brand) or (p.scope = 'channel' and p.channel_id = p_channel_id))) then
    raise exception 'No profile applies to this channel' using errcode = '22023';
  end if;
  return query
    select p.scope, p.id, r.revision, r.rules_hash, r.rules, v_ch.platform, v_brand
      from public.content_profiles p
      join public.content_profile_revisions r on (r.profile_id, r.revision) = (p.id, p.current_revision)
     where (p.workspace_id, p.hub_id) = (p_workspace_id, p_hub_id) and p.status = 'active'
       and (p.scope = 'hub' or (p.scope = 'platform' and p.platform = v_ch.platform)
            or (p.scope = 'brand' and p.brand_key = v_brand) or (p.scope = 'channel' and p.channel_id = p_channel_id))
     order by case p.scope when 'hub' then 1 when 'platform' then 2 when 'brand' then 3 else 4 end;
end $$;

-- TRUE when the profile's CURRENT revision carries any Owner-controlled editorial state (a mandatory rule, a disabled rule or the HUB
-- switch). Non-Owners may not archive/restore such a profile nor move a channel away from such a brand (no bypass by status or assignment).
create function contentpilot_private.profile_has_owner_controls(p_profile_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.content_profiles p
      join public.content_profile_revisions r on (r.profile_id, r.revision) = (p.id, p.current_revision)
     where p.id = p_profile_id
       and (coalesce((r.rules ->> 'editorial_disabled')::boolean, false)
            or exists (select 1 from jsonb_each(r.rules -> 'fields') f
                        where coalesce((f.value ->> 'mandatory')::boolean, false) or not coalesce((f.value ->> 'enabled')::boolean, true))))
$$;

revoke all on function contentpilot_private.sha256_hex(text), contentpilot_private.normalize_profile_rules(jsonb, text),
  contentpilot_private.profile_has_owner_controls(uuid),
  contentpilot_private.assert_ordinary_edit(jsonb, jsonb), contentpilot_private.default_profile_rules(text, text),
  contentpilot_private.append_profile_revision(uuid, jsonb, text), contentpilot_private.channel_profile_ancestors(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- RPCs (the only write path). Owner-only RPCs check the workspace role FIRST (42501 for everybody else, no oracle).
-- ---------------------------------------------------------------------------
create function public.create_content_profile(p_workspace_id uuid, p_hub_id uuid, p_scope text, p_platform text, p_brand_key text,
                                              p_channel_id uuid, p_name text, p_use_preset boolean default true)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := btrim(p_name); v_platform text := p_platform; v_rules jsonb; v_ch public.social_channels;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if v_name is null or char_length(v_name) not between 1 and 100 or p_scope not in ('hub', 'platform', 'brand', 'channel') then
    raise exception 'Invalid profile' using errcode = '22023';
  end if;
  if not ((p_scope = 'hub' and p_platform is null and p_brand_key is null and p_channel_id is null)
       or (p_scope = 'platform' and p_platform in ('telegram', 'discord', 'facebook') and p_brand_key is null and p_channel_id is null)
       or (p_scope = 'brand' and p_platform is null and p_channel_id is null and p_brand_key ~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$')
       or (p_scope = 'channel' and p_platform is null and p_brand_key is null and p_channel_id is not null)) then
    raise exception 'Invalid profile' using errcode = '22023';
  end if;
  -- The hub profile carries the Owner-only global editorial switch: Owner creates it.
  if p_scope = 'hub' and not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can create the HUB profile' using errcode = '42501';
  end if;
  if p_scope = 'channel' then
    select * into v_ch from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id);
    if not found or v_ch.status <> 'active' then raise exception 'Invalid profile' using errcode = '22023'; end if;
    v_platform := v_ch.platform;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('content_profiles:' || p_hub_id, 0));
  if (select count(*) from public.content_profiles p where (p.workspace_id, p.hub_id) = (p_workspace_id, p_hub_id)) >= 500 then
    raise exception 'Profile limit reached' using errcode = '54000';
  end if;
  v_rules := case when p_use_preset then contentpilot_private.default_profile_rules(p_scope, v_platform)
                  else contentpilot_private.default_profile_rules(p_scope, null) end;
  v_rules := contentpilot_private.normalize_profile_rules(v_rules, p_scope);
  insert into public.content_profiles (workspace_id, hub_id, scope, platform, brand_key, channel_id, name, created_by)
  values (p_workspace_id, p_hub_id, p_scope, v_platform, case when p_scope = 'brand' then p_brand_key end,
          case when p_scope = 'channel' then p_channel_id end, v_name, (select auth.uid())) returning id into v_id;
  perform contentpilot_private.append_profile_revision(v_id, v_rules, 'create');
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'profile_create', v_id, 'r1:' || p_scope);
  return v_id;
end $$;

-- Ordinary edit (new revision). Optimistic concurrency: p_expected_revision must equal the current revision (40001 otherwise).
create function public.save_content_profile_revision(p_workspace_id uuid, p_hub_id uuid, p_profile_id uuid, p_expected_revision integer, p_rules jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_prev jsonb; v_new jsonb; v_rev integer;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_expected_revision is null then raise exception 'Invalid request' using errcode = '22023'; end if; -- NULL never matches a revision
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.id) = (p_workspace_id, p_hub_id, p_profile_id) for update;
  if not found then raise exception 'Profile not found' using errcode = 'CP404'; end if;
  if v_p.status <> 'active' then raise exception 'Profile archived' using errcode = '22023'; end if;
  if v_p.current_revision is distinct from p_expected_revision then raise exception 'Revision conflict' using errcode = '40001'; end if;
  v_new := contentpilot_private.normalize_profile_rules(p_rules, v_p.scope);
  select r.rules into v_prev from public.content_profile_revisions r where (r.profile_id, r.revision) = (v_p.id, v_p.current_revision);
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    perform contentpilot_private.assert_ordinary_edit(v_prev, v_new);
  end if;
  if v_new = v_prev then return v_p.current_revision; end if; -- no-op: no empty revision
  v_rev := contentpilot_private.append_profile_revision(v_p.id, v_new, 'edit');
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'profile_edit', v_p.id, 'r' || v_rev || ':edit');
  return v_rev;
end $$;

-- Owner only: individually enable/disable one editorial rule of ONE profile (value kept; lossless re-enable).
create function public.set_content_profile_rule_enabled(p_workspace_id uuid, p_hub_id uuid, p_profile_id uuid, p_expected_revision integer,
                                                        p_field text, p_enabled boolean)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_rules jsonb; v_rev integer;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can toggle editorial rules' using errcode = '42501';
  end if;
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_expected_revision is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.id) = (p_workspace_id, p_hub_id, p_profile_id) for update;
  if not found then raise exception 'Profile not found' using errcode = 'CP404'; end if;
  if v_p.status <> 'active' then raise exception 'Profile archived' using errcode = '22023'; end if;
  if v_p.current_revision is distinct from p_expected_revision then raise exception 'Revision conflict' using errcode = '40001'; end if;
  select r.rules into v_rules from public.content_profile_revisions r where (r.profile_id, r.revision) = (v_p.id, v_p.current_revision);
  if p_enabled is null or p_field is null or p_field !~ '^[a-z_]{1,32}$' or not (v_rules -> 'fields' ? p_field) then
    raise exception 'Invalid rule' using errcode = '22023';
  end if;
  if (v_rules -> 'fields' -> p_field ->> 'enabled')::boolean = p_enabled then return v_p.current_revision; end if;
  v_rules := jsonb_set(v_rules, array['fields', p_field, 'enabled'], to_jsonb(p_enabled));
  v_rev := contentpilot_private.append_profile_revision(v_p.id, v_rules, 'rule_toggle');
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, case when p_enabled then 'profile_rule_on' else 'profile_rule_off' end, v_p.id,
                                         'r' || v_rev || ':' || p_field);
  return v_rev;
end $$;

-- Owner only: set/clear one MANDATORY editorial rule (value stays; only the flag changes). A mandatory value is Owner-edited via save.
create function public.set_content_profile_rule_mandatory(p_workspace_id uuid, p_hub_id uuid, p_profile_id uuid, p_expected_revision integer,
                                                          p_field text, p_mandatory boolean)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_rules jsonb; v_rev integer;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can set mandatory editorial rules' using errcode = '42501';
  end if;
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_expected_revision is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.id) = (p_workspace_id, p_hub_id, p_profile_id) for update;
  if not found then raise exception 'Profile not found' using errcode = 'CP404'; end if;
  if v_p.status <> 'active' then raise exception 'Profile archived' using errcode = '22023'; end if;
  if v_p.current_revision is distinct from p_expected_revision then raise exception 'Revision conflict' using errcode = '40001'; end if;
  select r.rules into v_rules from public.content_profile_revisions r where (r.profile_id, r.revision) = (v_p.id, v_p.current_revision);
  if p_mandatory is null or p_field is null or p_field !~ '^[a-z_]{1,32}$' or not (v_rules -> 'fields' ? p_field) then
    raise exception 'Invalid rule' using errcode = '22023';
  end if;
  if (v_rules -> 'fields' -> p_field ->> 'mandatory')::boolean = p_mandatory then return v_p.current_revision; end if;
  v_rules := jsonb_set(v_rules, array['fields', p_field, 'mandatory'], to_jsonb(p_mandatory));
  v_rev := contentpilot_private.append_profile_revision(v_p.id, v_rules, 'edit');
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, case when p_mandatory then 'profile_rule_lock' else 'profile_rule_unlock' end, v_p.id,
                                         'r' || v_rev || ':' || p_field);
  return v_rev;
end $$;

-- Owner only: HUB-wide master switch "disable ALL editorial rules" (stored on the HUB-scope profile, so every effective snapshot of
-- the HUB references it). Per-rule states are NOT rewritten: switching back restores them exactly. Creates the HUB profile on demand
-- (expected revision 0). System rules are not affected (they are not data).
create function public.set_hub_editorial_disabled(p_workspace_id uuid, p_hub_id uuid, p_expected_revision integer, p_disabled boolean)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_rules jsonb; v_rev integer; v_id uuid;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can disable editorial rules' using errcode = '42501';
  end if;
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_disabled is null or p_expected_revision is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('content_profiles:' || p_hub_id, 0));
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.scope) = (p_workspace_id, p_hub_id, 'hub') for update;
  if not found then
    if p_expected_revision is distinct from 0 then raise exception 'Revision conflict' using errcode = '40001'; end if;
    insert into public.content_profiles (workspace_id, hub_id, scope, name, created_by)
    values (p_workspace_id, p_hub_id, 'hub', 'HUB profile', (select auth.uid())) returning id into v_id;
    v_rules := contentpilot_private.normalize_profile_rules(jsonb_build_object('schema', 1, 'fields', '{}'::jsonb, 'editorial_disabled', p_disabled), 'hub');
    v_rev := contentpilot_private.append_profile_revision(v_id, v_rules, case when p_disabled then 'editorial_all_off' else 'editorial_all_on' end);
  else
    if v_p.status <> 'active' then raise exception 'Profile archived' using errcode = '22023'; end if;
    if v_p.current_revision is distinct from p_expected_revision then raise exception 'Revision conflict' using errcode = '40001'; end if;
    select r.rules into v_rules from public.content_profile_revisions r where (r.profile_id, r.revision) = (v_p.id, v_p.current_revision);
    if coalesce((v_rules ->> 'editorial_disabled')::boolean, false) = p_disabled then return v_p.current_revision; end if;
    v_rules := jsonb_set(v_rules, array['editorial_disabled'], to_jsonb(p_disabled));
    v_id := v_p.id;
    v_rev := contentpilot_private.append_profile_revision(v_id, v_rules, case when p_disabled then 'editorial_all_off' else 'editorial_all_on' end);
  end if;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, case when p_disabled then 'profile_all_off' else 'profile_all_on' end, v_id, 'r' || v_rev || ':all');
  return v_rev;
end $$;

-- Owner only: new revision with the proposed preset defaults (all rules enabled, none mandatory, HUB switch off). History is kept.
create function public.restore_content_profile_defaults(p_workspace_id uuid, p_hub_id uuid, p_profile_id uuid, p_expected_revision integer)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles; v_rules jsonb; v_rev integer;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can restore defaults' using errcode = '42501';
  end if;
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_expected_revision is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.id) = (p_workspace_id, p_hub_id, p_profile_id) for update;
  if not found then raise exception 'Profile not found' using errcode = 'CP404'; end if;
  if v_p.status <> 'active' then raise exception 'Profile archived' using errcode = '22023'; end if;
  if v_p.current_revision is distinct from p_expected_revision then raise exception 'Revision conflict' using errcode = '40001'; end if;
  v_rules := contentpilot_private.normalize_profile_rules(
    contentpilot_private.default_profile_rules(v_p.scope, case when v_p.scope = 'platform' then v_p.platform end), v_p.scope);
  v_rev := contentpilot_private.append_profile_revision(v_p.id, v_rules, 'restore_defaults');
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'profile_restore', v_p.id, 'r' || v_rev || ':defaults');
  return v_rev;
end $$;

-- Archive / restore a profile (data kept). The HUB profile (global switch holder) is Owner-only. An archived ancestor makes the
-- channel resolution FAIL (never silently skipped).
create function public.set_content_profile_status(p_workspace_id uuid, p_hub_id uuid, p_profile_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_p public.content_profiles;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_status not in ('active', 'archived') then raise exception 'Invalid status' using errcode = '22023'; end if;
  select * into v_p from public.content_profiles p where (p.workspace_id, p.hub_id, p.id) = (p_workspace_id, p_hub_id, p_profile_id) for update;
  if not found then raise exception 'Profile not found' using errcode = 'CP404'; end if;
  if v_p.scope = 'hub' and not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change the HUB profile' using errcode = '42501';
  end if;
  if v_p.status = p_status then return; end if;
  -- Archive/restore must not be a way around Owner controls: a profile with a mandatory/disabled rule is Owner-managed.
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) and contentpilot_private.profile_has_owner_controls(v_p.id) then
    raise exception 'Owner-controlled change' using errcode = '42501';
  end if;
  update public.content_profiles set status = p_status where id = v_p.id;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'profile_' || p_status, v_p.id, null);
end $$;

-- Explicit brand assignment of ONE channel (p_brand_key null = unassign). Never inferred from groups.
create function public.assign_channel_brand(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_brand_key text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_old text; v_old_profile uuid; v_new_profile uuid; v_owner boolean;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if not exists (select 1 from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id) and c.status = 'active') then
    raise exception 'Channel not found' using errcode = 'CP404';
  end if;
  if p_brand_key is not null and p_brand_key !~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$' then raise exception 'Invalid brand' using errcode = '22023'; end if;
  -- Serialised with the snapshot writer (same per-channel lock): a snapshot never sees a half-changed assignment.
  perform pg_advisory_xact_lock(hashtextextended('content_profile_snapshots:' || p_channel_id, 0));
  v_owner := public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]);
  select a.brand_key into v_old from public.channel_brand_assignments a where a.channel_id = p_channel_id and (a.workspace_id, a.hub_id) = (p_workspace_id, p_hub_id);
  if v_old is not distinct from p_brand_key then return; end if; -- no-op
  -- Lock the OLD and NEW brand profile rows (the same row locks the Owner RPCs / save / status take) in deterministic id order, so the
  -- target validation and the Owner-controls check below read FRESH committed state: a concurrent uncommitted Owner change (mandatory /
  -- disabled / archive) on either brand makes this call wait, then decide on the committed result. Lock order: channel advisory lock ->
  -- profile rows by id. No other RPC takes a profile row lock and then the channel lock, so there is no deadlock cycle.
  perform 1 from public.content_profiles p
   where (p.workspace_id, p.hub_id, p.scope) = (p_workspace_id, p_hub_id, 'brand') and p.brand_key in (v_old, p_brand_key)
   order by p.id for update;
  -- Target must be an existing ACTIVE brand profile of THIS HUB (re-validated after the lock): brands are defined by their profile.
  if p_brand_key is not null then
    select p.id into v_new_profile from public.content_profiles p
     where (p.workspace_id, p.hub_id, p.scope, p.brand_key) = (p_workspace_id, p_hub_id, 'brand', p_brand_key) and p.status = 'active';
    if v_new_profile is null then raise exception 'Invalid brand' using errcode = '22023'; end if;
  end if;
  -- Leaving a brand whose profile carries Owner-controlled rules (mandatory/disabled) is Owner-only (covers reassign and unassign).
  if v_old is not null and not v_owner then
    select p.id into v_old_profile from public.content_profiles p
     where (p.workspace_id, p.hub_id, p.scope, p.brand_key) = (p_workspace_id, p_hub_id, 'brand', v_old);
    if v_old_profile is not null and contentpilot_private.profile_has_owner_controls(v_old_profile) then
      raise exception 'Owner-controlled change' using errcode = '42501';
    end if;
  end if;
  if p_brand_key is null then
    delete from public.channel_brand_assignments a where a.channel_id = p_channel_id and (a.workspace_id, a.hub_id) = (p_workspace_id, p_hub_id);
    perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'brand_clear', p_channel_id, null);
    return;
  end if;
  insert into public.channel_brand_assignments (workspace_id, hub_id, channel_id, brand_key, assigned_by)
  values (p_workspace_id, p_hub_id, p_channel_id, p_brand_key, (select auth.uid()))
  on conflict (channel_id) do update set brand_key = excluded.brand_key, assigned_by = excluded.assigned_by;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'brand_assign', p_channel_id, 'brand:' || p_brand_key);
end $$;

-- Read: the current ancestor layers of one channel (viewer+). Same deterministic function the snapshot writer uses.
create function public.get_channel_profile_ancestors(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid)
returns table (scope text, profile_id uuid, revision integer, rules_hash text, rules jsonb, platform text, brand_key text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'viewer');
  return query select a.o_scope, a.o_profile_id, a.o_revision, a.o_rules_hash, a.o_rules, a.o_platform, a.o_brand_key
    from contentpilot_private.channel_profile_ancestors(p_workspace_id, p_hub_id, p_channel_id) a;
end $$;

-- Immutable effective snapshot: ALL ancestor (profile, revision) pairs + policy version/hash. Idempotent per ancestry.
-- The policy pair must be registered (by migration); the effective profile itself is recomputed by the pure resolver from these references.
create function public.create_content_profile_snapshot(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_policy_version text, p_policy_hash text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_ch public.social_channels; v_brand text; v_ids uuid[] := array[null, null, null, null]::uuid[]; v_revs integer[] := array[null, null, null, null]::integer[];
        a record; v_i integer; v_hash text; v_id uuid; v_seed text;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if not exists (select 1 from public.content_policy_versions v where (v.policy_version, v.policy_hash) = (p_policy_version, p_policy_hash)) then
    raise exception 'Unknown policy version' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('content_profile_snapshots:' || p_channel_id, 0));
  select * into v_ch from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id);
  v_seed := 'ch:' || p_channel_id || '|pol:' || p_policy_version || ':' || p_policy_hash;
  for a in select * from contentpilot_private.channel_profile_ancestors(p_workspace_id, p_hub_id, p_channel_id) loop
    v_i := case a.o_scope when 'hub' then 1 when 'platform' then 2 when 'brand' then 3 else 4 end;
    v_ids[v_i] := a.o_profile_id; v_revs[v_i] := a.o_revision; v_brand := a.o_brand_key;
    v_seed := v_seed || '|' || a.o_scope || ':' || a.o_profile_id || ':' || a.o_revision || ':' || a.o_rules_hash;
  end loop;
  if v_ids = array[null, null, null, null]::uuid[] then raise exception 'No profile applies to this channel' using errcode = '22023'; end if;
  -- The brand comes ONLY from the ancestor rows above (one coherent read under the per-channel lock that assign_channel_brand also
  -- takes): brand_key and brand_revision can never come from different assignments.
  v_hash := contentpilot_private.sha256_hex(v_seed || '|brand:' || coalesce(v_brand, ''));
  select s.id into v_id from public.content_profile_snapshots s where (s.workspace_id, s.hub_id, s.ancestry_hash) = (p_workspace_id, p_hub_id, v_hash);
  if found then return v_id; end if;
  insert into public.content_profile_snapshots (workspace_id, hub_id, channel_id, platform, brand_key,
    hub_profile_id, hub_revision, platform_profile_id, platform_revision, brand_profile_id, brand_revision, channel_profile_id, channel_revision,
    policy_version, policy_hash, ancestry_hash, created_by)
  values (p_workspace_id, p_hub_id, p_channel_id, v_ch.platform, v_brand, v_ids[1], v_revs[1], v_ids[2], v_revs[2], v_ids[3], v_revs[3], v_ids[4], v_revs[4],
    p_policy_version, p_policy_hash, v_hash, (select auth.uid())) returning id into v_id;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'profile_snapshot', v_id, null);
  return v_id;
end $$;

revoke all on function public.create_content_profile(uuid, uuid, text, text, text, uuid, text, boolean),
  public.save_content_profile_revision(uuid, uuid, uuid, integer, jsonb),
  public.set_content_profile_rule_enabled(uuid, uuid, uuid, integer, text, boolean),
  public.set_content_profile_rule_mandatory(uuid, uuid, uuid, integer, text, boolean),
  public.set_hub_editorial_disabled(uuid, uuid, integer, boolean),
  public.restore_content_profile_defaults(uuid, uuid, uuid, integer),
  public.set_content_profile_status(uuid, uuid, uuid, text),
  public.assign_channel_brand(uuid, uuid, uuid, text),
  public.get_channel_profile_ancestors(uuid, uuid, uuid),
  public.create_content_profile_snapshot(uuid, uuid, uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.create_content_profile(uuid, uuid, text, text, text, uuid, text, boolean),
  public.save_content_profile_revision(uuid, uuid, uuid, integer, jsonb),
  public.set_content_profile_rule_enabled(uuid, uuid, uuid, integer, text, boolean),
  public.set_content_profile_rule_mandatory(uuid, uuid, uuid, integer, text, boolean),
  public.set_hub_editorial_disabled(uuid, uuid, integer, boolean),
  public.restore_content_profile_defaults(uuid, uuid, uuid, integer),
  public.set_content_profile_status(uuid, uuid, uuid, text),
  public.assign_channel_brand(uuid, uuid, uuid, text),
  public.get_channel_profile_ancestors(uuid, uuid, uuid),
  public.create_content_profile_snapshot(uuid, uuid, uuid, text, text) to authenticated;

commit;
