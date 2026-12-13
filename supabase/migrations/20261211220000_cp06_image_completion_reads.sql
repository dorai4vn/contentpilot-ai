-- CP06 step 3H: engine-only scoped READS for the post-settlement image completion runner. Nothing is written; no lock taken.
--  get_image_completion_inputs : pinned story source (latest pinned revision), the story's existing original + derivatives, and per selection channel
--                                the LATEST outcome + whether that exact revision already has its image binding.
--  get_selection_profiles      : pinned CP05 snapshot layers for the differentiation set (the runner never trusts a caller profile).
--  get_story_original_blob     : durable original bytes (engine has no other byte read) so a missing derivative is built WITHOUT re-fetching the source.
-- Not gated on HUB Off (reads only); every write RPC still is. Rollback: supabase/rollback/20261211220000_cp06_image_completion_reads_down.sql
begin;

create function public.get_image_completion_inputs(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.cv_selections;
begin
  select * into s from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  return jsonb_build_object(
    'selection_id', s.id, 'story_id', s.story_id,
    'source', (select jsonb_build_object('revision', r.revision, 'source_url', r.source_url, 'title', r.title)
                 from public.cv_selection_sources ss join public.cv_source_revisions r on (r.story_id, r.revision) = (ss.story_id, ss.source_revision)
                where ss.selection_id = s.id order by ss.source_revision desc limit 1),
    'asset', (select jsonb_build_object('asset_id', a.id, 'sha256', a.sha256,
                'derivatives', coalesce((select jsonb_agg(jsonb_build_object('spec_key', d.spec_key, 'derivation_key', d.derivation_key, 'sha256', d.sha256) order by d.spec_key)
                                           from public.cv_image_derivatives d where d.asset_id = a.id), '[]'::jsonb))
                from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.story_id) = (s.workspace_id, s.hub_id, s.story_id)),
    'channels', coalesce((select jsonb_agg(jsonb_build_object('channel_id', sc.channel_id, 'platform', sc.platform, 'outcome', coalesce(o.outcome, 'candidate'), 'reason_code', o.reason_code,
                'variant_id', o.variant_id, 'revision', o.revision,
                'bound', o.variant_id is not null and exists (select 1 from public.cv_variant_asset_bindings b where (b.variant_id, b.revision) = (o.variant_id, o.revision))) order by sc.platform, sc.channel_id)
              from public.cv_selection_channels sc
              left join lateral (select x.* from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (sc.selection_id, sc.channel_id) order by x.seq desc limit 1) o on true -- planned channels with no outcome yet are 'candidate' (generation outstanding), never omitted
             where sc.selection_id = s.id), '[]'::jsonb));
end $$;

create function public.get_selection_profiles(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id)) then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('snapshot_id', ps.id, 'platform', ps.platform, 'layers', (
        select coalesce(jsonb_agg(jsonb_build_object('scope', l.scope, 'profile_id', l.pid, 'revision', l.rev, 'rules_hash', r.rules_hash, 'rules', r.rules) order by l.ord), '[]'::jsonb)
          from (values (1, 'hub', ps.hub_profile_id, ps.hub_revision), (2, 'platform', ps.platform_profile_id, ps.platform_revision),
                       (3, 'brand', ps.brand_profile_id, ps.brand_revision), (4, 'channel', ps.channel_profile_id, ps.channel_revision)) l(ord, scope, pid, rev)
          join public.content_profile_revisions r on (r.workspace_id, r.hub_id, r.profile_id, r.revision) = (ps.workspace_id, ps.hub_id, l.pid, l.rev)
         where l.pid is not null)) order by ps.id)
      from public.content_profile_snapshots ps
     where (ps.workspace_id, ps.hub_id) = (p_workspace_id, p_hub_id)
       and ps.id in (select sc.snapshot_id from public.cv_selection_channels sc where sc.selection_id = p_selection_id)), '[]'::jsonb);
end $$;

create function public.get_story_original_blob(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid) returns bytea
language plpgsql stable security definer set search_path = '' as $$
declare v bytea;
begin
  select b.data into v from public.cv_image_assets a
    join public.cv_image_blobs b on (b.workspace_id, b.hub_id, b.sha256, b.kind) = (a.workspace_id, a.hub_id, a.sha256, 'original')
   where (a.workspace_id, a.hub_id, a.story_id) = (p_workspace_id, p_hub_id, p_story_id);
  if v is null then raise exception 'Not found' using errcode = 'CP404'; end if;
  return v;
end $$;

revoke all on function public.get_image_completion_inputs(uuid, uuid, uuid), public.get_selection_profiles(uuid, uuid, uuid), public.get_story_original_blob(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.get_image_completion_inputs(uuid, uuid, uuid), public.get_selection_profiles(uuid, uuid, uuid), public.get_story_original_blob(uuid, uuid, uuid)
  to contentpilot_cp06_engine;
commit;
