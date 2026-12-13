-- CP06 step 2G: get_generation_inputs (engine read, scoped). Everything the TS result runner may use to parse + run unified QC for ONE claimed batch:
-- the opaque output map (output_id -> channel_id, snapshot_id), the selection-pinned facts (+ conflict flag) and the pinned CP05 profile layers per channel.
-- The caller never supplies profile or facts. Requires the batch's own claim token and status 'sent' (no read of unclaimed / foreign / settled work).
-- Not gated on HUB Off: a late settlement must still be computable; record_generation_result itself discards under Off. Read-only; no locks taken.
-- Rollback: supabase/rollback/20261211210000_cp06_generation_inputs_down.sql
begin;

create function public.get_generation_inputs(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b public.cv_generation_batches; st public.cv_batch_state; v_revs integer[];
begin
  if p_claim_token is null then raise exception 'Invalid claim' using errcode = '22023'; end if;
  select * into b from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id);
  if not found then raise exception 'Batch not found' using errcode = 'CP404'; end if;
  select * into st from public.cv_batch_state s where s.batch_id = p_batch_id;
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  if st.status <> 'sent' then raise exception 'Batch is not awaiting a result' using errcode = 'CP615'; end if;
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
