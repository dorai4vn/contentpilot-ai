\set ON_ERROR_STOP on
-- CP06 step 2D (prefix c06d): record_generation_result settlement, exact replay/conflict, pinned mapping, partial failure, late Off, budget refusal. Synthetic only; disposable DB only.
create function pg_temp.check_mode(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.denied(stmt text, expected text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
-- one engine-validated item: a body segment linked to `claim`, with a qc verdict
create function pg_temp.item(oid text, claim text, qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', 'Gamma thắng Delta 1-0 ở vòng này.', 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', case when qc_outcome = 'qc_fail' then 'fail' else 'pass' end, 'reason_code', null))))
$$;
\set ws 'c0680000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0681'
\set mgr '00000000-0000-0000-0000-0000000c0682'
\set viewer '00000000-0000-0000-0000-0000000c0683'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
\set tok_a 'c0000000-0000-0000-0000-0000000d00a1'
\set tok_b 'c0000000-0000-0000-0000-0000000d00b1'
\set tok_c 'c0000000-0000-0000-0000-0000000d00c1'
\set fact 'f_2222222222222222'
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing; -- fixture rule set for the synthetic qc-1 version
insert into auth.users (id, email) select u::uuid, 'c06d-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 result WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C06D Hub A', 'c06d-hub-a') as hub_a \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel(:'ws', :'hub_a', 'telegram', 'D' || lpad(n::text, 2, '0'), '-10068000000' || lpad(n::text, 2, '0')) from generate_series(1, 12) n;
select public.store_channel_credential(:'ws', :'hub_a', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hub_a';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hub_a';
select array_agg(id)::text as arr from public.social_channels where hub_id = :'hub_a' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha(case when name = 'D12' then 'kb' else 'ka' end), 'language', 'vi'))::text as pl_all
  from public.social_channels where hub_id = :'hub_a' \gset
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true); reset role;
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06d-story-1', 'event-v4', true, null, 'https://example.test/d', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('d1')) as story \gset
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cd'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story', :'arr'::uuid[], :'pv', :'ph', 'qc-1', 'req-key-d001') as sel \gset
reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub_a', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub_a', 20000, 90); reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub_a', :'sel', :'pl_all'::jsonb, 'initial', 1);
reset role;
select id as b_a0 from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('ka') and chunk = 0 \gset
select id as b_a1 from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('ka') and chunk = 1 \gset
select id as b_b from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('kb') \gset

-- A. no result without a claim ------------------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,100,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), 'CP616', 'unclaimed batch: no result (no unclaimed work is recorded)');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a0', pg_temp.sha('r0'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_a0 reserved');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,100,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), 'CP616', 'reserved but unclaimed: still refused');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a0', :'tok_a'), 'b_a0 claimed');
reset role;
select pg_temp.check_mode((select count(*) = 0 from public.cv_variant_revisions where hub_id = :'hub_a'), 'no revision exists before any result');

-- B. authority ----------------------------------------------------------------------------------------------------------------------
set role authenticated;
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,100,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), '42501', 'manager cannot record a result (engine only)');
select pg_temp.denied(format('select public.record_budget_refusal(%L,%L,%L,''budget_exhausted'')', :'ws', :'hub_a', :'b_b'), '42501', 'manager cannot record a refusal');
reset role;
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,100,''bad'',''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a'), '22023', 'malformed response hash refused');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,100,%L,''{"kind":"qc_pass"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), '22023', 'unknown result kind refused');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,gen_random_uuid(),%L,100,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'tok_a', pg_temp.sha('x')), 'CP404', 'unknown batch');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,gen_random_uuid(),100,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', pg_temp.sha('x')), 'CP616', 'foreign claim token (fencing)');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,-1,%L,''{"kind":"batch_rejected"}'')', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), '22023', 'negative usage refused');

-- C. mixed result: 1 valid, 1 unpinned claim, 1 declared invalid, rest missing -----------------------------------------------------------
reset role;
select output_id as o_ok from public.cv_batch_channels where batch_id = :'b_a0' order by output_id limit 1 \gset
select output_id as o_bad from public.cv_batch_channels where batch_id = :'b_a0' order by output_id offset 1 limit 1 \gset
select output_id as o_inv from public.cv_batch_channels where batch_id = :'b_a0' order by output_id offset 2 limit 1 \gset
select channel_id as ch_ok from public.cv_batch_channels where batch_id = :'b_a0' and output_id = :'o_ok' \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o_ok', :'fact'), pg_temp.item(:'o_bad', 'f_ffffffffffffffff'),
  jsonb_build_object('output_id', :'o_inv', 'kind', 'item_invalid')))::text as res_mixed \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o_ok', :'fact')))::text as res_other \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-a0'), :'res_mixed'::jsonb) ->> 'revisions') = '1', 'mixed batch settles: exactly 1 revision persisted');
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-a0'), :'res_mixed'::jsonb) ->> 'replayed') = 'true', 'exact replay returns the stored result (no second revision)');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,1500,%L,%L::jsonb)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-other'), :'res_other'), 'CP614', 'same batch, different response CONFLICTS');
reset role;
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_revisions r where r.batch_id = :'b_a0' and r.channel_id = :'ch_ok' and r.revision = 1 and r.output_id = :'o_ok'
  and r.content_sha256 = pg_temp.sha(r.rendered_text) and r.snapshot_id = (select snapshot_id from public.cv_selection_channels where selection_id = :'sel' and channel_id = :'ch_ok')), 'revision mapped via the PINNED output map, hash recomputed, snapshot from the selection');
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_revision_facts where hub_id = :'hub_a'), 'fact link written from a pinned claim');
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_qc_results where hub_id = :'hub_a' and rule_id = 'facts' and result = 'pass'), 'QC rows stored');
select pg_temp.check_mode((select array_agg(outcome order by seq) = array['candidate', 'qc_text_pass'] from public.cv_channel_outcomes where channel_id = :'ch_ok'), 'outcomes: candidate then qc_text_pass');
select pg_temp.check_mode((select count(*) = 2 from public.cv_channel_outcomes o join public.cv_batch_channels bc using (selection_id, channel_id) where bc.batch_id = :'b_a0' and bc.output_id in (:'o_bad', :'o_inv') and o.outcome = 'item_invalid'),
  'unpinned claim and declared-invalid items become item_invalid with NO revision');
select pg_temp.check_mode((select count(*) = 7 from public.cv_channel_outcomes where hub_id = :'hub_a' and outcome = 'incomplete' and reason_code = 'missing_output'), 'missing ids derived from the pinned map: incomplete/missing_output (7)');
select pg_temp.check_mode((select count(*) = 0 from public.cv_channel_outcomes where hub_id = :'hub_a' and outcome = 'qc_pass'), 'no qc_pass without image binding + differentiation round');
select pg_temp.check_mode((select consumed_tokens = 1500 and reserved_tokens = 0 and in_flight = 0 and overrun_tokens = 0 and not frozen from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'ledger settled at ACTUAL usage 1500');
select pg_temp.check_mode((select status = 'settled' from public.cv_batch_state where batch_id = :'b_a0'), 'batch terminal: settled');
select pg_temp.check_mode((select usage_source = 'provider_actual' and usage_tokens = 1500 and revisions = 1 from public.cv_batch_results where batch_id = :'b_a0'), 'result identity stored');
select pg_temp.denied(format('update public.cv_batch_results set kind = ''mapped'' where batch_id = %L', :'b_a0'), '42501', 'result row immutable');
select pg_temp.denied(format('update public.cv_batch_state set status = ''sent'' where batch_id = %L', :'b_a0'), 'CP615', 'settled is terminal');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_budget_refusal(%L,%L,%L,''budget_exhausted'')', :'ws', :'hub_a', :'b_a0'), 'CP615', 'refusal only for a never-reserved batch');

-- D. batch rejected (duplicate ids) + unknown usage settles at the reserved amount -----------------------------------------------------
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_b', pg_temp.sha('rb'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_b reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_b', :'tok_b'), 'b_b claimed');
reset role;
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item('o1', :'fact'), pg_temp.item('o1', :'fact')))::text as res_dup \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_b', :'tok_b', null, pg_temp.sha('resp-b'), :'res_dup'::jsonb) ->> 'kind') = 'batch_rejected', 'duplicate output ids => whole batch rejected (no revision)');
reset role;
select pg_temp.check_mode((select usage_source = 'estimated_unknown' and usage_tokens = 2100 from public.cv_batch_results where batch_id = :'b_b'), 'unknown usage settles at the reserved bound, never zero');
select pg_temp.check_mode((select count(*) = 1 from public.cv_channel_outcomes o join public.cv_batch_channels bc using (selection_id, channel_id) where bc.batch_id = :'b_b' and o.reason_code = 'batch_rejected'), 'durable incomplete: batch_rejected');
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_revisions where hub_id = :'hub_a'), 'still only the one revision from batch a0');
select pg_temp.check_mode((select consumed_tokens = 3600 and reserved_tokens = 0 and in_flight = 0 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'ledger consumed 1500 + 2100');

-- E. durable budget refusal, then a late Off settles without admitting output ----------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_budget_refusal(%L,%L,%L,''whatever'')', :'ws', :'hub_a', :'b_a1'), '22023', 'unknown refusal reason');
select pg_temp.check_mode(public.record_budget_refusal(:'ws', :'hub_a', :'b_a1', 'budget_exhausted') = 1, 'refusal recorded: skipped / budget_exhausted per channel');
select pg_temp.check_mode(public.record_budget_refusal(:'ws', :'hub_a', :'b_a1', 'budget_exhausted') = 0, 'refusal is idempotent');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a1', pg_temp.sha('r1'), 1000, 100, 1000) ->> 'result') = 'reserved', 'the same batch still reserves later');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a1', :'tok_c'), 'b_a1 claimed while On');
reset role; set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', false); reset role;
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item('o1', :'fact')))::text as res_off \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a1', :'tok_c', 5000, pg_temp.sha('resp-c'), :'res_off'::jsonb) ->> 'kind') = 'discarded_hub_off', 'HUB Off at return: settle-only (class S still allowed)');
reset role;
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_revisions where hub_id = :'hub_a') and (select count(*) = 1 from public.cv_variant_qc_results where hub_id = :'hub_a') and (select count(*) = 1 from public.cv_variant_revision_facts where hub_id = :'hub_a'),
  'late Off stored NO revision, fact link or QC row');
select pg_temp.check_mode((select count(*) = 1 from public.cv_channel_outcomes o join public.cv_batch_channels bc using (selection_id, channel_id) where bc.batch_id = :'b_a1' and o.reason_code = 'discarded_hub_off'), 'durable incomplete: discarded_hub_off');
select pg_temp.check_mode((select consumed_tokens = 8600 and overrun_tokens = 2900 and frozen and in_flight = 0 and reserved_tokens = 0 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'),
  'actual 5000 accounted, overrun 2900 shown separately, ledger frozen');
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a1', :'tok_c', 5000, pg_temp.sha('resp-c'), :'res_off'::jsonb) ->> 'replayed') = 'true', 'replay after late Off is still exact');
reset role;

-- F. viewers read results, outsiders do not; cross-HUB isolation ---------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 3 from public.cv_batch_results where hub_id = :'hub_a'), 'HUB viewer reads the result identities');
select pg_temp.denied('insert into public.cv_batch_results (batch_id, workspace_id, hub_id, response_hash, kind, usage_tokens, usage_source) select gen_random_uuid(), workspace_id, hub_id, response_hash, kind, 1, usage_source from public.cv_batch_results limit 1', '42501', 'no direct writes for API roles');
reset role;
