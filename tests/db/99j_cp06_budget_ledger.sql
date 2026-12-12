\set ON_ERROR_STOP on
-- CP06 step 4 foundation (prefix c06b): budget ledger, reservation, claim CAS, ambiguity, reconcile, planner freeze. Synthetic only; disposable database only.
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
\set ws 'c0620000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0621'
\set mgr '00000000-0000-0000-0000-0000000c0622'
\set viewer '00000000-0000-0000-0000-0000000c0623'
\set outsider '00000000-0000-0000-0000-0000000c0624'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
reset role;
insert into auth.users (id, email) select u::uuid, 'c06b-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3), (:'outsider', 4)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 budget WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member'), (:'ws', :'outsider', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C06B Hub A', 'c06b-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C06B Hub B', 'c06b-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
-- 12 channels: >10 forces a second chunk
select public.create_channel(:'ws', :'hub_a', 'telegram', 'C' || lpad(n::text, 2, '0'), '-10062000000' || lpad(n::text, 2, '0')) from generate_series(1, 12) n;
select public.store_channel_credential(:'ws', :'hub_a', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hub_a';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hub_a';
select id as c01 from public.social_channels where hub_id = :'hub_a' and name = 'C01' \gset
select id as c11 from public.social_channels where hub_id = :'hub_a' and name = 'C11' \gset
select id as c12 from public.social_channels where hub_id = :'hub_a' and name = 'C12' \gset
select array_agg(id)::text as arr from public.social_channels where hub_id = :'hub_a' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha(case when name = 'C12' then 'kb' else 'ka' end), 'language', 'vi'))::text as pl_all
  from public.social_channels where hub_id = :'hub_a' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha(case when name = 'C12' then 'kb' else 'ka' end), 'language', 'vi'))::text as pl_partial
  from public.social_channels where hub_id = :'hub_a' and name <> 'C12' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha('kz'), 'language', 'vi'))::text as pl_changed
  from public.social_channels where hub_id = :'hub_a' \gset

set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true); reset role;
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06b-story-1', 'event-v4', true, null, 'https://example.test/b', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('b1')) as story \gset
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', 'f_2222222222222222', 'claim_sha256', pg_temp.sha('cb'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
reset role;
-- selection needs the hub On; the budget is still UNSET (config row only, seeded like the planner tests)
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story', :'arr'::uuid[], :'pv', :'ph', 'qc-1', 'req-key-b001') as sel \gset
reset role;
select pg_temp.check_mode((select count(*) = 12 and count(*) filter (where snapshot_id is not null) = 12 from public.cv_selection_channels where selection_id = :'sel'), '12 channels, all resolved');
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub_a', 90);

-- A. planner: frozen initial plan -------------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel', :'pl_partial'), '22023', 'partial initial plan refused (must cover every plannable channel)');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel', :'pl_all'::jsonb, 'initial', 1) = 3, '12 channels, 2 compat keys, K=10 => 10+1 and 1 = 3 batches (>10 chunking)');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel', :'pl_all'::jsonb, 'initial', 1) = 0, 'exact replay plans 0');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%L::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel', :'pl_changed'), 'CP612', 'replay with changed compat_keys CONFLICTS (never a silent skip)');
reset role;
select pg_temp.check_mode((select count(*) = 3 and count(*) filter (where chunk = 1) = 1 from public.cv_generation_batches where selection_id = :'sel'), 'chunk numbering 0/1/0');
select pg_temp.check_mode((select max(jsonb_object_keys_count) = 10 from (select (select count(*) from jsonb_object_keys(output_map)) jsonb_object_keys_count from public.cv_generation_batches where selection_id = :'sel') x), 'no batch exceeds K=10');
select pg_temp.check_mode((select initial_batches = 3 and channels = 12 from public.cv_batch_plans where selection_id = :'sel'), 'B frozen at 3');
select pg_temp.check_mode((select count(*) = 3 and bool_and(status = 'planned') from public.cv_batch_state where batch_id in (select id from public.cv_generation_batches where selection_id = :'sel')), 'every batch has a live state row (planned)');
select id as b_a0 from public.cv_generation_batches where selection_id = :'sel' and output_map ? 'o1' and compat_key = pg_temp.sha('ka') and chunk = 0 \gset
select id as b_a1 from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('ka') and chunk = 1 \gset
select id as b_b from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('kb') \gset
-- chunk membership follows SORTED channel ids (random uuids), so pick the representatives from the batches themselves
select channel_id as c01 from public.cv_batch_channels where batch_id = :'b_a0' limit 1 \gset
select channel_id as c11 from public.cv_batch_channels where batch_id = :'b_a1' limit 1 \gset
select pg_temp.denied('update public.cv_generation_batches set output_map = ''{}''::jsonb', '42501', 'batch mapping stays immutable');
select pg_temp.denied(format('update public.cv_batch_state set status = ''sent'' where batch_id = %L', :'b_a0'), 'CP615', 'illegal transition planned -> sent refused by the guard');
select pg_temp.denied(format('delete from public.cv_batch_state where batch_id = %L', :'b_a0'), 'CP615', 'batch state is not deletable');

-- B. authority + unset budget -----------------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,10000,90)', :'ws', :'hub_a'), '42501', 'engine role cannot set a budget (Owner only)');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a0', pg_temp.sha('r0'), 1000, 100, 1000) ->> 'result') = 'budget_unconfigured', 'unset ledger refuses generation (budget_unconfigured), no default budget');
reset role; set role authenticated;
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,10000,90)', :'ws', :'hub_a'), '42501', 'manager cannot set a budget');
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,%L,1000,100,1000)', :'ws', :'hub_a', :'b_a0', pg_temp.sha('r0')), '42501', 'manager cannot reserve (engine only)');
select pg_temp.denied(format('select public.claim_batch_for_send(%L,%L,%L,gen_random_uuid())', :'ws', :'hub_a', :'b_a0'), '42501', 'manager cannot claim (engine only)');
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,10000,90)', :'ws', :'hub_a'), '42501', 'viewer cannot set a budget');
select pg_temp.check_mode((public.get_budget_status(:'ws', :'hub_a') ->> 'configured') = 'false', 'viewer reads status: not configured');
select pg_temp.as_user(:'outsider');
select pg_temp.denied(format('select public.get_budget_status(%L,%L)', :'ws', :'hub_a'), '42501', 'outsider cannot read budget status');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,0,90)', :'ws', :'hub_a'), '22023', 'limit must be positive');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,10000,501)', :'ws', :'hub_a'), '22023', 'selection_cap above 500 refused');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,10000,90)', :'ws', gen_random_uuid()), 'CP404', 'unknown HUB');
select pg_temp.check_mode(public.set_generation_budget(:'ws', :'hub_a', 10000, 250) = 10000, 'Owner sets the budget (selection_cap 250)');
select pg_temp.check_mode(public.set_generation_budget(:'ws', :'hub_a', 10000, 500) = 10000 and public.set_generation_budget(:'ws', :'hub_a', 10000, 90) = 10000, 'selection_cap 500 and 90 accepted');
select pg_temp.check_mode((public.get_budget_status(:'ws', :'hub_b') ->> 'configured') = 'false', 'HUB B stays unconfigured');
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((public.get_budget_status(:'ws', :'hub_a') ->> 'limit_tokens') = '10000', 'viewer sees the HUB A ledger');
select pg_temp.denied(format('select public.get_budget_status(%L,%L)', :'ws', :'hub_b'), '42501', 'viewer of HUB A cannot read HUB B');
reset role;
select pg_temp.check_mode((select selection_cap = 90 from contentpilot_private.cp06_generation_config where hub_id = :'hub_a'), 'selection_cap stored through the Owner RPC');

-- C. reserve ------------------------------------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,''bad'',1000,100,1000)', :'ws', :'hub_a', :'b_a0'), '22023', 'malformed request hash refused');
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,gen_random_uuid(),%L,1000,100,1000)', :'ws', :'hub_a', pg_temp.sha('r0')), 'CP404', 'unknown batch');
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,%L,1000,100,1000)', :'ws', :'hub_b', :'b_a0', pg_temp.sha('r0')), 'CP601', 'other HUB (Off) refused');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a0', pg_temp.sha('r0'), 1000, 100, 1000) ->> 'reserved_tokens') = '2100', 'reserve = in_bytes + overhead + out_cap = 2100');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a0', pg_temp.sha('r0'), 1000, 100, 1000) ->> 'replayed') = 'true', 'exact retry returns the same reservation (no double reserve)');
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,%L,1000,100,1000)', :'ws', :'hub_a', :'b_a0', pg_temp.sha('other')), 'CP614', 'same batch, different request identity CONFLICTS');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_b', pg_temp.sha('rb'), 8000, 100, 1000) ->> 'result') = 'budget_exhausted', 'over the limit => budget_exhausted, no reservation');
reset role;
select pg_temp.check_mode((select reserved_tokens = 2100 and in_flight = 1 and consumed_tokens = 0 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'ledger: reserved 2100, in_flight 1');
select pg_temp.check_mode((select status = 'planned' from public.cv_batch_state where batch_id = :'b_b'), 'refused batch stays planned');
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_b', pg_temp.sha('rb'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_b reserved');
select pg_temp.check_mode(public.release_unclaimed_reservation(:'ws', :'hub_a', :'b_b'), 'unclaimed reservation released');
select pg_temp.check_mode(not public.release_unclaimed_reservation(:'ws', :'hub_a', :'b_b'), 'release is idempotent');
reset role;
select pg_temp.check_mode((select reserved_tokens = 2100 and in_flight = 1 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'release restored tokens and in-flight slot');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,%L,1000,100,1000)', :'ws', :'hub_a', :'b_b', pg_temp.sha('changed')), 'CP614', 'request identity is write-once even after a release');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_b', pg_temp.sha('rb'), 1000, 100, 1000) ->> 'replayed') = 'false', 'the released batch reserves again with the SAME request');

-- D. claim CAS ----------------------------------------------------------------------------------------------------------------------
select pg_temp.check_mode(not public.claim_batch_for_send(:'ws', :'hub_a', :'b_a1', gen_random_uuid()), 'planned (unreserved) batch cannot be claimed');
select pg_temp.denied(format('select public.claim_batch_for_send(%L,%L,%L,gen_random_uuid())', :'ws', :'hub_b', :'b_a0'), 'CP601', 'claim refused while the HUB is Off');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000001'), 'first claim wins');
select pg_temp.check_mode(not public.claim_batch_for_send(:'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000002'), 'second claimer gets false and must not send');
select pg_temp.check_mode(not public.claim_batch_for_send(:'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000001'), 'even the same token cannot re-claim (no resend)');
select pg_temp.denied(format('select public.release_unclaimed_reservation(%L,%L,%L)', :'ws', :'hub_a', :'b_a0'), 'CP615', 'a claimed reservation can never be released');
select pg_temp.denied(format('select public.record_generation_failure(%L,%L,%L,gen_random_uuid(),''definitive'',0)', :'ws', :'hub_a', :'b_a0'), 'CP616', 'foreign claim token cannot settle (fencing)');
select pg_temp.denied(format('select public.record_generation_failure(%L,%L,%L,%L,''ambiguous'',5)', :'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000001'), '22023', 'ambiguous failure carries no usage');

-- E. definitive failure with overrun => aggregate accounting + freeze ---------------------------------------------------------------
select pg_temp.check_mode(public.record_generation_failure(:'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000001', 'definitive', 5000) = 'failed_definitive', 'definitive failure settles at ACTUAL usage');
select pg_temp.denied(format('select public.record_generation_failure(%L,%L,%L,%L,''definitive'',1)', :'ws', :'hub_a', :'b_a0', 'c0000000-0000-0000-0000-000000000001'), 'CP616', 'a settled batch cannot be settled twice');
reset role;
select pg_temp.check_mode((select consumed_tokens = 5000 and overrun_tokens = 2900 and frozen and reserved_tokens = 2100 and in_flight = 1 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'),
  'consumed = actual 5000; overrun 2900 shown separately; frozen; b_b still reserved');
select pg_temp.check_mode((select count(*) = 10 from public.cv_channel_outcomes o join public.cv_batch_channels bc using (selection_id, channel_id) where bc.batch_id = :'b_a0' and o.outcome = 'incomplete' and o.reason_code = 'call_failed'), 'failure leaves a durable incomplete/call_failed per channel');
select pg_temp.check_mode((select status = 'failed_definitive' from public.cv_batch_state where batch_id = :'b_a0'), 'batch is terminal failed_definitive');
select pg_temp.denied(format('update contentpilot_private.cv_budget_reservations set reserved_tokens = 1 where batch_id = %L', :'b_a0'), 'CP615', 'reservation identity is immutable');
select pg_temp.denied(format('update contentpilot_private.cv_budget_reservations set status = ''reserved'' where batch_id = %L', :'b_a0'), 'CP615', 'settled reservation is terminal');
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a1', pg_temp.sha('r1'), 1000, 100, 1000) ->> 'result') = 'ledger_frozen', 'frozen ledger refuses new reservations');
reset role; set role authenticated;
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.unfreeze_generation_ledger(%L,%L,''note'',true)', :'ws', :'hub_a'), '42501', 'manager cannot unfreeze');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.unfreeze_generation_ledger(%L,%L,''x'',true)', :'ws', :'hub_a'), '22023', 'note required');
select pg_temp.denied(format('select public.unfreeze_generation_ledger(%L,%L,''review done'',false)', :'ws', :'hub_a'), 'CP617', 'unfreeze refused while in-flight unless acknowledged');
select pg_temp.check_mode(public.unfreeze_generation_ledger(:'ws', :'hub_a', 'review done', true), 'Owner unfreezes with acknowledgement');
select pg_temp.denied(format('select public.set_generation_budget(%L,%L,1000,90)', :'ws', :'hub_a'), 'CP613', 'limit cannot drop below consumed + reserved');

-- F. ambiguity, Off semantics, stale detection, reconcile ---------------------------------------------------------------------------
reset role; set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a1', pg_temp.sha('r1'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_a1 reserved after unfreeze');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a1', 'c0000000-0000-0000-0000-0000000000a1'), 'b_a1 claimed');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_b', 'c0000000-0000-0000-0000-0000000000b1'), 'b_b claimed');
reset role; set role authenticated; select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', false);
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.reserve_generation_budget(%L,%L,%L,%L,1000,100,1000)', :'ws', :'hub_a', :'b_a1', pg_temp.sha('r1')), 'CP601', 'Off blocks reserve (class N)');
select pg_temp.check_mode(public.record_generation_failure(:'ws', :'hub_a', :'b_a1', 'c0000000-0000-0000-0000-0000000000a1', 'ambiguous') = 'ambiguous', 'Off still allows recording an ambiguous failure (class S)');
reset role;
select pg_temp.check_mode((select status = 'ambiguous' from public.cv_batch_state where batch_id = :'b_a1')
  and (select ambiguous_tokens = 2100 and ambiguous_count = 1 and reserved_tokens = 4200 and in_flight = 2 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'),
  'ambiguous reservation stays held (reserved + in-flight) and is counted');
select pg_temp.check_mode((select count(*) = 1 from public.cv_channel_outcomes where channel_id = :'c11' and reason_code = 'call_ambiguous'), 'ambiguous channel has a durable call_ambiguous outcome');
-- backdate the claim (fixture only: the guard otherwise forbids it)
alter table public.cv_batch_state disable trigger cv_batch_state_guard;
update public.cv_batch_state set claimed_at = now() - interval '1 hour' where batch_id = :'b_b';
alter table public.cv_batch_state enable trigger cv_batch_state_guard;
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.mark_stale_batches_ambiguous(%L,%L,10)', :'ws', :'hub_a'), '22023', 'threshold below 60s refused');
select pg_temp.check_mode(public.mark_stale_batches_ambiguous(:'ws', :'hub_a', 900) = 1, 'stale sent batch becomes ambiguous (never resent)');
select pg_temp.check_mode(public.mark_stale_batches_ambiguous(:'ws', :'hub_a', 900) = 0, 'stale marking is idempotent');
reset role;
select pg_temp.check_mode((select ambiguous_count = 2 and ambiguous_tokens = 4200 from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'two ambiguous reservations counted');
-- reconcile: Owner only, allowed while Off
select r.id as res_a1 from contentpilot_private.cv_budget_reservations r where batch_id = :'b_a1' \gset
select r.id as res_b from contentpilot_private.cv_budget_reservations r where batch_id = :'b_b' and status = 'ambiguous' \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.reconcile_generation_reservation(%L,%L,%L,''consumed_estimated'',null,null)', :'ws', :'hub_a', :'res_a1'), '42501', 'manager cannot reconcile');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.reconcile_generation_reservation(%L,%L,%L,''released_confirmed_unsent'',null,null)', :'ws', :'hub_a', :'res_b'), '22023', 'released_confirmed_unsent needs an evidence reference');
select pg_temp.denied(format('select public.reconcile_generation_reservation(%L,%L,%L,''consumed_actual'',null,null)', :'ws', :'hub_a', :'res_b'), '22023', 'consumed_actual needs usage');
select pg_temp.denied(format('select public.reconcile_generation_reservation(%L,%L,gen_random_uuid(),''consumed_estimated'',null,null)', :'ws', :'hub_a'), 'CP404', 'unknown reservation');
select pg_temp.check_mode(public.reconcile_generation_reservation(:'ws', :'hub_a', :'res_a1', 'consumed_estimated', null, 'owner-note-1') = 'consumed_estimated', 'ambiguous counted as consumed at the reserved amount (estimated_unknown)');
select pg_temp.check_mode(public.reconcile_generation_reservation(:'ws', :'hub_a', :'res_b', 'released_confirmed_unsent', null, 'provider-log-ref-7') = 'released_confirmed_unsent', 'confirmed unsent released with evidence');
select pg_temp.denied(format('select public.reconcile_generation_reservation(%L,%L,%L,''consumed_estimated'',null,null)', :'ws', :'hub_a', :'res_a1'), 'CP615', 'a reconciled reservation cannot be reconciled again');
reset role;
select pg_temp.check_mode((select consumed_tokens = 7100 and reserved_tokens = 0 and in_flight = 0 and ambiguous_count = 0 and ambiguous_tokens = 0 and overrun_tokens = 2900
  from contentpilot_private.cv_budget_ledgers where hub_id = :'hub_a'), 'ledger after reconcile: consumed 7100, nothing reserved/in-flight/ambiguous, overrun kept separately');
select pg_temp.check_mode((select usage_source = 'estimated_unknown' and actual_tokens = 2100 from contentpilot_private.cv_budget_reservations where id = :'res_a1'), 'unknown usage is recorded as estimated, never zero');
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.cv_audit_log where action = 'reconcile_generation_reservation' and detail ->> 'resolution' = 'released_confirmed_unsent'), 'reconcile audited with evidence');

-- G. attempt 2: membership first, same compat_key, outcome-bound reason, never ambiguous -----------------------------------------------
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true); reset role;
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'c01', 'compat_key', pg_temp.sha('ka'), 'language', 'vi'))) as r_ok \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'c01', 'compat_key', pg_temp.sha('kz'), 'language', 'vi'))) as r_bad \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'c11', 'compat_key', pg_temp.sha('ka'), 'language', 'vi'))) as r_amb \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''regenerate'',2)', :'ws', :'hub_a', :'sel', :'r_ok'), 'CP610', 'regenerate needs a qc_fail outcome (call_failed is a retry, not a regenerate)');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''retry'',2)', :'ws', :'hub_a', :'sel', :'r_bad'), 'CP612', 'attempt 2 with another compat_key CONFLICTS');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''retry'',2)', :'ws', :'hub_a', :'sel', :'r_amb'), 'CP610', 'an ambiguous call is never retried automatically');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel', :r_ok::jsonb, 'retry', 2) = 1, 'definitive failure => one attempt-2 retry batch');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel', :r_ok::jsonb, 'retry', 2) = 0, 'attempt-2 replay is idempotent (membership checked BEFORE eligibility)');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''retry'',2)', :'ws', :'hub_a', :'sel', :'r_bad'), 'CP612', 'attempt-2 replay with a changed compat_key still CONFLICTS');
reset role;
select pg_temp.check_mode((select count(*) = 4 from public.cv_generation_batches where selection_id = :'sel'), '3 initial + 1 retry authorised in total');
select pg_temp.check_mode((select count(*) = 4 from public.cv_batch_state where batch_id in (select id from public.cv_generation_batches where selection_id = :'sel')), 'retry batch has a state row');

-- H. RLS + privileges -----------------------------------------------------------------------------------------------------------------
select pg_temp.check_mode(not has_table_privilege('authenticated', 'contentpilot_private.cv_budget_ledgers', 'select')
  and not has_schema_privilege('authenticated', 'contentpilot_private', 'usage'), 'API roles cannot read ledgers/reservations directly');
select pg_temp.check_mode(not has_function_privilege('authenticated', 'public.reserve_generation_budget(uuid,uuid,uuid,text,integer,integer,integer)', 'execute')
  and not has_function_privilege('service_role', 'public.claim_batch_for_send(uuid,uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.get_budget_status(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.record_generation_failure(uuid,uuid,uuid,uuid,text,bigint)', 'execute'), 'engine RPCs are not executable by API roles');
set role authenticated; select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 4 from public.cv_batch_state), 'HUB viewer reads batch state');
select pg_temp.denied('update public.cv_batch_state set status = ''planned''', '42501', 'no direct write to batch state for API roles');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) = 0 from public.cv_batch_state) and (select count(*) = 0 from public.cv_batch_plans), 'outsider reads no state/plans');
reset role;
alter table public.social_channels enable trigger social_channels_enabled_guard;
