-- MANUAL rollback of 20261211290000_cp06_retry_limits.sql (disposable DB / Owner-approved only). Rows with reason retry_exhausted|retry_abandoned (immutable) must not exist.
begin;
drop function if exists public.get_retry_plan(uuid, uuid, uuid);
create or replace function contentpilot_private.cv_retry_eligible(p_sel uuid, p_ch uuid, p_diff boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select o.outcome in ('qc_fail', 'incomplete', 'item_invalid')
       and coalesce(o.reason_code, '') <> 'call_ambiguous'
       and (p_diff or coalesce(o.reason_code, '') <> 'insufficient_differentiation')
       and (select coalesce(max(bc.attempt), 0) from public.cv_batch_channels bc where (bc.selection_id, bc.channel_id) = (p_sel, p_ch)) between 1 and 2
       and exists (select 1 from public.cv_batch_plans bp where bp.selection_id = p_sel
                    and (select count(*) from public.cv_generation_batches b where b.selection_id = p_sel) < 2 * bp.initial_batches + greatest(1, ceil(0.3 * bp.channels)))
      from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_sel, p_ch) order by o.seq desc limit 1), false) $$;
create or replace function public.finalize_exhausted_channels(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_abandon boolean default false) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_sel public.cv_selections; r record; n integer := 0;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into v_sel from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || v_sel.story_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || p_selection_id, 0));
  if exists (select 1 from public.cv_batch_channels bc join public.cv_batch_state st on st.batch_id = bc.batch_id
              where bc.selection_id = p_selection_id and st.status in ('planned', 'reserved', 'sent')) then
    raise exception 'selection_not_ready' using errcode = 'CP620';
  end if;
  for r in select sc.channel_id from public.cv_selection_channels sc where sc.selection_id = p_selection_id order by sc.channel_id loop
    if (select o.outcome in ('item_invalid', 'incomplete') and coalesce(o.reason_code, '') <> 'call_ambiguous'
          from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, r.channel_id) order by o.seq desc limit 1)
       and (p_abandon or not contentpilot_private.cv_retry_eligible(p_selection_id, r.channel_id, true)) then
      perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, p_selection_id, r.channel_id, v_sel.story_id, 'skipped', 'budget_exhausted', null, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
alter table public.cv_channel_outcomes drop constraint cv_channel_outcomes_reason_code_check;
alter table public.cv_channel_outcomes add constraint cv_channel_outcomes_reason_code_check check (reason_code in ('channel_ineligible', 'no_image', 'facts_unresolved', 'budget_exhausted',
  'profile_unresolvable', 'language_unsupported', 'story_unresolved', 'missing_output', 'batch_rejected', 'call_ambiguous', 'call_failed', 'discarded_hub_off', 'insufficient_differentiation'));
commit;
