-- CP06: QC-approved hashtags are part of the publishable text. Contract (follows batch.ts renderText): rendered_text = render(segments) + (tags ? "\n" + tags.join(" ") : ""),
-- content_sha256 covers that final text exactly once; the structured tags are kept separately (hashtags) and tied to the text tail by a CHECK.
-- Shape '#' + 1..59 non-space/non-'#' chars, max 30, case/NFC-insensitive duplicates refused (item_invalid, never dropped). TS parity: src/lib/variants/batch.ts HASHTAG_RE.
-- Rollback: supabase/rollback/20261211240000_cp06_variant_hashtags_down.sql
begin;

create function contentpilot_private.cv_tags_line(p_tags jsonb) returns text language sql immutable set search_path = '' as $$
  select string_agg(e.value #>> '{}', ' ' order by e.ordinality) from jsonb_array_elements(p_tags) with ordinality e(value, ordinality) $$;
create function contentpilot_private.cv_render_final(p_segments jsonb, p_tags jsonb) returns text language sql immutable set search_path = '' as $$
  select contentpilot_private.cv_render(p_segments) || case when jsonb_array_length(coalesce(p_tags, '[]'::jsonb)) = 0 then '' else E'\n' || contentpilot_private.cv_tags_line(p_tags) end $$;
revoke all on function contentpilot_private.cv_tags_line(jsonb), contentpilot_private.cv_render_final(jsonb, jsonb) from public, anon, authenticated, service_role;

alter table public.cv_variant_revisions add column hashtags jsonb not null default '[]'::jsonb;
alter table public.cv_variant_revisions add constraint cv_variant_revisions_hashtags check (
  jsonb_typeof(hashtags) = 'array' and jsonb_array_length(hashtags) <= 30
  and (jsonb_array_length(hashtags) = 0 or right(rendered_text, char_length(contentpilot_private.cv_tags_line(hashtags)) + 1) = E'\n' || contentpilot_private.cv_tags_line(hashtags)));

create or replace function contentpilot_private.cv_item_problem(p_item jsonb, p_ws uuid, p_hub uuid, p_sel uuid, p_story uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare seg jsonb; cid jsonb; q jsonb; h integer := 0; r text; v_fails integer := 0; v_ver text; v_nseg integer; v_seq integer; v_key text; v_keys text[] := '{}'; v_rules text[] := '{}'; v_tags jsonb; v_tgs text[] := '{}'; v_tg text;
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
      -- a pinned fact flagged as conflicting is not assertable (pinSelection conflict group): linking it is refused
      if exists (select 1 from public.cv_selection_facts sf where (sf.selection_id, sf.fact_id) = (p_sel, cid #>> '{}') and sf.conflict) then return 'conflicting_fact'; end if;
    end loop;
  end loop;
  if h > 1 then return 'headline_count'; end if;
  -- hashtags: publishable text, never silently dropped. Shape/count/duplicates are refused here; profile conformance is a QC row (hashtags_over_max)
  v_tags := coalesce(p_item -> 'hashtags', '[]'::jsonb);
  if jsonb_typeof(v_tags) is distinct from 'array' or jsonb_array_length(v_tags) > 30 then return 'hashtags'; end if;
  for seg in select value from jsonb_array_elements(v_tags) loop
    if jsonb_typeof(seg) is distinct from 'string'
       or (seg #>> '{}') !~ '^#[^#[:space:]\u00a0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff]{1,59}$' then return 'hashtag'; end if;
    v_tg := lower(normalize(seg #>> '{}', NFC));
    if v_tg = any (v_tgs) then return 'hashtag_duplicate'; end if;
    v_tgs := v_tgs || v_tg;
  end loop;
  r := contentpilot_private.cv_render_final(p_item -> 'segments', v_tags);
  if char_length(r) > 4000 then return 'too_long'; end if;
  if char_length(coalesce((select string_agg(e ->> 'text', ' ') from jsonb_array_elements(p_item -> 'segments') e where e ->> 'field' = 'headline'), '')) > 300
     or char_length(coalesce((select string_agg(e ->> 'text', ' ') from jsonb_array_elements(p_item -> 'segments') e where e ->> 'field' = 'cta'), '')) > 300 then return 'field_too_long'; end if;
  if char_length(coalesce(p_item ->> 'model_id', '')) > 100 or (p_item ->> 'prompt_hash' is not null and p_item ->> 'prompt_hash' !~ '^[0-9a-f]{64}$')
     or char_length(coalesce(p_item ->> 'qc_code_version', '')) not between 1 and 64 then return 'metadata'; end if;
  v_nseg := jsonb_array_length(p_item -> 'segments');
  -- the item's QC rule version must be the one pinned by the selection and must have a registered rule set (mandatory coverage below)
  select s.qc_code_version into v_ver from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (p_ws, p_hub, p_sel);
  if v_ver is null or p_item ->> 'qc_code_version' is distinct from v_ver
     or not exists (select 1 from contentpilot_private.cv_qc_rules x where x.qc_code_version = v_ver) then return 'qc_version'; end if;
  q := p_item -> 'qc';
  if jsonb_typeof(q) is distinct from 'object' or coalesce(q ->> 'outcome', '') not in ('qc_text_pass', 'qc_fail') or jsonb_typeof(q -> 'results') is distinct from 'array'
     or jsonb_array_length(q -> 'results') > 100 then return 'qc'; end if;
  for seg in select value from jsonb_array_elements(q -> 'results') loop
    if jsonb_typeof(seg) is distinct from 'object' or char_length(coalesce(seg ->> 'rule_id', '')) not between 1 and 40 or coalesce(seg ->> 'result', '') not in ('pass', 'fail')
       or char_length(coalesce(seg ->> 'reason_code', '')) > 60 or char_length(coalesce(seg ->> 'detail', '')) > 200
       or (seg ->> 'segment_seq' is not null and (seg ->> 'segment_seq' !~ '^[0-9]{1,2}$' or (seg ->> 'segment_seq')::int > 39)) then return 'qc_row'; end if;
    if seg ->> 'result' = 'fail' then v_fails := v_fails + 1; end if;
    -- rule must be registered for this version; segment index must exist in THIS item; exact duplicate rows are malformed
    if not exists (select 1 from contentpilot_private.cv_qc_rules x where (x.qc_code_version, x.rule_id) = (v_ver, seg ->> 'rule_id')) then return 'qc_rule'; end if;
    if seg ->> 'segment_seq' is not null then
      v_seq := (seg ->> 'segment_seq')::int;
      if v_seq >= v_nseg then return 'qc_segment'; end if;
    end if;
    v_key := (seg ->> 'rule_id') || '|' || coalesce(seg ->> 'segment_seq', '') || '|' || coalesce(seg ->> 'reason_code', '') || '|' || (seg ->> 'result');
    if v_key = any (v_keys) then return 'qc_duplicate'; end if;
    v_keys := v_keys || v_key; v_rules := v_rules || (seg ->> 'rule_id');
  end loop;
  -- complete versioned coverage: every mandatory rule of this version has at least one row (an empty or partial result list is never a pass)
  if exists (select 1 from contentpilot_private.cv_qc_rules x where x.qc_code_version = v_ver and x.mandatory and x.rule_id <> all (v_rules)) then return 'qc_incomplete'; end if;
  -- the verdict must agree with its own rows: a pass with a failing rule, or a fail with no failing rule, is not trusted
  if (q ->> 'outcome' = 'qc_text_pass') <> (v_fails = 0) then return 'qc_inconsistent'; end if;
  return null;
end $$;

create or replace function public.record_generation_result(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid, p_usage bigint, p_response_hash text, p_result jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_pay text;
  st public.cv_batch_state; b public.cv_generation_batches; r contentpilot_private.cv_budget_reservations; l contentpilot_private.cv_budget_ledgers; prior public.cv_batch_results;
  v_on boolean; v_kind text; v_items jsonb := '[]'::jsonb; v_ids text[]; it jsonb; bc record; v_problem text; v_var uuid; v_rev integer; v_snap uuid; v_segs jsonb;
  v_revs integer := 0; v_tags jsonb; v_source text; v_amount bigint; v_sel uuid; v_att integer;
begin
  if p_claim_token is null or coalesce(p_response_hash, '') !~ '^[0-9a-f]{64}$' or (p_usage is not null and p_usage not between 0 and 1000000000000)
     or jsonb_typeof(p_result) is distinct from 'object' or coalesce(p_result ->> 'kind', '') not in ('mapped', 'batch_rejected') then
    raise exception 'Invalid result' using errcode = '22023';
  end if;
  -- identity computed HERE from the actual payload and usage; the caller-supplied hash alone is never the identity
  v_pay := encode(sha256(convert_to(coalesce(p_usage::text, 'null') || '|' || p_result::text, 'UTF8')), 'hex');
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  select * into prior from public.cv_batch_results where batch_id = p_batch_id;
  if found then
    if prior.response_hash = p_response_hash and prior.payload_sha256 = v_pay then return jsonb_build_object('result', 'settled', 'kind', prior.kind, 'revisions', prior.revisions, 'replayed', true); end if;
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
  -- lock order: batch -> ledger -> HUB -> selection(s, sorted) -> variant; the same selection lock as record_differentiation_round / activate / record_no_image
  -- serializes outcome seq and revision numbering (no unique-violation abort of an already incurred settlement)
  for v_sel in select distinct c.selection_id from public.cv_batch_channels c where c.batch_id = p_batch_id order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || v_sel, 0));
  end loop;
  if v_on is distinct from true then
    perform contentpilot_private.cv_batch_outcome(p_batch_id, 'discarded_hub_off');
    insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, payload_sha256, kind, usage_tokens, usage_source) values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, v_pay, 'discarded_hub_off', v_amount, v_source);
    return jsonb_build_object('result', 'settled', 'kind', 'discarded_hub_off', 'revisions', 0, 'replayed', false);
  end if;
  if v_kind = 'batch_rejected' then
    perform contentpilot_private.cv_batch_outcome(p_batch_id, 'batch_rejected');
    insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, payload_sha256, kind, usage_tokens, usage_source) values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, v_pay, 'batch_rejected', v_amount, v_source);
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
    perform 1 from public.cv_variants v where v.id = v_var for update;
    -- per variant at most 3 generations (initial + 2 regenerations, design §4.3); beyond that the output is not stored
    select count(*) + 1 into v_att from public.cv_variant_revisions y where y.variant_id = v_var and y.selection_id = bc.selection_id;
    if v_att > 3 then
      perform contentpilot_private.cv_add_outcome(bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id, 'skipped', 'budget_exhausted', null, null);
      continue;
    end if;
    select coalesce(max(x.revision), 0) + 1 into v_rev from public.cv_variant_revisions x where x.variant_id = v_var;
    select jsonb_agg(jsonb_build_object('field', e.value ->> 'field', 'text', e.value ->> 'text', 'break_after', (e.value ->> 'break_after')::boolean,
             'intent', e.value ->> 'intent', 'claim_ids', e.value -> 'claim_ids') order by e.ordinality) into v_segs
      from jsonb_array_elements(it -> 'segments') with ordinality e(value, ordinality);
    v_tags := coalesce(it -> 'hashtags', '[]'::jsonb);
    insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, generation_attempt, batch_id, output_id,
        headline, body, cta, rendered_text, hashtags, segments, content_sha256, model_id, prompt_hash, qc_code_version)
    select bc.workspace_id, bc.hub_id, v_var, v_rev, bc.story_id, bc.channel_id, bc.selection_id, v_snap, 'generated',
        v_att, p_batch_id, bc.output_id,
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'headline'),
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'body'),
        (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'cta'),
        contentpilot_private.cv_render_final(v_segs, v_tags), v_tags, v_segs, encode(sha256(convert_to(contentpilot_private.cv_render_final(v_segs, v_tags), 'UTF8')), 'hex'),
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
  insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, payload_sha256, kind, usage_tokens, usage_source, revisions)
  values (p_batch_id, p_workspace_id, p_hub_id, p_response_hash, v_pay, 'mapped', v_amount, v_source, v_revs);
  return jsonb_build_object('result', 'settled', 'kind', 'mapped', 'revisions', v_revs, 'replayed', false);
end $$;

commit;
