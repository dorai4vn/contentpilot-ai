-- MANUAL rollback of 20261212120000_cp06_source_rights.sql (disposable DB / Owner-approved only). Run FIRST. Destroys rights policies and pins only.
begin;
drop function if exists public.get_source_rights(uuid, uuid, uuid);
drop function if exists public.ingest_story_source_rights(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb, uuid, uuid);
drop function if exists public.publish_source_rights_policy(uuid, uuid, text, text[], boolean);
drop table if exists public.cv_source_rights_pins;
drop table if exists public.cv_source_rights_policies;
create or replace function public.get_generation_inputs(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b public.cv_generation_batches; st public.cv_batch_state; v_revs integer[];
begin
  if p_claim_token is null then raise exception 'Invalid claim' using errcode = '22023'; end if;
  select * into b from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id);
  if not found then raise exception 'Batch not found' using errcode = 'CP404'; end if;
  select * into st from public.cv_batch_state s where s.batch_id = p_batch_id;
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  -- a settled batch stays readable under the SAME claim token so an exact retry reaches record_generation_result's idempotent replay (no new model call);
  -- any other state (planned/reserved/failed/ambiguous) is refused
  if st.status <> 'sent' and not (st.status = 'settled' and exists (select 1 from public.cv_batch_results r where r.batch_id = p_batch_id)) then raise exception 'Batch is not awaiting a result' using errcode = 'CP615'; end if;
  select array_agg(s.source_revision order by s.source_revision) into v_revs from public.cv_selection_sources s where s.selection_id = b.selection_id;
  return jsonb_build_object(
    'batch_id', b.id, 'selection_id', b.selection_id, 'story_id', b.story_id, 'platform', b.platform,
    'qc_code_version', (select x.qc_code_version from public.cv_selections x where x.id = b.selection_id),
    'outputs', coalesce((select jsonb_agg(jsonb_build_object('output_id', c.output_id, 'channel_id', c.channel_id, 'snapshot_id', sc.snapshot_id) order by c.output_id)
        from public.cv_batch_channels c join public.cv_selection_channels sc on (sc.selection_id, sc.channel_id) = (c.selection_id, c.channel_id) where c.batch_id = b.id), '[]'::jsonb),
    'facts', coalesce((select jsonb_agg(jsonb_build_object('fact_id', f.fact_id, 'claim_sha256', f.claim_sha256, 'conflict', pf.conflict,
        'claim', f.claim || case when f.attributed_to is not null then jsonb_build_object('attributedTo', f.attributed_to) else '{}'::jsonb end) order by f.fact_id)
        from contentpilot_private.cv_pinned_facts(b.story_id, v_revs) pf join public.cv_selection_facts sf on (sf.selection_id, sf.fact_id) = (b.selection_id, pf.fact_id)
        join public.cv_facts f on (f.story_id, f.fact_id) = (b.story_id, pf.fact_id)), '[]'::jsonb),
    'registries', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'version', g.version, 'registry_sha256', g.registry_sha256, 'entities', g.entities, 'outlets', g.outlets) order by g.id)
        from public.cv_entity_registries g where g.id in (select sr.registry_id from public.cv_source_registries sr join public.cv_selection_sources ss on (ss.story_id, ss.source_revision) = (sr.story_id, sr.revision) where ss.selection_id = b.selection_id)), '[]'::jsonb),
    'profiles', coalesce((select jsonb_agg(jsonb_build_object('snapshot_id', ps.id, 'platform', ps.platform, 'layers', (
          select coalesce(jsonb_agg(jsonb_build_object('scope', l.scope, 'profile_id', l.pid, 'revision', l.rev, 'rules_hash', r.rules_hash, 'rules', r.rules) order by l.ord), '[]'::jsonb)
            from (values (1, 'hub', ps.hub_profile_id, ps.hub_revision), (2, 'platform', ps.platform_profile_id, ps.platform_revision),
                         (3, 'brand', ps.brand_profile_id, ps.brand_revision), (4, 'channel', ps.channel_profile_id, ps.channel_revision)) l(ord, scope, pid, rev)
            join public.content_profile_revisions r on (r.workspace_id, r.hub_id, r.profile_id, r.revision) = (ps.workspace_id, ps.hub_id, l.pid, l.rev)
           where l.pid is not null)) order by ps.id)
        from public.content_profile_snapshots ps
        where ps.id in (select sc.snapshot_id from public.cv_batch_channels c join public.cv_selection_channels sc on (sc.selection_id, sc.channel_id) = (c.selection_id, c.channel_id) where c.batch_id = b.id)), '[]'::jsonb));
end $$;

revoke all on function public.get_generation_inputs(uuid, uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_generation_inputs(uuid, uuid, uuid, uuid) to contentpilot_cp06_engine;
commit;
