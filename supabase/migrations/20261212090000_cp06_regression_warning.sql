-- CP06 §4.4 active differentiation regression warning (additive). A later round can fail a revision that is currently ACTIVE (an earlier sibling regenerated and
-- changed the set). record_differentiation_round now records an immutable, manager-readable warning tied to the exact active revision + round + input set hash.
-- It never changes the active pointer and never publishes: the manager decides (deactivate_variant_revision stays the only way back). Exact round replay returns
-- before any insert, and the PK (selection_id, round, channel_id) makes a duplicate impossible. No new grants on the function (create or replace keeps them).
create table public.cv_regression_warnings (
  workspace_id   uuid not null,
  hub_id         uuid not null,
  selection_id   uuid not null,
  round          integer not null,
  channel_id     uuid not null,
  story_id       uuid not null,
  variant_id     uuid not null,
  revision       integer not null,
  input_set_hash text not null check (input_set_hash ~ '^[0-9a-f]{64}$'),
  warning        text not null check (warning = 'differentiation_regression'),
  created_at     timestamptz not null default now(),
  primary key (selection_id, round, channel_id),
  constraint cv_regression_verdict_fkey foreign key (selection_id, round, channel_id) references public.cv_differentiation_verdicts (selection_id, round, channel_id) on delete restrict,
  constraint cv_regression_revision_fkey foreign key (variant_id, revision, selection_id, channel_id, story_id)
    references public.cv_variant_revisions (variant_id, revision, selection_id, channel_id, story_id) on delete restrict,
  constraint cv_regression_scope_fkey foreign key (workspace_id, hub_id, selection_id) references public.cv_selections (workspace_id, hub_id, id) on delete restrict
);
create trigger cv_regression_warnings_immutable before update or delete on public.cv_regression_warnings for each row execute function contentpilot_private.refuse_change();
create trigger cv_regression_warnings_no_truncate before truncate on public.cv_regression_warnings for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_regression_warnings enable row level security;
revoke all on table public.cv_regression_warnings from public, anon, authenticated, service_role;
grant select on table public.cv_regression_warnings to authenticated;
create policy "HUB managers read cv_regression_warnings" on public.cv_regression_warnings for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'manager'));

create or replace function public.record_differentiation_round(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_round integer, p_input_set_hash text, p_verdicts jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_sel public.cv_selections; v_vsha text; prior public.cv_differentiation_rounds; s record; v_res text; n_pass integer := 0; n_fail integer := 0; v_cur text;
begin
  if p_round is null or p_round < 1 or coalesce(p_input_set_hash, '') !~ '^[0-9a-f]{64}$' or jsonb_typeof(p_verdicts) is distinct from 'array' or jsonb_array_length(p_verdicts) > 500 then
    raise exception 'Invalid round' using errcode = '22023';
  end if;
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into v_sel from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || p_selection_id, 0));
  -- canonical verdict identity: sorted by channel, only the two meaningful keys
  if exists (select 1 from jsonb_array_elements(p_verdicts) e where jsonb_typeof(e) is distinct from 'object' or coalesce(e ->> 'result', '') not in ('pass', 'fail')
             or coalesce(e ->> 'channel_id', '') !~ '^[0-9a-f-]{36}$') then raise exception 'Invalid verdict' using errcode = '22023'; end if;
  select encode(sha256(convert_to(coalesce(string_agg((e ->> 'channel_id') || ':' || (e ->> 'result'), '|' order by (e ->> 'channel_id')), ''), 'UTF8')), 'hex') into v_vsha
    from jsonb_array_elements(p_verdicts) e;
  select * into prior from public.cv_differentiation_rounds x where (x.selection_id, x.round) = (p_selection_id, p_round);
  if found then
    if (prior.input_set_hash, prior.verdicts_sha256) = (p_input_set_hash, v_vsha) then return jsonb_build_object('result', 'recorded', 'round', p_round, 'replayed', true); end if;
    raise exception 'round_conflict' using errcode = 'CP614';
  end if;
  if p_round <> coalesce((select max(x.round) from public.cv_differentiation_rounds x where x.selection_id = p_selection_id), 0) + 1 then
    raise exception 'Round out of order' using errcode = 'CP617';
  end if;
  v_cur := contentpilot_private.cv_diff_set_hash(p_selection_id);
  if v_cur is distinct from p_input_set_hash then raise exception 'stale_round' using errcode = 'CP617'; end if;
  -- not ready while a batch of this selection is outstanding or a channel is still non-terminal (ambiguous batches are excluded, not waited for)
  if exists (select 1 from public.cv_batch_channels bc join public.cv_batch_state st on st.batch_id = bc.batch_id
              where bc.selection_id = p_selection_id and st.status in ('planned', 'reserved', 'sent'))
     or exists (select 1 from public.cv_selection_channels sc
                 left join lateral (select x.* from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (sc.selection_id, sc.channel_id) order by x.seq desc limit 1) o on true
                where sc.selection_id = p_selection_id
                  and (o.outcome is null or o.outcome = 'candidate'   -- no outcome yet = not terminal (was a NULL-logic accident)
                       or contentpilot_private.cv_retry_eligible(p_selection_id, sc.channel_id, false))) then  -- retry/regenerate still possible: no premature round
    raise exception 'selection_not_ready' using errcode = 'CP620';
  end if;
  -- verdicts cover exactly the set: no missing, no extra, no duplicate channel
  if (select count(*) from contentpilot_private.cv_diff_set(p_selection_id)) <> jsonb_array_length(p_verdicts)
     or (select count(distinct e ->> 'channel_id') from jsonb_array_elements(p_verdicts) e) <> jsonb_array_length(p_verdicts)
     or exists (select 1 from jsonb_array_elements(p_verdicts) e where not exists (select 1 from contentpilot_private.cv_diff_set(p_selection_id) d where d.channel_id::text = e ->> 'channel_id')) then
    raise exception 'Verdicts do not match the set' using errcode = '22023';
  end if;
  -- a pass needs the exact-revision image binding and no failing QC row; otherwise the WHOLE round is refused (nothing written; bind, then retry)
  for s in select d.*, e ->> 'result' as result from contentpilot_private.cv_diff_set(p_selection_id) d join jsonb_array_elements(p_verdicts) e on e ->> 'channel_id' = d.channel_id::text loop
    if s.result = 'pass' and (not exists (select 1 from public.cv_variant_asset_bindings b where (b.variant_id, b.revision) = (s.variant_id, s.revision))
        or exists (select 1 from public.cv_variant_qc_results q where (q.variant_id, q.revision) = (s.variant_id, s.revision) and q.result = 'fail')) then
      raise exception 'qc_pass requires image binding and all QC rules passing' using errcode = 'CP618';
    end if;
  end loop;
  insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (p_workspace_id, p_hub_id, p_selection_id, p_round, p_input_set_hash, v_vsha);
  for s in select d.*, e ->> 'result' as result from contentpilot_private.cv_diff_set(p_selection_id) d join jsonb_array_elements(p_verdicts) e on e ->> 'channel_id' = d.channel_id::text order by d.channel_id loop
    insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
    values (p_workspace_id, p_hub_id, p_selection_id, p_round, s.channel_id, s.story_id, s.variant_id, s.revision, s.result);
    perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, p_selection_id, s.channel_id, s.story_id, case s.result when 'pass' then 'qc_pass' else 'qc_fail' end,
      case s.result when 'pass' then null else 'insufficient_differentiation' end, s.variant_id, s.revision);
    -- §4.4 active regression: a revision that is the ACTIVE pointer now fails this round. Warn the manager (durable, immutable); never touch the pointer or publish.
    if s.result = 'fail' and exists (select 1 from public.cv_variants av where av.id = s.variant_id and av.active_revision = s.revision) then
      insert into public.cv_regression_warnings (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, input_set_hash, warning)
      values (p_workspace_id, p_hub_id, p_selection_id, p_round, s.channel_id, s.story_id, s.variant_id, s.revision, p_input_set_hash, 'differentiation_regression');
      insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (p_workspace_id, p_hub_id, null, 'differentiation_regression', jsonb_build_object('selection_id', p_selection_id, 'round', p_round, 'channel_id', s.channel_id, 'variant_id', s.variant_id, 'revision', s.revision, 'input_set_hash', p_input_set_hash));
    end if;
    if s.result = 'pass' then n_pass := n_pass + 1; else n_fail := n_fail + 1; end if;
  end loop;
  return jsonb_build_object('result', 'recorded', 'round', p_round, 'replayed', false, 'passed', n_pass, 'failed', n_fail);
end $$;
