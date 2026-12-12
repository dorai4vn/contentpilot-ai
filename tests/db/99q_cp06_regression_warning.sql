\set ON_ERROR_STOP on
-- CP06 §4.4 (prefix c0b): active differentiation regression warning. Isolated fixture; the only superuser-side step is the regenerate revision 2 (real retry settlement is covered in 99p). Disposable DB only.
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
create function pg_temp.item(oid text, claim text, txt text default 'Gamma thắng Delta 1-0 ở vòng này.', qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', txt, 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', case when qc_outcome = 'qc_fail' then 'fail' else 'pass' end, 'reason_code', null))))
$$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;

\set ws 'c0b00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0b01'
\set mgr '00000000-0000-0000-0000-0000000c0b02'
\set viewer '00000000-0000-0000-0000-0000000c0b03'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
\set tok 'c0000000-0000-0000-0000-0000000b00a1'
\set fact 'f_3333333333333333'
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;
insert into auth.users (id, email) select u::uuid, 'c0b-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 regression WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C0B Hub', 'c0b-hub') as hub \gset
select public.grant_hub_member(:'ws', :'hub', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub', :'viewer', 'viewer');
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel(:'ws', :'hub', 'telegram', 'W1', '-1006300000001');
select public.create_channel(:'ws', :'hub', 'telegram', 'W2', '-1006300000002');
select public.store_channel_credential(:'ws', :'hub', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hub';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hub';
select array_agg(id order by name)::text as arr from public.social_channels where hub_id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha('kw'), 'language', 'vi'))::text as pl from public.social_channels where hub_id = :'hub' \gset
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub', true); reset role;
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', 'key-c0b-story-1', 'event-v4', true, null, 'https://example.test/w', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('w1')) as story \gset
select cp06_test.pin_rights(:'ws', :'hub', :'story', 1);
select cp06_test.add_story_facts(:'ws', :'hub', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cw'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub', :'story', :'arr'::uuid[], :'pv', :'ph', 'qc-1', 'req-key-c0b1') as sel \gset
reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub', 20000, 90); reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub', :'sel', :'pl'::jsonb, 'initial', 1);
reset role;
select id as b0 from public.cv_generation_batches where selection_id = :'sel' and chunk = 0 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub', :'b0', pg_temp.sha('rw'), 1000, 100, 1000) ->> 'result') = 'reserved', 'batch reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub', :'b0', :'tok'), 'batch claimed');
reset role;
select output_id as o1 from public.cv_batch_channels where batch_id = :'b0' and channel_id = :'ch1' \gset
select output_id as o2 from public.cv_batch_channels where batch_id = :'b0' and channel_id = :'ch2' \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o1', :'fact', 'Gamma thắng Delta 1-0 trong trận đấu tối qua.'), pg_temp.item(:'o2', :'fact', 'Tối qua Gamma đã hạ Delta với tỷ số 1-0.')))::text as res \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub', :'b0', :'tok', 1500, pg_temp.sha('resp-w'), :'res'::jsonb) ->> 'revisions') = '2', 'two text-passing revisions via the real settlement RPC');
select (j ->> 'asset_id') as asset1 from (select public.store_and_record_story_image(:'ws', :'hub', :'story', 'rss', 'https://img.example.test/w1.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-w1'), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hub', :'story', :'asset1', 'telegram_photo', pg_temp.sha('dk-w1'), pg_temp.jpg(800, 600, 'd-w1'));
reset role;
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hub', :'var1', 1, :'asset1', 'telegram_photo');
select public.bind_variant_asset(:'ws', :'hub', :'var2', 1, :'asset1', 'telegram_photo');
reset role;
-- round 1: both pass -> nothing active yet, nothing to warn about
select contentpilot_private.cv_diff_set_hash(:'sel') as h1 \gset
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'pass'), jsonb_build_object('channel_id', :'ch2', 'result', 'pass'))::text as v1 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub', :'sel', 1, :'h1', :'v1'::jsonb) ->> 'passed') = '2', 'round 1: both pass');
reset role;
select pg_temp.check_mode((select count(*) = 0 from public.cv_regression_warnings), 'passing round (nothing active) writes no warning');
-- the manager activates ch1 only
select pointer_seq as seq1 from public.cv_variants where id = :'var1' \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select public.activate_variant_revision(:'ws', :'hub', :'var1', 1, :'seq1');
reset role;
select pointer_seq as seq1 from public.cv_variants where id = :'var1' \gset
-- ch2 regenerates -> revision 2 (isolated-fixture simulation of the retry settlement, see 99p for the real path), text-pass, bound image
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, generation_attempt, rendered_text, segments, content_sha256, qc_code_version)
  select workspace_id, hub_id, variant_id, 2, story_id, channel_id, selection_id, snapshot_id, 2, 'Bản viết lại khác hẳn.', segments, pg_temp.sha('Bản viết lại khác hẳn.'), qc_code_version
    from public.cv_variant_revisions where variant_id = :'var2' and revision = 1;
select contentpilot_private.cv_add_outcome(:'ws', :'hub', :'sel', :'ch2', :'story', 'qc_text_pass', null, :'var2', 2);
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hub', :'var2', 2, :'asset1', 'telegram_photo');
reset role;
select contentpilot_private.cv_diff_set_hash(:'sel') as h2 \gset
select pg_temp.check_mode(:'h2' <> :'h1', 'the sibling regeneration changed the set hash (new input set)');
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'fail'), jsonb_build_object('channel_id', :'ch2', 'result', 'pass'))::text as v2 \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,2,%L,%L::jsonb)', :'ws', :'hub', :'sel', :'h1', :'v2'), 'CP617', 'stale round (old set hash) fails');
reset role;
select pg_temp.check_mode((select count(*) = 0 from public.cv_regression_warnings), 'stale round wrote no warning');
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub', :'sel', 2, :'h2', :'v2'::jsonb) ->> 'failed') = '1', 'round 2: active ch1 now fails, ch2 passes');
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub', :'sel', 2, :'h2', :'v2'::jsonb) ->> 'replayed') = 'true', 'exact round replay');
reset role;
select pg_temp.check_mode((select count(*) = 1 and bool_and(channel_id = :'ch1'::uuid and variant_id = :'var1'::uuid and revision = 1 and round = 2 and input_set_hash = :'h2' and warning = 'differentiation_regression')
  from public.cv_regression_warnings), 'exactly one warning, tied to the ACTIVE ch1 revision 1, round 2 and the new input hash (replay added none; passing ch2 not warned)');
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.cv_audit_log where action = 'differentiation_regression' and hub_id = :'hub'), 'one audit row');
select pg_temp.check_mode((select active_revision = 1 and pointer_seq = :seq1 from public.cv_variants where id = :'var1'), 'active pointer unchanged (warning only, no auto-deactivate)');
-- round 3: both fail; ch1 is still active -> a NEW warning for round 3; ch2 (never active) -> none
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'fail'), jsonb_build_object('channel_id', :'ch2', 'result', 'fail'))::text as v3 \gset
select contentpilot_private.cv_diff_set_hash(:'sel') as h3 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub', :'sel', 3, :'h3', :'v3'::jsonb) ->> 'failed') = '2', 'round 3: both fail');
reset role;
select pg_temp.check_mode((select count(*) = 2 from public.cv_regression_warnings) and (select count(*) = 0 from public.cv_regression_warnings where channel_id = :'ch2'), 'fail of a non-active revision does not warn; the active one warns again for the new round');

-- read contract / roles / immutability
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.check_mode((select count(*) = 2 from public.cv_regression_warnings), 'HUB manager reads the warnings (RLS select)');
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 0 from public.cv_regression_warnings), 'HUB viewer sees none');
select pg_temp.denied('insert into public.cv_regression_warnings select * from public.cv_regression_warnings limit 1', '42501', 'authenticated cannot write warnings');
reset role;
set role anon;
select pg_temp.denied('select count(*) from public.cv_regression_warnings', '42501', 'anon cannot read');
reset role;
set role contentpilot_cp06_engine;
select pg_temp.denied('select count(*) from public.cv_regression_warnings', '42501', 'engine role has no direct table access');
reset role;
select pg_temp.denied('update public.cv_regression_warnings set round = 9', '42501', 'warnings immutable');
select pg_temp.denied('delete from public.cv_regression_warnings', '42501', 'warnings not deletable');
select 'CP06 §4.4 regression warning tests passed' as done;
