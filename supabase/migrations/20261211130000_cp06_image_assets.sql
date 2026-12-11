-- CP06 step 3: shared image persistence (design §6.4): one original per story, shared derivatives, revision binding.
-- Additive. Metadata + blob_ref only: the DB cannot recompute hashes of bytes it does not hold, so byte/hash/dimension checks run in the
-- (not yet wired) TS worker and the DB stores them immutably with shape checks. Engine-role RPCs only; Off blocks new work; no service-role.
-- Rollback: supabase/rollback/20261211130000_cp06_image_assets_down.sql
begin;

create table public.cv_image_assets (
  id                uuid primary key default gen_random_uuid(),
  workspace_id      uuid not null,
  hub_id            uuid not null,
  story_id          uuid not null,
  source_kind       text not null check (source_kind in ('rss', 'article', 'search')),
  source_url        text not null check (source_url ~ '^https://[^[:space:]]+$' and char_length(source_url) <= 2048),
  retrieved_at      timestamptz not null,
  -- rss/article: publisher feed, no licence claimed. search: only independently verified page-level evidence (never self-asserted).
  rights_status     text not null check (rights_status in ('publisher_feed', 'verified_reusable')),
  rights_evidence   jsonb not null default '{}' check (jsonb_typeof(rights_evidence) = 'object' and pg_column_size(rights_evidence) <= 8192),
  relevance_evidence jsonb not null default '{}' check (jsonb_typeof(relevance_evidence) = 'object' and pg_column_size(relevance_evidence) <= 8192),
  sha256            text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  mime              text not null check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  width             integer not null check (width between 400 and 8000),
  height            integer not null check (height between 400 and 8000),
  bytes             integer not null check (bytes between 1 and 2097152),
  blob_ref          text not null check (char_length(blob_ref) between 1 and 512),
  policy_version    text not null check (char_length(policy_version) between 1 and 64),
  created_at        timestamptz not null default now(),
  constraint cv_image_assets_kind_rights check ((source_kind = 'search') = (rights_status = 'verified_reusable')),
  constraint cv_image_assets_search_evidence check (source_kind <> 'search' or (rights_evidence <> '{}'::jsonb and relevance_evidence <> '{}'::jsonb)),
  constraint cv_image_assets_one_per_story unique (story_id),
  constraint cv_image_assets_scope_key unique (workspace_id, hub_id, story_id, id),
  constraint cv_image_assets_hash_key unique (id, sha256),
  -- the same bytes can never back two stories of one workspace (D-11 cross-story reuse)
  constraint cv_image_assets_ws_hash unique (workspace_id, sha256),
  constraint cv_image_assets_story_fkey foreign key (workspace_id, hub_id, story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict
);

create table public.cv_image_derivatives (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null,
  hub_id         uuid not null,
  story_id       uuid not null,
  asset_id       uuid not null,
  spec_key       text not null check (spec_key in ('telegram_photo', 'discord_image', 'facebook_post')),
  derivation_key text not null check (derivation_key ~ '^[0-9a-f]{64}$'),
  parent_sha256  text not null check (parent_sha256 ~ '^[0-9a-f]{64}$'),
  sha256         text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  mime           text not null check (mime = 'image/jpeg'),
  width          integer not null check (width between 1 and 1280),
  height         integer not null check (height between 1 and 1280),
  bytes          integer not null check (bytes between 1 and 8388608),
  blob_ref       text not null check (char_length(blob_ref) between 1 and 512),
  created_at     timestamptz not null default now(),
  constraint cv_image_derivatives_spec_key unique (asset_id, spec_key),
  constraint cv_image_derivatives_scope_key unique (workspace_id, hub_id, story_id, asset_id, spec_key),
  constraint cv_image_derivatives_asset_fkey foreign key (workspace_id, hub_id, story_id, asset_id)
    references public.cv_image_assets (workspace_id, hub_id, story_id, id) on delete restrict,
  constraint cv_image_derivatives_parent_fkey foreign key (asset_id, parent_sha256) references public.cv_image_assets (id, sha256) on delete restrict
);

-- One binding per variant revision; the story is carried through both composite FKs, so another story's asset is a FK violation.
create table public.cv_variant_asset_bindings (
  workspace_id uuid not null,
  hub_id       uuid not null,
  variant_id   uuid not null,
  revision     integer not null,
  selection_id uuid not null,
  story_id     uuid not null,
  asset_id     uuid not null,
  spec_key     text not null,
  created_at   timestamptz not null default now(),
  primary key (variant_id, revision),
  constraint cv_variant_asset_bindings_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision, selection_id, story_id)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, selection_id, story_id) on delete restrict,
  constraint cv_variant_asset_bindings_derivative_fkey foreign key (workspace_id, hub_id, story_id, asset_id, spec_key)
    references public.cv_image_derivatives (workspace_id, hub_id, story_id, asset_id, spec_key) on delete restrict
);

do $$ declare t text; begin
  foreach t in array array['cv_image_assets', 'cv_image_derivatives', 'cv_variant_asset_bindings'] loop
    execute format('create trigger %I before update or delete on public.%I for each row execute function contentpilot_private.refuse_change()', t || '_immutable', t);
    execute format('create trigger %I before truncate on public.%I for each statement execute function contentpilot_private.refuse_change()', t || '_no_truncate', t);
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.has_hub_access(workspace_id, hub_id, ''viewer''))', 'HUB viewers read ' || t, t);
  end loop;
end $$;

-- N (engine only). Same story + same bytes = idempotent (returns the id); other bytes for the story, or bytes already bound to another story = CONFLICT.
-- Lock order: story lock, then the (workspace, sha256) key (design §6.4).
create function public.record_story_image(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_source_kind text, p_source_url text, p_retrieved_at timestamptz,
  p_rights_evidence jsonb, p_relevance_evidence jsonb, p_sha256 text, p_mime text, p_width integer, p_height integer, p_bytes integer, p_blob_ref text,
  p_policy_version text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v public.cv_image_assets; v_status text;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('cv_img:' || p_workspace_id || ':' || p_sha256, 0));
  if not exists (select 1 from public.cv_stories s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_story_id)) then
    raise exception 'Story not found' using errcode = 'CP404';
  end if;
  select * into v from public.cv_image_assets a where a.story_id = p_story_id;
  if found then
    if v.sha256 = p_sha256 and v.source_kind = p_source_kind and v.source_url = p_source_url then return v.id; end if;
    raise exception 'idempotency_conflict' using errcode = 'CP602'; -- one original per story
  end if;
  if exists (select 1 from public.cv_image_assets a where (a.workspace_id, a.sha256) = (p_workspace_id, p_sha256)) then
    raise exception 'image_cross_story_reuse' using errcode = 'CP602';
  end if;
  v_status := case when p_source_kind = 'search' then 'verified_reusable' else 'publisher_feed' end;
  insert into public.cv_image_assets (workspace_id, hub_id, story_id, source_kind, source_url, retrieved_at, rights_status, rights_evidence, relevance_evidence,
    sha256, mime, width, height, bytes, blob_ref, policy_version)
  values (p_workspace_id, p_hub_id, p_story_id, p_source_kind, p_source_url, p_retrieved_at, v_status, coalesce(p_rights_evidence, '{}'), coalesce(p_relevance_evidence, '{}'),
    p_sha256, p_mime, p_width, p_height, p_bytes, p_blob_ref, p_policy_version) returning * into v;
  return v.id;
end $$;

-- N (engine only). Same (asset, spec) with identical bytes = idempotent; different bytes = conflict. Concurrent callers serialise on the story lock.
create function public.record_image_derivative(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_asset_id uuid, p_spec_key text, p_derivation_key text,
  p_sha256 text, p_width integer, p_height integer, p_bytes integer, p_blob_ref text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_asset public.cv_image_assets; v public.cv_image_derivatives;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  select * into v_asset from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.story_id, a.id) = (p_workspace_id, p_hub_id, p_story_id, p_asset_id);
  if not found then raise exception 'Asset not found' using errcode = 'CP404'; end if;
  select * into v from public.cv_image_derivatives d where (d.asset_id, d.spec_key) = (p_asset_id, p_spec_key);
  if found then
    if (v.derivation_key, v.sha256, v.bytes, v.blob_ref) = (p_derivation_key, p_sha256, p_bytes, p_blob_ref) then return v.id; end if;
    raise exception 'idempotency_conflict' using errcode = 'CP602';
  end if;
  insert into public.cv_image_derivatives (workspace_id, hub_id, story_id, asset_id, spec_key, derivation_key, parent_sha256, sha256, mime, width, height, bytes, blob_ref)
  values (p_workspace_id, p_hub_id, p_story_id, p_asset_id, p_spec_key, p_derivation_key, v_asset.sha256, p_sha256, 'image/jpeg', p_width, p_height, p_bytes, p_blob_ref)
  returning * into v;
  return v.id;
end $$;

-- N (engine only). Binds a revision to its story's derivative; the derivative must be for the variant's platform. Idempotent on the identical binding.
create function public.bind_variant_asset(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer, p_asset_id uuid, p_spec_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.cv_variant_revisions; v_platform text; b public.cv_variant_asset_bindings;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then raise exception 'Revision not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || r.story_id, 0));
  select v.platform into v_platform from public.cv_variants v where v.id = p_variant_id;
  if v_platform is distinct from (case p_spec_key when 'telegram_photo' then 'telegram' when 'discord_image' then 'discord' when 'facebook_post' then 'facebook' end) then
    raise exception 'Spec does not match the channel platform' using errcode = 'CP603';
  end if;
  select * into b from public.cv_variant_asset_bindings x where (x.variant_id, x.revision) = (p_variant_id, p_revision);
  if found then
    if (b.asset_id, b.spec_key) = (p_asset_id, p_spec_key) then return; end if;
    raise exception 'idempotency_conflict' using errcode = 'CP602';
  end if;
  -- the composite FK rejects another story's asset / a missing derivative (23503)
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
  values (p_workspace_id, p_hub_id, p_variant_id, p_revision, r.selection_id, r.story_id, p_asset_id, p_spec_key);
end $$;

revoke all on function public.record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, text, text, integer, integer, integer, text, text),
  public.record_image_derivative(uuid, uuid, uuid, uuid, text, text, text, integer, integer, integer, text),
  public.bind_variant_asset(uuid, uuid, uuid, integer, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, text, text, integer, integer, integer, text, text),
  public.record_image_derivative(uuid, uuid, uuid, uuid, text, text, text, integer, integer, integer, text),
  public.bind_variant_asset(uuid, uuid, uuid, integer, uuid, text) to contentpilot_cp06_engine;
commit;
