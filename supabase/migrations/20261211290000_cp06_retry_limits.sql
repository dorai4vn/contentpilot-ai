-- CP06 retry limits (design §4.3), additive; applied migrations untouched.
--  1. TWO separate limits: per BATCH max 2 attempts after a WHOLE-BATCH reject / definitive failure (reason batch_rejected|call_failed: two such outcomes for a channel stop it);
--     per VARIANT max 3 attempts (2 regenerations: qc_fail / item_invalid / missing_output). The selection call cap 2*B+max(1,ceil(0.3*C)) is unchanged. A channel with a
--     batch_rejected first attempt and a qc_fail second attempt can still reach attempt 3; two whole-batch rejects stop at 2.
--  2. Exhaustion reasons are honest: budget_exhausted ONLY when the selection call cap has no headroom; retry_exhausted when the attempt limits are spent;
--     retry_abandoned when the engine stops retrying on purpose (p_abandon). No automatic deactivation anywhere.
--  3. get_retry_plan: engine-only scoped read of the channels that may be retried NOW (DB-derived: compat key frozen at attempt 1, next attempt, reason, latest QC
--     reason codes + segment indices; never rejected text or source text).
-- Rollback: supabase/rollback/20261211290000_cp06_retry_limits_down.sql
begin;
alter table public.cv_channel_outcomes drop constraint cv_channel_outcomes_reason_code_check;
alter table public.cv_channel_outcomes add constraint cv_channel_outcomes_reason_code_check check (reason_code in ('channel_ineligible', 'no_image', 'facts_unresolved', 'budget_exhausted',
  'profile_unresolvable', 'language_unsupported', 'story_unresolved', 'missing_output', 'batch_rejected', 'call_ambiguous', 'call_failed', 'discarded_hub_off', 'insufficient_differentiation',
  'retry_exhausted', 'retry_abandoned'));

create or replace function contentpilot_private.cv_retry_eligible(p_sel uuid, p_ch uuid, p_diff boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select o.outcome in ('qc_fail', 'incomplete', 'item_invalid')
       and coalesce(o.reason_code, '') <> 'call_ambiguous'
       and (p_diff or coalesce(o.reason_code, '') <> 'insufficient_differentiation')
       and (select coalesce(max(bc.attempt), 0) from public.cv_batch_channels bc where (bc.selection_id, bc.channel_id) = (p_sel, p_ch)) between 1 and 2     -- variant: <= 3 attempts
       and (select count(*) from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (p_sel, p_ch) and x.reason_code in ('batch_rejected', 'call_failed')) < 2  -- batch: 2 whole-batch failures stop
       and exists (select 1 from public.cv_batch_plans bp where bp.selection_id = p_sel
                    and (select count(*) from public.cv_generation_batches b where b.selection_id = p_sel) < 2 * bp.initial_batches + greatest(1, ceil(0.3 * bp.channels)))
      from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_sel, p_ch) order by o.seq desc limit 1), false) $$;

create or replace function public.finalize_exhausted_channels(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_abandon boolean default false) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_sel public.cv_selections; r record; n integer := 0; v_headroom boolean;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into v_sel from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || v_sel.story_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || p_selection_id, 0));
  if exists (select 1 from public.cv_batch_channels bc join public.cv_batch_state st on st.batch_id = bc.batch_id
              where bc.selection_id = p_selection_id and st.status in ('planned', 'reserved', 'sent')) then
    raise exception 'selection_not_ready' using errcode = 'CP620';  -- never terminalise while a call is outstanding
  end if;
  select exists (select 1 from public.cv_batch_plans bp where bp.selection_id = p_selection_id
                  and (select count(*) from public.cv_generation_batches b where b.selection_id = p_selection_id) < 2 * bp.initial_batches + greatest(1, ceil(0.3 * bp.channels))) into v_headroom;
  for r in select sc.channel_id from public.cv_selection_channels sc where sc.selection_id = p_selection_id order by sc.channel_id loop
    if (select o.outcome in ('item_invalid', 'incomplete') and coalesce(o.reason_code, '') <> 'call_ambiguous'
          from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, r.channel_id) order by o.seq desc limit 1)
       and (p_abandon or not contentpilot_private.cv_retry_eligible(p_selection_id, r.channel_id, true)) then
      perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, p_selection_id, r.channel_id, v_sel.story_id, 'skipped',
        case when not v_headroom then 'budget_exhausted' when contentpilot_private.cv_retry_eligible(p_selection_id, r.channel_id, true) then 'retry_abandoned' else 'retry_exhausted' end, null, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- Channels that may be planned for attempt 2/3 right now. Read-only; Off is not checked here (create_generation_batches refuses under Off).
create function public.get_retry_plan(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_selection_id)) then
    raise exception 'Selection not found' using errcode = 'CP404';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'channel_id', sc.channel_id, 'snapshot_id', sc.snapshot_id, 'platform', sc.platform,
      -- pinned CP05 layers of the frozen snapshot: the planner derives language from these, never from the caller
      'layers', (select coalesce(jsonb_agg(jsonb_build_object('scope', l.scope, 'profile_id', l.pid, 'revision', l.rev, 'rules_hash', r.rules_hash, 'rules', r.rules) order by l.ord), '[]'::jsonb)
                   from public.content_profile_snapshots ps
                   cross join lateral (values (1, 'hub', ps.hub_profile_id, ps.hub_revision), (2, 'platform', ps.platform_profile_id, ps.platform_revision),
                                              (3, 'brand', ps.brand_profile_id, ps.brand_revision), (4, 'channel', ps.channel_profile_id, ps.channel_revision)) l(ord, scope, pid, rev)
                   join public.content_profile_revisions r on (r.workspace_id, r.hub_id, r.profile_id, r.revision) = (ps.workspace_id, ps.hub_id, l.pid, l.rev)
                  where ps.id = sc.snapshot_id and l.pid is not null),
      'compat_key', (select b.compat_key from public.cv_batch_channels bc join public.cv_generation_batches b on b.id = bc.batch_id where (bc.selection_id, bc.channel_id, bc.attempt) = (sc.selection_id, sc.channel_id, 1)),
      'attempt', (select max(bc.attempt) from public.cv_batch_channels bc where (bc.selection_id, bc.channel_id) = (sc.selection_id, sc.channel_id)) + 1,
      'reason', case o.outcome when 'qc_fail' then 'regenerate' else 'retry' end,
      'outcome', o.outcome, 'reason_code', o.reason_code,
      'failures', coalesce((select jsonb_agg(jsonb_build_object('rule_id', q.rule_id, 'reason_code', q.reason_code, 'segment_seq', q.segment_seq) order by q.rule_id, q.segment_seq nulls first, q.reason_code)
                              from public.cv_variant_qc_results q where (q.variant_id, q.revision) = (o.variant_id, o.revision) and q.result = 'fail'), '[]'::jsonb)) order by sc.channel_id)
      from public.cv_selection_channels sc
      join lateral (select x.* from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (sc.selection_id, sc.channel_id) order by x.seq desc limit 1) o on true
     where sc.selection_id = p_selection_id and sc.snapshot_id is not null
       and not exists (select 1 from public.cv_batch_channels bc join public.cv_batch_state st on st.batch_id = bc.batch_id
                        where (bc.selection_id, bc.channel_id) = (sc.selection_id, sc.channel_id) and st.status in ('planned', 'reserved', 'sent'))
       and contentpilot_private.cv_retry_eligible(sc.selection_id, sc.channel_id, true)), '[]'::jsonb);
end $$;
revoke all on function public.get_retry_plan(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_retry_plan(uuid, uuid, uuid) to contentpilot_cp06_engine;
commit;
