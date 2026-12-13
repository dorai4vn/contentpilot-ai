\set ON_ERROR_STOP on
-- CP06: bounded retry/regeneration (planner + round readiness + exhaustion) and fail-closed cv_claim_valid (prefix c0a). Disposable database only.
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
-- simulate a SETTLED batch (the real settle path is covered in 99l/99m): any outstanding batch of the selection becomes failed_definitive
create function pg_temp.settle_all(sel uuid) returns void language plpgsql as $$
begin
  alter table public.cv_batch_state disable trigger cv_batch_state_guard;
  update public.cv_batch_state s set status = 'failed_definitive', claim_token = gen_random_uuid(), claimed_at = now()
   where s.status in ('planned', 'reserved', 'sent') and s.batch_id in (select b.id from public.cv_generation_batches b where b.selection_id = sel);
  alter table public.cv_batch_state enable trigger cv_batch_state_guard;
end $$;
create function pg_temp.outcome(sel uuid, ch uuid, o text, r text) returns void language sql as $$
  insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
  select s.workspace_id, s.hub_id, s.id, ch, s.story_id, coalesce((select max(x.seq) from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (sel, ch)), 0) + 1, o, r
    from public.cv_selections s where s.id = sel $$;
create function pg_temp.plan(chs text[], ck text) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('channel_id', c::uuid, 'compat_key', pg_temp.sha(ck), 'language', 'vi')) from unnest(chs) c $$;

\set ws 'c0a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0a01'
\set mgr '00000000-0000-0000-0000-0000000c0a02'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
reset role;
insert into auth.users (id, email) select u::uuid, 'c0a-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 retry WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C0A Hub', 'c0a-hub') as hub \gset
select public.grant_hub_member(:'ws', :'hub', :'mgr', 'manager');
select public.create_channel(:'ws', :'hub', 'telegram', 'R1', '-1006200000001') as ch1 \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'R2', '-1006200000002') as ch2 \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'R3', '-1006200000003') as ch3 \gset
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.store_channel_credential(:'ws', :'hub', :'ch1', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40)));
select public.store_channel_credential(:'ws', :'hub', :'ch2', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('B', 40)));
select public.store_channel_credential(:'ws', :'hub', :'ch3', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('C', 40)));
select public.set_cp06_hub_enabled(:'ws', :'hub', true);
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id in (:'ch1', :'ch2', :'ch3');
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub', 90);
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', 'key-c0a-story', 'event-v4', true, null, 'https://example.test/r', 'Alpha thang Beta 2-1', 'Tin ngan.', pg_temp.sha('r1')) as story \gset
select cp06_test.add_story_facts(:'ws', :'hub', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', 'f_2222222222222222', 'claim_sha256', pg_temp.sha('c-r'),
    'claim', jsonb_build_object('subject', 'Alpha', 'predicate', 'match_result', 'object', 'Beta', 'value', '2-1', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 20, 'span_sha256', pg_temp.sha('Alpha thang Beta 2-1'))))));
reset role; set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub', :'story', array[:'ch1', :'ch2', :'ch3']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-r001') as sel \gset
select public.create_variant_selection(:'ws', :'hub', :'story', array[:'ch1']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-r002') as sel1 \gset
select public.create_variant_selection(:'ws', :'hub', :'story', array[:'ch1']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-r003') as sel2 \gset
select public.create_variant_selection(:'ws', :'hub', :'story', array[:'ch1']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-r004') as sel3 \gset
reset role;

-- A. C=3: cap = 2*1 + max(1, ceil(0.9)) = 3 calls --------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1', :'ch2', :'ch3'], 'ck'), 'initial', 1) = 1, 'initial plan: one batch (B = 1)');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''regenerate'',2)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck')), 'CP610', 'no outcome yet: nothing to regenerate');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''regenerate'',4)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck')), '22023', 'attempt 4 does not exist (variant cap generation_attempt <= 3)');
reset role;
-- outstanding (planned) batch: the round must not be ready and nothing may be retried
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub', :'sel', contentpilot_private.cv_diff_set_hash(:'sel'::uuid)), 'CP620', 'round not ready while a batch is outstanding (planned)');
update public.cv_batch_state set status = 'reserved' where batch_id in (select id from public.cv_generation_batches where selection_id = :'sel');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub', :'sel', contentpilot_private.cv_diff_set_hash(:'sel'::uuid)), 'CP620', 'round not ready while a batch is outstanding (reserved)');
select pg_temp.settle_all(:'sel');
select pg_temp.outcome(:'sel', :'ch1', 'qc_fail', null);
select pg_temp.outcome(:'sel', :'ch2', 'item_invalid', null);
select pg_temp.outcome(:'sel', :'ch3', 'incomplete', 'call_ambiguous');
select pg_temp.check_mode(contentpilot_private.cv_retry_eligible(:'sel', :'ch1', true) and contentpilot_private.cv_retry_eligible(:'sel', :'ch2', true), 'qc_fail and item_invalid are retry-eligible');
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel', :'ch3', true), 'call_ambiguous is never auto-retried');
-- item_invalid is NOT terminal: differentiation must wait for the bounded retry
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub', :'sel', contentpilot_private.cv_diff_set_hash(:'sel'::uuid)), 'CP620', 'no premature differentiation while retry is eligible');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''retry'',2)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch3'], 'ck')), 'CP610', 'ambiguous send is not retried');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''retry'',2)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck')), 'CP610', 'qc_fail needs reason regenerate, not retry');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''regenerate'',2)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'other')), 'CP612', 'compat key frozen at attempt 1');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck'), 'regenerate', 2) = 1, 'ch1 regenerated (call 2 of 3)');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck'), 'regenerate', 2) = 0, 'replay of the same attempt plans nothing (no double spend)');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''regenerate'',3)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck')), 'CP610', 'attempt 3 refused while attempt 2 is outstanding');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel', pg_temp.plan(array[:'ch2'], 'ck'), 'retry', 2) = 1, 'ch2 retried (call 3 of 3)');
reset role;
select pg_temp.settle_all(:'sel');
select pg_temp.outcome(:'sel', :'ch1', 'qc_fail', null);
select pg_temp.outcome(:'sel', :'ch2', 'item_invalid', null);
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel', :'ch1', true) and not contentpilot_private.cv_retry_eligible(:'sel', :'ch2', true), 'per-selection call cap (3) reached: nothing retry-eligible');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''regenerate'',3)', :'ws', :'hub', :'sel', pg_temp.plan(array[:'ch1'], 'ck')), 'CP610', 'call cap refuses a 4th call');
select pg_temp.check_mode(public.finalize_exhausted_channels(:'ws', :'hub', :'sel') = 1, 'exactly the exhausted item_invalid channel is terminalised');
select pg_temp.check_mode(public.finalize_exhausted_channels(:'ws', :'hub', :'sel') = 0, 'finalize is idempotent');
reset role;
select pg_temp.check_mode((select outcome = 'skipped' and reason_code = 'budget_exhausted' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch2' order by seq desc limit 1), 'ch2 => skipped/budget_exhausted');
select pg_temp.check_mode((select outcome = 'qc_fail' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch1' order by seq desc limit 1), 'exhausted qc_fail stays qc_fail');
select pg_temp.check_mode((select outcome = 'incomplete' and reason_code = 'call_ambiguous' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch3' order by seq desc limit 1), 'ambiguous channel is never rewritten');
select pg_temp.check_mode(public.record_differentiation_round(:'ws', :'hub', :'sel', 1, contentpilot_private.cv_diff_set_hash(:'sel'::uuid), '[]'::jsonb) ->> 'result' = 'recorded', 'all channels terminal => the round is ready');

-- B. C=1: three attempts (1 initial + 2 regenerations) fit the cap 2*1 + 1 = 3 ---------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel1', pg_temp.plan(array[:'ch1'], 'ck'), 'initial', 1) = 1, 'sel1 attempt 1');
reset role; select pg_temp.settle_all(:'sel1'); select pg_temp.outcome(:'sel1', :'ch1', 'qc_fail', null);
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel1', pg_temp.plan(array[:'ch1'], 'ck'), 'regenerate', 2) = 1, 'sel1 attempt 2');
reset role; select pg_temp.settle_all(:'sel1'); select pg_temp.outcome(:'sel1', :'ch1', 'qc_fail', null);
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel1', pg_temp.plan(array[:'ch1'], 'ck'), 'regenerate', 3) = 1, 'sel1 attempt 3 (second regeneration)');
reset role; select pg_temp.settle_all(:'sel1'); select pg_temp.outcome(:'sel1', :'ch1', 'qc_fail', null);
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel1', :'ch1', true), 'variant cap: no 4th attempt');
select pg_temp.check_mode((select count(*) = 3 from public.cv_generation_batches where selection_id = :'sel1'), 'exactly 3 batch rows (3 reservations at most)');
-- qc_text_pass is never regenerated
select pg_temp.outcome(:'sel1', :'ch1', 'qc_text_pass', null);
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel1', :'ch1', true), 'a passing variant is not retry-eligible');

-- B2. per-BATCH limit (2 whole-batch failures) is separate from the per-VARIANT limit (3 attempts) --------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel2', pg_temp.plan(array[:'ch1'], 'ck'), 'initial', 1) = 1, 'sel2 attempt 1');
reset role; select pg_temp.settle_all(:'sel2'); select pg_temp.outcome(:'sel2', :'ch1', 'incomplete', 'batch_rejected');
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel2', pg_temp.plan(array[:'ch1'], 'ck'), 'retry', 2) = 1, 'sel2: first whole-batch reject => one retry');
reset role; select pg_temp.settle_all(:'sel2'); select pg_temp.outcome(:'sel2', :'ch1', 'incomplete', 'batch_rejected');
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel2', :'ch1', true), 'whole-batch reject twice stops (batch limit 2) although the variant and the call cap have room');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''retry'',3)', :'ws', :'hub', :'sel2', pg_temp.plan(array[:'ch1'], 'ck')), 'CP610', 'no third whole-batch resend');
select pg_temp.check_mode(public.finalize_exhausted_channels(:'ws', :'hub', :'sel2') = 1, 'sel2 channel terminalised');
reset role;
select pg_temp.check_mode((select outcome = 'skipped' and reason_code = 'retry_exhausted' from public.cv_channel_outcomes where selection_id = :'sel2' and channel_id = :'ch1' order by seq desc limit 1), 'attempt limits spent with call-cap headroom => retry_exhausted, NOT budget_exhausted');
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel3', pg_temp.plan(array[:'ch1'], 'ck'), 'initial', 1) = 1, 'sel3 attempt 1');
reset role; select pg_temp.settle_all(:'sel3'); select pg_temp.outcome(:'sel3', :'ch1', 'incomplete', 'batch_rejected');
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel3', pg_temp.plan(array[:'ch1'], 'ck'), 'retry', 2) = 1, 'sel3 attempt 2');
reset role; select pg_temp.settle_all(:'sel3'); select pg_temp.outcome(:'sel3', :'ch1', 'qc_fail', null);
select pg_temp.check_mode(contentpilot_private.cv_retry_eligible(:'sel3', :'ch1', true), 'one whole-batch reject then a variant qc_fail can still reach attempt 3');
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub', :'sel3', pg_temp.plan(array[:'ch1'], 'ck'), 'regenerate', 3) = 1, 'sel3 attempt 3');
select pg_temp.check_mode(jsonb_array_length(public.get_retry_plan(:'ws', :'hub', :'sel3')) = 0, 'get_retry_plan: outstanding attempt 3 => nothing to plan');
select pg_temp.check_mode(public.get_retry_plan(:'ws', :'hub', :'sel1') = '[]'::jsonb, 'get_retry_plan: exhausted/passing channel is not listed');
reset role;
select pg_temp.settle_all(:'sel3'); select pg_temp.outcome(:'sel3', :'ch1', 'qc_fail', null);
select pg_temp.check_mode(not contentpilot_private.cv_retry_eligible(:'sel3', :'ch1', true), 'sel3: variant cap 3 reached');

-- C. authority + cv_claim_valid fail-closed ---------------------------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.get_retry_plan(%L,%L,%L)', :'ws', :'hub', :'sel'), '42501', 'a HUB manager cannot read the retry plan (engine only)');
select pg_temp.denied(format('select public.finalize_exhausted_channels(%L,%L,%L,false)', :'ws', :'hub', :'sel'), '42501', 'a HUB manager cannot finalize (engine only)');
reset role;
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_fee","object":"t","value":"5","unit":"eur","polarity":"affirmed","modality":"reported","attributedTo":"o"}'::jsonb) is true, 'extractor-shaped transfer_fee (reported, attributed) valid');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_status","object":"t","stage":"talks","polarity":"affirmed","modality":"rumour"}'::jsonb) is true, 'extractor-shaped transfer_status valid');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"injury_duration","value":"3","unit":"weeks","polarity":"affirmed","modality":"stated"}'::jsonb) is true, 'extractor-shaped injury_duration valid');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_fee","object":"t","value":"5","polarity":"affirmed","modality":"stated"}'::jsonb) is false, 'transfer_fee with missing unit is false, not NULL');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_fee","object":"t","value":"5","unit":null,"polarity":"affirmed","modality":"stated"}'::jsonb) is false, 'JSON-null unit rejected');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"injury_duration","value":3,"unit":"weeks","polarity":"affirmed","modality":"stated"}'::jsonb) is false, 'numeric value (not a string) rejected');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_status","object":null,"stage":"talks","polarity":"affirmed","modality":"stated"}'::jsonb) is false, 'JSON-null object rejected');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_status","object":"t","stage":null,"polarity":"affirmed","modality":"stated"}'::jsonb) is false, 'JSON-null stage rejected');
select pg_temp.check_mode(contentpilot_private.cv_claim_valid('{"subject":"p","predicate":"transfer_status","object":"t","stage":"talks","polarity":"affirmed","modality":"stated","time":false}'::jsonb) is false, 'boolean in a string field rejected');
alter table public.social_channels enable trigger social_channels_enabled_guard;
