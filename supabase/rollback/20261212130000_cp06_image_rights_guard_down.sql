-- MANUAL rollback of 20261212130000_cp06_image_rights_guard.sql (disposable DB / Owner-approved only). Run FIRST. Restores the 20261211130000 bodies; existing rows untouched.
begin;
drop function if exists public.get_image_rights_status(uuid, uuid, uuid);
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
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
  values (p_workspace_id, p_hub_id, p_variant_id, p_revision, r.selection_id, r.story_id, p_asset_id, p_spec_key);
end $$;
drop function if exists contentpilot_private.cp06_assert_image_rights(uuid, uuid, uuid, integer, text);
drop function if exists contentpilot_private.cp06_image_rights_reason(uuid, uuid, uuid, integer, text);
commit;
