-- CP06: DB-side source-rights guard on image persistence and binding (no bypass through direct engine image RPCs).
--  * record_story_image (also reached via store_and_record_story_image): the story's LATEST source revision must be pinned to a reuse-authorized policy and
--    the image's source_url must be https on a host (or subdomain) of that policy. Checked BEFORE the idempotent replay branch, so a replay under a changed policy is refused.
--  * bind_variant_asset: the revision the selection pinned (its latest source revision) must carry an authorizing pin and the cached asset's source_url must still be inside
--    the pinned policy hosts; also checked before the idempotent re-bind return (an already-bound candidate is re-verified).
--  * get_image_rights_status: engine read the runner uses to re-verify the cached asset against the pinned policy (also for already-bound channels).
-- Violations raise CP621 (message = reason). Additive: bodies otherwise identical to 20261211130000_cp06_image_assets.sql.
-- Rollback: supabase/rollback/20261212130000_cp06_image_rights_guard_down.sql
begin;
-- null = authorized, otherwise the denial reason. p_revision null = the story's latest source revision.
create function contentpilot_private.cp06_image_rights_reason(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_revision integer, p_url text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_rev integer := p_revision; p public.cv_source_rights_policies; v_host text;
begin
  if v_rev is null then
    select max(r.revision) into v_rev from public.cv_source_revisions r where (r.workspace_id, r.hub_id, r.story_id) = (p_workspace_id, p_hub_id, p_story_id);
  end if;
  select pol.* into p from public.cv_source_rights_pins pn join public.cv_source_rights_policies pol on pol.id = pn.policy_id
   where (pn.workspace_id, pn.hub_id, pn.story_id, pn.revision) = (p_workspace_id, p_hub_id, p_story_id, v_rev);
  if not found then return 'source_rights_not_pinned'; end if;
  if not p.reuse_authorized then return 'source_rights_denied'; end if;
  -- https only, no userinfo (the host class excludes '@'), optional port; hosts compare exactly or as a dot-delimited subdomain
  v_host := lower(substring(coalesce(p_url, '') from '^https://([^/:?#@\s]+)(?::[0-9]+)?(?:[/?#]|$)'));
  if v_host is null or not exists (select 1 from unnest(p.allowed_hosts) a where v_host = a or right(v_host, char_length(a) + 1) = '.' || a) then
    return 'source_host_not_allowed';
  end if;
  return null;
end $$;
create function contentpilot_private.cp06_assert_image_rights(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_revision integer, p_url text) returns void
language plpgsql stable security definer set search_path = '' as $$
declare v text := contentpilot_private.cp06_image_rights_reason(p_workspace_id, p_hub_id, p_story_id, p_revision, p_url);
begin
  if v is not null then raise exception '%', v using errcode = 'CP621'; end if;
end $$;
revoke all on function contentpilot_private.cp06_image_rights_reason(uuid, uuid, uuid, integer, text), contentpilot_private.cp06_assert_image_rights(uuid, uuid, uuid, integer, text)
  from public, anon, authenticated, service_role;

create or replace function public.record_story_image(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_source_kind text, p_source_url text, p_retrieved_at timestamptz,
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
  perform contentpilot_private.cp06_assert_image_rights(p_workspace_id, p_hub_id, p_story_id, null, p_source_url);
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

create or replace function public.bind_variant_asset(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer, p_asset_id uuid, p_spec_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.cv_variant_revisions; v_platform text; b public.cv_variant_asset_bindings; v_rev integer; v_url text;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then raise exception 'Revision not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || r.story_id, 0));
  select v.platform into v_platform from public.cv_variants v where v.id = p_variant_id;
  if v_platform is distinct from (case p_spec_key when 'telegram_photo' then 'telegram' when 'discord_image' then 'discord' when 'facebook_post' then 'facebook' end) then
    raise exception 'Spec does not match the channel platform' using errcode = 'CP603';
  end if;
  -- rights of the EXACT source revision the selection pinned vs the cached asset's provenance (a missing/foreign asset is left to the composite FK below)
  select max(ss.source_revision) into v_rev from public.cv_selection_sources ss where ss.selection_id = r.selection_id;
  select a.source_url into v_url from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.story_id, a.id) = (p_workspace_id, p_hub_id, r.story_id, p_asset_id);
  if found then perform contentpilot_private.cp06_assert_image_rights(p_workspace_id, p_hub_id, r.story_id, v_rev, v_url); end if;
  select * into b from public.cv_variant_asset_bindings x where (x.variant_id, x.revision) = (p_variant_id, p_revision);
  if found then
    if (b.asset_id, b.spec_key) = (p_asset_id, p_spec_key) then return; end if;
    raise exception 'idempotency_conflict' using errcode = 'CP602';
  end if;
  -- the composite FK rejects another story's asset / a missing derivative (23503)
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
  values (p_workspace_id, p_hub_id, p_variant_id, p_revision, r.selection_id, r.story_id, p_asset_id, p_spec_key);
end $$;

-- Engine read: is the story's cached original still authorized by the policy pinned to the selection's latest source revision?
create function public.get_image_rights_status(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.cv_selections; v_rev integer; v_url text; v_reason text;
begin
  select * into s from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  select max(ss.source_revision) into v_rev from public.cv_selection_sources ss where ss.selection_id = s.id;
  select a.source_url into v_url from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.story_id) = (s.workspace_id, s.hub_id, s.story_id);
  if not found then return jsonb_build_object('revision', v_rev, 'asset', false); end if;
  v_reason := contentpilot_private.cp06_image_rights_reason(s.workspace_id, s.hub_id, s.story_id, v_rev, v_url);
  return jsonb_build_object('revision', v_rev, 'asset', true, 'authorized', v_reason is null, 'reason', v_reason);
end $$;
revoke all on function public.get_image_rights_status(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_image_rights_status(uuid, uuid, uuid) to contentpilot_cp06_engine;
commit;
