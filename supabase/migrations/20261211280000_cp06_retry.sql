-- CP06: bounded retry/regeneration wired into planner + round readiness (design §4.3), and a fail-closed cv_claim_valid. Additive; applied migrations untouched.
--  1. Attempts: a CHANNEL has at most 3 attempts (= variant generation_attempt <= 3 = 2 regenerations); every attempt is one batch row with its own reservation. The
--     per-selection call cap 2*B + max(1, ceil(0.3*C)) (B frozen at the initial plan) is what really bounds spend (C=1 => 3 calls). cv_generation_batches.attempt 1..3.
--  2. create_generation_batches attempt 2/3: needs a batch for attempt n-1, NO outstanding (planned/reserved/sent) batch for the channel, a retryable latest outcome
--     (regenerate <- qc_fail, retry <- incomplete|item_invalid), never call_ambiguous, never qc_text_pass/qc_pass, cap headroom. It now also takes the selection lock
--     (story -> selection), the same lock record_generation_result / record_differentiation_round take.
--  3. cv_retry_eligible is the single rule shared by planner and round readiness: record_differentiation_round is NOT ready while any channel can still be retried
--     (item_invalid/incomplete/qc_fail with attempts and cap left) and no longer treats item_invalid/incomplete as terminal; a channel with no outcome is not terminal either.
--  4. finalize_exhausted_channels (engine): channels whose item_invalid/incomplete can no longer be retried get skipped:budget_exhausted (exhausted qc_fail stays qc_fail).
--  5. cv_claim_valid: every claim value must be a JSON string (directed = boolean) and the function never returns NULL (NULL previously slipped past `not valid`).
-- Rollback: supabase/rollback/20261211280000_cp06_retry_down.sql
begin;
alter table public.cv_generation_batches drop constraint cv_generation_batches_attempt_check;
alter table public.cv_generation_batches add constraint cv_generation_batches_attempt_check check (attempt between 1 and 3);

create function contentpilot_private.cv_retry_eligible(p_sel uuid, p_ch uuid, p_diff boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select o.outcome in ('qc_fail', 'incomplete', 'item_invalid')
       and coalesce(o.reason_code, '') <> 'call_ambiguous'
       and (p_diff or coalesce(o.reason_code, '') <> 'insufficient_differentiation')
       and (select coalesce(max(bc.attempt), 0) from public.cv_batch_channels bc where (bc.selection_id, bc.channel_id) = (p_sel, p_ch)) between 1 and 2
       and exists (select 1 from public.cv_batch_plans bp where bp.selection_id = p_sel
                    and (select count(*) from public.cv_generation_batches b where b.selection_id = p_sel) < 2 * bp.initial_batches + greatest(1, ceil(0.3 * bp.channels)))
      from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_sel, p_ch) order by o.seq desc limit 1), false) $$;
revoke all on function contentpilot_private.cv_retry_eligible(uuid, uuid, boolean) from public, anon, authenticated, service_role;

create or replace function public.create_generation_batches(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_channels jsonb, p_reason text, p_attempt integer)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_sel public.cv_selections; v_cap integer; v_total integer; v_b integer; v_have integer; v_new integer; v_assertable boolean; v_plan_row public.cv_batch_plans;
  e jsonb; v_cid uuid; v_latest public.cv_channel_outcomes; v_sc public.cv_selection_channels; v_seen uuid[] := array[]::uuid[]; v_n integer; v_plan jsonb := '[]'::jsonb;
  v_plannable uuid[]; v_hash text; v_prev_key text;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_reason not in ('initial', 'regenerate', 'retry') or p_attempt is null or p_attempt not between 1 and 3 or (p_reason = 'initial') <> (p_attempt = 1)
     or p_channels is null or jsonb_typeof(p_channels) <> 'array' or jsonb_array_length(p_channels) not between 1 and 500 then
    raise exception 'Invalid batch request' using errcode = '22023';
  end if;
  select * into v_sel from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || v_sel.story_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || p_selection_id, 0));  -- same lock record_generation_result / rounds take (story -> selection)
  -- D-8: no configured selection_cap => generation refused; a selection larger than the cap is refused (never truncated).
  select c.selection_cap into v_cap from contentpilot_private.cp06_generation_config c where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id);
  if v_cap is null then raise exception 'generation_config_missing' using errcode = 'CP608'; end if;
  select count(*) into v_total from public.cv_selection_channels sc where sc.selection_id = p_selection_id;
  if v_total > v_cap then raise exception 'selection_cap_exceeded' using errcode = 'CP609'; end if;
  -- every pinned conflict-free fact is the only assertable material; none => nothing may be generated.
  v_assertable := exists (select 1 from public.cv_selection_facts f where f.selection_id = p_selection_id and not f.conflict);

  -- pass 1: structure, duplicates, scope (no writes)
  for e in select x from jsonb_array_elements(p_channels) x loop
    if jsonb_typeof(e) <> 'object' or e ->> 'channel_id' is null or e ->> 'channel_id' !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or coalesce(e ->> 'compat_key', '') !~ '^[0-9a-f]{64}$' or coalesce(e ->> 'language', '') !~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$' then
      raise exception 'Invalid batch request' using errcode = '22023';
    end if;
    v_cid := (e ->> 'channel_id')::uuid;
    if v_cid = any (v_seen) then raise exception 'Invalid batch request' using errcode = '22023'; end if;  -- duplicates rejected, as in selection
    v_seen := v_seen || v_cid;
    if not exists (select 1 from public.cv_selection_channels sc where (sc.selection_id, sc.channel_id) = (p_selection_id, v_cid)) then
      raise exception 'Channel not in selection' using errcode = 'CP404';
    end if;
  end loop;

  select * into v_plan_row from public.cv_batch_plans bp where bp.selection_id = p_selection_id;
  if p_attempt = 1 then
    -- plannable = resolved snapshot and not already durably skipped. The payload must cover all of them (a partial initial plan would grow the call cap).
    select coalesce(array_agg(sc.channel_id order by sc.channel_id), array[]::uuid[]) into v_plannable from public.cv_selection_channels sc
     where sc.selection_id = p_selection_id and sc.snapshot_id is not null
       and (select o.outcome from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (sc.selection_id, sc.channel_id) order by o.seq desc limit 1) is distinct from 'skipped';
    if exists (select 1 from unnest(v_plannable) u where u <> all (v_seen)) then raise exception 'Incomplete initial plan' using errcode = '22023'; end if;
    select encode(sha256(convert_to(coalesce(string_agg((x ->> 'channel_id') || '|' || (x ->> 'compat_key') || '|' || (x ->> 'language'), E'\n' order by x ->> 'channel_id'), ''), 'UTF8')), 'hex')
      into v_hash from jsonb_array_elements(p_channels) x where (x ->> 'channel_id')::uuid = any (v_plannable);
    if v_plan_row.selection_id is not null then
      if v_plan_row.plan_hash <> v_hash then raise exception 'plan_conflict' using errcode = 'CP612'; end if;
      return 0;  -- exact replay
    end if;
  elsif v_plan_row.selection_id is null then
    raise exception 'Channel not eligible for attempt 2' using errcode = 'CP610';  -- no frozen initial plan => nothing to retry
  end if;

  -- pass 2: per channel (ascending id => stable lock/insert order)
  for e in select x from jsonb_array_elements(p_channels) x order by x ->> 'channel_id' loop
    v_cid := (e ->> 'channel_id')::uuid;
    select * into v_sc from public.cv_selection_channels sc where (sc.selection_id, sc.channel_id) = (p_selection_id, v_cid);
    select * into v_latest from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, v_cid) order by o.seq desc limit 1;
    if p_attempt = 1 then
      -- unresolved snapshot / ineligible channels already carry their durable skipped outcome from the selection: never generated.
      continue when v_sc.snapshot_id is null or v_latest.outcome = 'skipped';
    else
      select b.compat_key into v_prev_key from public.cv_batch_channels bc join public.cv_generation_batches b on b.id = bc.batch_id
       where (bc.selection_id, bc.channel_id, bc.attempt) = (p_selection_id, v_cid, 1);  -- compat key is frozen at attempt 1 for every later attempt
      if v_prev_key is null then raise exception 'Channel not eligible for attempt %', p_attempt using errcode = 'CP610'; end if;
      if v_prev_key <> e ->> 'compat_key' then raise exception 'plan_conflict' using errcode = 'CP612'; end if;
      continue when exists (select 1 from public.cv_batch_channels b where (b.selection_id, b.channel_id, b.attempt) = (p_selection_id, v_cid, p_attempt));  -- idempotent membership FIRST
      continue when v_latest.outcome = 'skipped';
      -- attempt n needs a settled attempt n-1 (no outstanding batch for the channel), a retryable latest outcome and call-cap headroom; never call_ambiguous, never qc_text_pass/qc_pass
      if not exists (select 1 from public.cv_batch_channels b where (b.selection_id, b.channel_id, b.attempt) = (p_selection_id, v_cid, p_attempt - 1))
         or exists (select 1 from public.cv_batch_channels b join public.cv_batch_state st on st.batch_id = b.batch_id
                     where b.selection_id = p_selection_id and b.channel_id = v_cid and st.status in ('planned', 'reserved', 'sent'))
         or v_latest.outcome is null
         or not ((p_reason = 'regenerate' and v_latest.outcome = 'qc_fail') or (p_reason = 'retry' and v_latest.outcome in ('incomplete', 'item_invalid')))
         or not contentpilot_private.cv_retry_eligible(p_selection_id, v_cid, true) then
        raise exception 'Channel not eligible for attempt %', p_attempt using errcode = 'CP610';
      end if;
    end if;
    select coalesce(max(o.seq), 0) + 1 into v_n from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, v_cid);
    if e ->> 'language' <> 'vi' then
      insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
      values (p_workspace_id, p_hub_id, p_selection_id, v_cid, v_sel.story_id, v_n, 'skipped', 'language_unsupported');
    elsif not v_assertable then
      insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
      values (p_workspace_id, p_hub_id, p_selection_id, v_cid, v_sel.story_id, v_n, 'skipped', 'facts_unresolved');
    else
      v_plan := v_plan || jsonb_build_object('channel_id', v_cid, 'platform', v_sc.platform, 'compat_key', e ->> 'compat_key');
    end if;
  end loop;

  -- K = 10 per call (D-9); opaque ids o1..oK over SORTED channel ids, never model order. Chunk numbers continue after any existing chunk of the group.
  with g as (select count(*) n from jsonb_to_recordset(v_plan) as pl(channel_id uuid, platform text, compat_key text) group by platform, compat_key)
  select coalesce(sum(ceil(n / 10.0)), 0) into v_new from g;
  -- Call cap §4.3: 2·B + max(1, ceil(0.3·C)) with B FROZEN at the initial plan; counted over all authorised batch rows of the selection.
  select count(*) into v_have from public.cv_generation_batches b where b.selection_id = p_selection_id;
  v_b := case when p_attempt = 1 then v_new else v_plan_row.initial_batches end;
  if v_have + v_new > 2 * v_b + greatest(1, ceil(0.3 * v_total)) then raise exception 'call_cap_exceeded' using errcode = 'CP611'; end if;

  insert into public.cv_generation_batches (workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, chunk, reason, output_map)
  select p_workspace_id, p_hub_id, p_selection_id, v_sel.story_id, x.platform, x.compat_key, p_attempt,
         x.chunk + coalesce((select max(b.chunk) + 1 from public.cv_generation_batches b
                              where (b.selection_id, b.platform, b.compat_key, b.attempt) = (p_selection_id, x.platform, x.compat_key, p_attempt)), 0),
         p_reason, jsonb_object_agg('o' || x.pos, x.channel_id::text)
    from (select pl.*, (row_number() over w - 1) / 10 as chunk, (row_number() over w - 1) % 10 + 1 as pos
            from jsonb_to_recordset(v_plan) as pl(channel_id uuid, platform text, compat_key text) window w as (partition by pl.platform, pl.compat_key order by pl.channel_id)) x
   group by x.platform, x.compat_key, x.chunk;
  insert into public.cv_batch_channels (workspace_id, hub_id, batch_id, selection_id, story_id, channel_id, attempt, output_id)
  select p_workspace_id, p_hub_id, b.id, p_selection_id, v_sel.story_id, m.value::uuid, p_attempt, m.key
    from public.cv_generation_batches b cross join lateral jsonb_each_text(b.output_map) m
   where b.selection_id = p_selection_id and b.attempt = p_attempt
     and not exists (select 1 from public.cv_batch_channels c where c.batch_id = b.id);
  insert into public.cv_batch_state (batch_id, workspace_id, hub_id)
  select b.id, b.workspace_id, b.hub_id from public.cv_generation_batches b
   where b.selection_id = p_selection_id and not exists (select 1 from public.cv_batch_state s where s.batch_id = b.id);
  if p_attempt = 1 then
    insert into public.cv_batch_plans (selection_id, workspace_id, hub_id, story_id, plan_hash, initial_batches, channels)
    values (p_selection_id, p_workspace_id, p_hub_id, v_sel.story_id, v_hash, v_new, v_total);
  end if;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, null, 'create_generation_batches', jsonb_build_object('selection_id', p_selection_id, 'attempt', p_attempt, 'batches', v_new));
  return v_new;
end $$;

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
    if s.result = 'pass' then n_pass := n_pass + 1; else n_fail := n_fail + 1; end if;
  end loop;
  return jsonb_build_object('result', 'recorded', 'round', p_round, 'replayed', false, 'passed', n_pass, 'failed', n_fail);
end $$;

-- p_abandon = the engine stops retrying NOW (no more spend): remaining retryable item_invalid/incomplete channels are terminalised too. Without it only truly exhausted ones.
create function public.finalize_exhausted_channels(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_abandon boolean default false) returns integer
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
    raise exception 'selection_not_ready' using errcode = 'CP620';  -- never terminalise while a call is outstanding
  end if;
  for r in select sc.channel_id from public.cv_selection_channels sc
            where sc.selection_id = p_selection_id order by sc.channel_id loop
    if (select o.outcome in ('item_invalid', 'incomplete') and coalesce(o.reason_code, '') <> 'call_ambiguous'
          from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, r.channel_id) order by o.seq desc limit 1)
       and (p_abandon or not contentpilot_private.cv_retry_eligible(p_selection_id, r.channel_id, true)) then
      perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, p_selection_id, r.channel_id, v_sel.story_id, 'skipped', 'budget_exhausted', null, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke all on function public.finalize_exhausted_channels(uuid, uuid, uuid, boolean) from public, anon, authenticated, service_role;
grant execute on function public.finalize_exhausted_channels(uuid, uuid, uuid, boolean) to contentpilot_cp06_engine;

create or replace function contentpilot_private.cv_claim_valid(c jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare p text; v text; u text;
begin
  if jsonb_typeof(c) is distinct from 'object' then return false; end if;
  if exists (select 1 from jsonb_each(c) kv where jsonb_typeof(kv.value) <> case when kv.key = 'directed' then 'boolean' else 'string' end) then return false; end if;
  p := c ->> 'predicate'; v := c ->> 'value'; u := c ->> 'unit';
  if coalesce(p is null or p <> all (array['match_result','transfer_fee','transfer_status','contract_length','injury_duration','availability','appointment','quote'])
     or coalesce(c ->> 'polarity', '') <> all (array['affirmed','negated']) or coalesce(c ->> 'modality', '') <> all (array['stated','reported','rumour','hedged'])
     or char_length(coalesce(c ->> 'subject', '')) not between 1 and 200
     or (c ? 'unit' and u <> all (array['goals','eur','usd','gbp','vnd','days','weeks','months','years','minutes']))
     or (c ? 'stage' and (c ->> 'stage') <> all (array['interest','talks','agreed','medical','completed','denied']))
     or (c ? 'directed' and (p <> 'match_result' or jsonb_typeof(c -> 'directed') <> 'boolean'))
     or exists (select 1 from unnest(array['object','attributedTo','speaker','time','value','unit','stage']) k where c ? k and char_length(c ->> k) not between 1 and 200)
     or (c ? 'text' and char_length(c ->> 'text') not between 1 and 1000)
     or (p <> 'quote' and (c ? 'speaker' or c ? 'text')), true) then  -- NULL (unusable value) fails closed
    return false;
  end if;
  return coalesce(case p
    when 'match_result' then coalesce(v ~ '^[0-9]{1,2}-[0-9]{1,2}$', false) and u = 'goals' and (c ->> 'object') is not null
    when 'transfer_fee' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('eur','usd','gbp','vnd')
    when 'transfer_status' then (c ->> 'stage') is not null
    when 'contract_length' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('days','weeks','months','years')
    when 'injury_duration' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('days','weeks','months','years')
    when 'appointment' then (c ->> 'object') is not null
    when 'quote' then (c ->> 'speaker') is not null and (c ->> 'text') is not null
    else true -- availability
  end, false);
end $$;
commit;
