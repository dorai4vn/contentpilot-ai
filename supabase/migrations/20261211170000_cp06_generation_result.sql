-- CP06 step 2D: generation result settlement (design §3.4 settle-only, §4.2, §4.3, §7). Additive: one status value, one append-only table, 3 helpers, 2 engine RPCs.
-- record_generation_result: ONE transaction. Fenced by claim_token; settles the reservation via cv_settle at ACTUAL usage (unknown usage settles at the reserved
-- amount, source estimated_unknown, never zero); exact retry (same response_hash) replays, another hash CONFLICTS (CP614). Channel mapping comes ONLY from the pinned
-- cv_batch_channels (the payload's output_id is looked up, never a channel id). Revisions/links/QC/outcomes are written here; qc_pass and activation are NOT
-- (they need the image binding and the differentiation round, later steps), so this RPC can only produce candidate + qc_text_pass|qc_fail.
-- Trust boundary (D-13, same as add_story_facts): the engine role runs the TS parser + unified QC and passes the verdict; the DB re-verifies what it can:
-- scope, output ids, rendered_text join, bounds, every claim link is a fact PINNED by this selection (FK-grade check), qc outcome consistent with its rows.
-- Late Off: usage settled, 'incomplete: discarded_hub_off' per channel, NO revision, link or QC row. Result after ambiguous/definitive failure is refused (CP615):
-- ambiguous stays held until the Owner reconciles. Rollback: supabase/rollback/20261211170000_cp06_generation_result_down.sql
begin;

alter table public.cv_batch_state drop constraint cv_batch_state_status_check;
alter table public.cv_batch_state add constraint cv_batch_state_status_check check (status in ('planned', 'reserved', 'sent', 'settled', 'failed_definitive', 'ambiguous',
  'reconciled_consumed', 'reconciled_actual', 'reconciled_released'));
create or replace function contentpilot_private.cv_batch_state_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op <> 'UPDATE' then raise exception 'cv_batch_state is not deletable' using errcode = 'CP615'; end if;
  if (new.batch_id, new.workspace_id, new.hub_id) is distinct from (old.batch_id, old.workspace_id, old.hub_id)
     or (old.request_hash is not null and new.request_hash is distinct from old.request_hash)
     or (old.claim_token is not null and new.claim_token is distinct from old.claim_token) then
    raise exception 'cv_batch_state identity is write-once' using errcode = 'CP615';
  end if;
  if (old.status, new.status) not in (('planned', 'reserved'), ('reserved', 'planned'), ('reserved', 'sent'), ('sent', 'settled'), ('sent', 'failed_definitive'), ('sent', 'ambiguous'),
       ('ambiguous', 'reconciled_consumed'), ('ambiguous', 'reconciled_actual'), ('ambiguous', 'reconciled_released')) then
    raise exception 'illegal batch transition % -> %', old.status, new.status using errcode = 'CP615';
  end if;
  new.updated_at := now();
  return new;
end $$;

-- Exact response identity per batch (one result per batch; a retried batch is a NEW batch row).
create table public.cv_batch_results (
  batch_id      uuid primary key,
  workspace_id  uuid not null,
  hub_id        uuid not null,
  response_hash text not null check (response_hash ~ '^[0-9a-f]{64}$'),
  kind          text not null check (kind in ('mapped', 'batch_rejected', 'discarded_hub_off')),
  usage_tokens  bigint not null check (usage_tokens >= 0),
  usage_source  text not null check (usage_source in ('provider_actual', 'estimated_unknown')),
  revisions     integer not null default 0 check (revisions >= 0),
  created_at    timestamptz not null default now(),
  constraint cv_batch_results_batch_fkey foreign key (workspace_id, hub_id, batch_id) references public.cv_generation_batches (workspace_id, hub_id, id) on delete restrict
);
create trigger cv_batch_results_immutable before update or delete on public.cv_batch_results for each row execute function contentpilot_private.refuse_change();
create trigger cv_batch_results_no_truncate before truncate on public.cv_batch_results for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_batch_results enable row level security;
revoke all on table public.cv_batch_results from public, anon, authenticated, service_role;
grant select on table public.cv_batch_results to authenticated;
create policy "HUB viewers read cv_batch_results" on public.cv_batch_results for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

-- ---------------------------------------------------------------------------
-- Internal helpers (no grants)
-- ---------------------------------------------------------------------------
-- Engine-side join (batch.ts renderText): newline where break_after, else a space.
create function contentpilot_private.cv_render(p_segments jsonb) returns text language sql immutable set search_path = '' as $$
  select string_agg((e.value ->> 'text') || case when e.ordinality = jsonb_array_length(p_segments) then '' when (e.value ->> 'break_after')::boolean then E'\n' else ' ' end, '' order by e.ordinality)
    from jsonb_array_elements(p_segments) with ordinality e(value, ordinality) $$;

create function contentpilot_private.cv_add_outcome(p_ws uuid, p_hub uuid, p_sel uuid, p_ch uuid, p_story uuid, p_outcome text, p_reason text, p_variant uuid, p_rev integer) returns void
language sql security definer set search_path = '' as $$
  insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code, variant_id, revision)
  select p_ws, p_hub, p_sel, p_ch, p_story, (select coalesce(max(o.seq), 0) + 1 from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_sel, p_ch)),
         p_outcome, p_reason, p_variant, p_rev $$;

-- NULL = acceptable item; otherwise a short reason (the item becomes item_invalid, never a revision). Never raises on malformed shapes.
create function contentpilot_private.cv_item_problem(p_item jsonb, p_ws uuid, p_hub uuid, p_sel uuid, p_story uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare seg jsonb; cid jsonb; q jsonb; h integer := 0; r text; v_fails integer := 0;
begin
  if jsonb_typeof(p_item -> 'segments') is distinct from 'array' or jsonb_array_length(p_item -> 'segments') not between 1 and 40 then return 'segments'; end if;
  for seg in select value from jsonb_array_elements(p_item -> 'segments') loop
    if jsonb_typeof(seg) is distinct from 'object' or jsonb_typeof(seg -> 'text') is distinct from 'string' or jsonb_typeof(seg -> 'break_after') is distinct from 'boolean'
       or jsonb_typeof(seg -> 'claim_ids') is distinct from 'array' then return 'segment'; end if;
    if char_length(seg ->> 'text') not between 1 and 600 or coalesce(seg ->> 'field', '') not in ('headline', 'body', 'cta')
       or coalesce(seg ->> 'intent', '') not in ('assert', 'attribute', 'question', 'rhetoric', 'cta') or jsonb_array_length(seg -> 'claim_ids') > 40 then return 'segment'; end if;
    if seg ->> 'field' = 'headline' then h := h + 1; end if;
    for cid in select value from jsonb_array_elements(seg -> 'claim_ids') loop
      -- link laundering at the DB boundary: only facts pinned by THIS selection of THIS story
      if jsonb_typeof(cid) is distinct from 'string' or not exists (select 1 from public.cv_selection_facts sf
           where (sf.workspace_id, sf.hub_id, sf.selection_id, sf.story_id, sf.fact_id) = (p_ws, p_hub, p_sel, p_story, cid #>> '{}')) then return 'unpinned_claim'; end if;
    end loop;
  end loop;
  if h > 1 then return 'headline_count'; end if;
  r := contentpilot_private.cv_render(p_item -> 'segments');
  if char_length(r) > 4000 then return 'too_long'; end if;
  if char_length(coalesce((select string_agg(e ->> 'text', ' ') from jsonb_array_elements(p_item -> 'segments') e where e ->> 'field' = 'headline'), '')) > 300
     or char_length(coalesce((select string_agg(e ->> 'text', ' ') from jsonb_array_elements(p_item -> 'segments') e where e ->> 'field' = 'cta'), '')) > 300 then return 'field_too_long'; end if;
  if char_length(coalesce(p_item ->> 'model_id', '')) > 100 or (p_item ->> 'prompt_hash' is not null and p_item ->> 'prompt_hash' !~ '^[0-9a-f]{64}$')
     or char_length(coalesce(p_item ->> 'qc_code_version', '')) not between 1 and 64 then return 'metadata'; end if;
  q := p_item -> 'qc';
  if jsonb_typeof(q) is distinct from 'object' or coalesce(q ->> 'outcome', '') not in ('qc_text_pass', 'qc_fail') or jsonb_typeof(q -> 'results') is distinct from 'array'
     or jsonb_array_length(q -> 'results') > 100 then return 'qc'; end if;
  for seg in select value from jsonb_array_elements(q -> 'results') loop
    if jsonb_typeof(seg) is distinct from 'object' or char_length(coalesce(seg ->> 'rule_id', '')) not between 1 and 40 or coalesce(seg ->> 'result', '') not in ('pass', 'fail')
       or char_length(coalesce(seg ->> 'reason_code', '')) > 60 or char_length(coalesce(seg ->> 'detail', '')) > 200
       or (seg ->> 'segment_seq' is not null and (seg ->> 'segment_seq' !~ '^[0-9]{1,2}$' or (seg ->> 'segment_seq')::int > 39)) then return 'qc_row'; end if;
    if seg ->> 'result' = 'fail' then v_fails := v_fails + 1; end if;
  end loop;
  -- the verdict must agree with its own rows: a pass with a failing rule, or a fail with no failing rule, is not trusted
  if (q ->> 'outcome' = 'qc_text_pass') <> (v_fails = 0) then return 'qc_inconsistent'; end if;
  return null;
end $$;
revoke all on function contentpilot_private.cv_render(jsonb), contentpilot_private.cv_add_outcome(uuid, uuid, uuid, uuid, uuid, text, text, uuid, integer),
  contentpilot_private.cv_item_problem(jsonb, uuid, uuid, uuid, uuid) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Engine RPCs (NOLOGIN role only; D-13 decides how a runner assumes it)
-- ---------------------------------------------------------------------------
-- S. p_result = {"kind":"mapped","items":[{output_id, segments[], model_id, prompt_hash, qc_code_version, qc:{outcome, results[]}} | {output_id, kind:"item_invalid"}]}
--           | {"kind":"batch_rejected"}. Missing ids are derived HERE from the pinned map (never trusted from the payload).
create function public.record_generation_result(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid, p_usage bigint, p_response_hash text, p_result jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  st public.cv_batch_state; b public.cv_generation_batches; r contentpilot_private.cv_budget_reservations; l contentpilot_private.cv_budget_ledgers; prior public.cv_batch_results;
  v_on boolean; v_kind text; v_items jsonb := '[]'::jsonb; v_ids text[]; it jsonb; bc record; v_problem text; v_var uuid; v_rev integer; v_snap uuid; v_segs jsonb;
  v_revs integer := 0; v_source text; v_amount bigint;
begin
  if p_claim_token is null or coalesce(p_response_hash, '') !~ '^[0-9a-f]{64}$' or (p_usage is not null and p_usage not between 0 and 1000000000000)
     or jsonb_typeof(p_result) is distinct from 'object' or coalesce(p_result ->> 'kind', '') not in ('mapped', 'batch_rejected') then
    raise exception 'Invalid result' using errcode = '22023';
  end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  select * into prior from public.cv_batch_results where batch_id = p_batch_id;
  if found then
    if prior.response_hash = p_response_hash then return jsonb_build_object('result', 'settled', 'kind', prior.kind, 'revisions', prior.revisions, 'replayed', true); end if;
    raise exception 'response_conflict' using errcode = 'CP614';
  end if;
  if st.status <> 'sent' then raise exception 'Batch is not awaiting a result' using errcode = 'CP615'; end if;
  select * into b from public.cv_generation_batches x where x.id = p_batch_id;
  select * into r from contentpilot_private.cv_budget_reservations x where x.id = st.reservation_id;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, r.period_start);

  -- Identity of items (§4.2 step 2): a duplicate or unknown output id makes the whole mapping untrusted.
  v_kind := p_result ->> 'kind';
  if v_kind = 'mapped' then
    if jsonb_typeof(p_result -> 'items') is distinct from 'array' then v_kind := 'batch_rejected';
    else
      v_items := p_result -> 'items';
      select array_agg(e ->> 'output_id') into v_ids from jsonb_array_elements(v_items) e;
      if exists (select 1 from jsonb_array_elements(v_items) e where jsonb_typeof(e) is distinct from 'object' or jsonb_typeof(e -> 'output_id') is distinct from 'string')
         or (select count(distinct x) from unnest(v_ids) x) <> coalesce(cardinality(v_ids), 0)
         or exists (select 1 from unnest(v_ids) x where not exists (select 1 from public.cv_batch_channels c where c.batch_id = p_batch_id and c.output_id = x)) then
        v_kind := 'batch_rejected';
      end if;
    end if;
  end if;

  -- Settlement first (usage already incurred, regardless of HUB state or output quality). Unknown usage is never zero.
  v_source := case when p_usage is null then 'estimated_unknown' else 'provider_actual' end;
  v_amount := coalesce(p_usage, r.reserved_tokens);
  perform contentpilot_private.cv_settle(r.id, v_amount, v_source, 'settled_actual', null, false);
  update public.cv_batch_state set status = 'settled' where batch_id = p_batch_id;

  select s.enabled into v_on from contentpilot_private.cp06_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) for share;
  if v_on is distinct from true then
    perform contentpilot_private.cv_batch_outcome(p_batch_id, 'discarded_hub_off');
    insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, kind, usage_tokens, usage_source) values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, 'discarded_hub_off', v_amount, v_source);
    return jsonb_build_object('result', 'settled', 'kind', 'discarded_hub_off', 'revisions', 0, 'replayed', false);
  end if;
  if v_kind = 'batch_rejected' then
    perform contentpilot_private.cv_batch_outcome(p_batch_id, 'batch_rejected');
    insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, kind, usage_tokens, usage_source) values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, 'batch_rejected', v_amount, v_source);
    return jsonb_build_object('result', 'settled', 'kind', 'batch_rejected', 'revisions', 0, 'replayed', false);
  end if;

  for bc in select * from public.cv_batch_channels c where c.batch_id = p_batch_id order by c.output_id loop
    select e into it from jsonb_array_elements(v_items) e where e ->> 'output_id' = bc.output_id;
    if it is null then
      perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, 'incomplete', 'missing_output', null, null);
      continue;
    end if;
    v_problem := case when it ->> 'kind' = 'item_invalid' then 'malformed_item' else contentpilot_private.cv_item_problem(it, bc.workspace_id, bc.hub_id, bc.selection_id, bc.story_id) end;
    if v_problem is not null then
      perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, 'item_invalid', null, null, null);
      continue;
    end if;
    select sc.snapshot_id into v_snap from public.cv_selection_channels sc where (sc.selection_id, sc.channel_id) = (bc.selection_id, bc.channel_id);
    insert into public.cv_variants (workspace_id, hub_id, story_id, channel_id, platform) values (bc.workspace_id, bc.hub_id, bc.story_id, bc.channel_id, b.platform)
      on conflict (workspace_id, hub_id, story_id, channel_id) do nothing;
    select v.id into v_var from public.cv_variants v where (v.workspace_id, v.hub_id, v.story_id, v.channel_id) = (bc.workspace_id, bc.hub_id, bc.story_id, bc.channel_id);
    select coalesce(max(x.revision), 0) + 1 into v_rev from public.cv_variant_revisions x where x.variant_id = v_var;
    select jsonb_agg(jsonb_build_object('field', e.value ->> 'field', 'text', e.value ->> 'text', 'break_after', (e.value ->> 'break_after')::boolean,
             'intent', e.value ->> 'intent', 'claim_ids', e.value -> 'claim_ids') order by e.ordinality) into v_segs
      from jsonb_array_elements(it -> 'segments') with ordinality e(value, ordinality);
    insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, generation_attempt, batch_id, output_id,
        headline, body, cta, rendered_text, segments, content_sha256, model_id, prompt_hash, qc_code_version)
    select bc.workspace_id, bc.hub_id, v_var, v_rev, bc.story_id, bc.channel_id, bc.selection_id, v_snap, 'generated',
        least(10, (select count(*) from public.cv_variant_revisions y where y.variant_id = v_var and y.selection_id = bc.selection_id) + 1), p_batch_id, bc.output_id,
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'headline'),
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'body'),
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'cta'),
        contentpilot_private.cv_render(v_segs), v_segs, encode(sha256(convert_to(contentpilot_private.cv_render(v_segs), 'UTF8')), 'hex'),
        nullif(it ->> 'model_id', ''), it ->> 'prompt_hash', it ->> 'qc_code_version';
    insert into public.cv_variant_revision_facts (workspace_id, hub_id, variant_id, revision, selection_id, story_id, fact_id, segment_seq)
    select distinct bc.workspace_id, bc.hub_id, v_var, v_rev, bc.selection_id, bc.story_id, c #>> '{}', (e.ordinality - 1)::int
      from jsonb_array_elements(v_segs) with ordinality e(value, ordinality), jsonb_array_elements(e.value -> 'claim_ids') c;
    insert into public.cv_variant_qc_results (workspace_id, hub_id, variant_id, revision, rule_id, result, reason_code, segment_seq, detail)
    select bc.workspace_id, bc.hub_id, v_var, v_rev, q ->> 'rule_id', q ->> 'result', nullif(q ->> 'reason_code', ''), (q ->> 'segment_seq')::int, nullif(q ->> 'detail', '')
      from jsonb_array_elements(it -> 'qc' -> 'results') q;
    perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, 'candidate', null, v_var, v_rev);
    perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, it -> 'qc' ->> 'outcome', null, v_var, v_rev);
    v_revs := v_revs + 1;
  end loop;
  insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, kind, usage_tokens, usage_source, revisions)
  values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, 'mapped', v_amount, v_source, v_revs);
  return jsonb_build_object('result', 'settled', 'kind', 'mapped', 'revisions', v_revs, 'replayed', false);
end $$;

-- S. Durable refusal: reserve_generation_budget returned a refusal RESULT (no call was made). Only for a batch still 'planned' (nothing reserved/claimed).
-- Writes 'skipped: budget_exhausted' per channel unless that is already the latest outcome (idempotent). The DB cannot re-derive the refusal (trusted engine, D-13).
create function public.record_budget_refusal(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_reason text) returns integer
language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state; bc record; n integer := 0;
begin
  if coalesce(p_reason, '') not in ('budget_unconfigured', 'budget_exhausted', 'ledger_frozen', 'too_many_in_flight') then raise exception 'Invalid refusal' using errcode = '22023'; end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.status <> 'planned' then raise exception 'Batch is not refusable' using errcode = 'CP615'; end if;
  for bc in select * from public.cv_batch_channels c where c.batch_id = p_batch_id order by c.output_id loop
    if (select o.reason_code from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (bc.selection_id, bc.channel_id) order by o.seq desc limit 1) is distinct from 'budget_exhausted' then
      perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, 'skipped', 'budget_exhausted', null, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

revoke all on function public.record_generation_result(uuid, uuid, uuid, uuid, bigint, text, jsonb), public.record_budget_refusal(uuid, uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.record_generation_result(uuid, uuid, uuid, uuid, bigint, text, jsonb), public.record_budget_refusal(uuid, uuid, uuid, text) to contentpilot_cp06_engine;
commit;
