\set ON_ERROR_STOP on
-- CP06 step 2D (prefix c06e): record_generation_result settlement, exact replay/conflict, pinned mapping, partial failure, late Off, budget refusal. Synthetic only; disposable DB only.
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
\set ws 'c0690000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0691'
\set mgr '00000000-0000-0000-0000-0000000c0692'
\set viewer '00000000-0000-0000-0000-0000000c0693'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
\set tok_a 'c0000000-0000-0000-0000-0000000d00a1'
\set tok_b 'c0000000-0000-0000-0000-0000000d00b1'
\set tok_c 'c0000000-0000-0000-0000-0000000d00c1'
\set fact 'f_2222222222222222'
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true), ('qc-1', 'meta', false) on conflict do nothing; -- fixture rule set for the synthetic qc-1 version
insert into auth.users (id, email) select u::uuid, 'c06e-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 result WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C06E Hub A', 'c06e-hub-a') as hub_a \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel(:'ws', :'hub_a', 'telegram', 'D' || lpad(n::text, 2, '0'), '-10069000000' || lpad(n::text, 2, '0')) from generate_series(1, 12) n;
select public.store_channel_credential(:'ws', :'hub_a', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hub_a';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hub_a';
select array_agg(id)::text as arr from public.social_channels where hub_id = :'hub_a' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha(case when name = 'D12' then 'kb' else 'ka' end), 'language', 'vi'))::text as pl_all
  from public.social_channels where hub_id = :'hub_a' \gset
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true); reset role;
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06e-story-1', 'event-v4', true, null, 'https://example.test/d', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('d1')) as story \gset
select cp06_test.pin_rights(:'ws', :'hub_a', :'story', 1);
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cd'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
select cp06_test.pin_registry(:'ws', :'hub_a', :'story', 1, 'fx-v1'); -- registry pin is mandatory before inputs can be read
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story', :'arr'::uuid[], :'pv', :'ph', 'qc-1', 'req-key-e001') as sel \gset
reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub_a', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub_a', 20000, 90); reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub_a', :'sel', :'pl_all'::jsonb, 'initial', 1);
reset role;
select id as b_a0 from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('ka') and chunk = 0 \gset
select id as b_a1 from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('ka') and chunk = 1 \gset
select id as b_b from public.cv_generation_batches where selection_id = :'sel' and compat_key = pg_temp.sha('kb') \gset

-- A. two text-passing revisions in b_a0 + replay identity from the ACTUAL payload ----------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a0', pg_temp.sha('r0'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_a0 reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a0', :'tok_a'), 'b_a0 claimed');
reset role;
select output_id as o1 from public.cv_batch_channels where batch_id = :'b_a0' order by output_id limit 1 \gset
select output_id as o2 from public.cv_batch_channels where batch_id = :'b_a0' order by output_id offset 1 limit 1 \gset
select channel_id as ch1 from public.cv_batch_channels where batch_id = :'b_a0' and output_id = :'o1' \gset
select channel_id as ch2 from public.cv_batch_channels where batch_id = :'b_a0' and output_id = :'o2' \gset
-- A0. get_generation_inputs: scoped, claim-gated engine read (pinned map + facts + profile layers); no read of foreign/unclaimed/other-claim work
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.get_generation_inputs(:'ws', :'hub_a', :'b_a0', :'tok_a') -> 'outputs') @> jsonb_build_array(jsonb_build_object('output_id', :'o1', 'channel_id', :'ch1')), 'inputs carry the pinned output map');
select pg_temp.check_mode(jsonb_array_length(public.get_generation_inputs(:'ws', :'hub_a', :'b_a0', :'tok_a') -> 'facts') = 1 and (public.get_generation_inputs(:'ws', :'hub_a', :'b_a0', :'tok_a') -> 'facts' -> 0 ->> 'fact_id') = :'fact', 'inputs carry the selection-pinned facts only');
select pg_temp.check_mode(jsonb_array_length(public.get_generation_inputs(:'ws', :'hub_a', :'b_a0', :'tok_a') -> 'profiles' -> 0 -> 'layers') >= 1, 'inputs carry the pinned CP05 snapshot layers');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', :'b_a0', :'tok_b'), 'CP616', 'wrong claim token cannot read inputs');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', :'b_a1', :'tok_a'), 'CP616', 'unclaimed batch cannot be read');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', gen_random_uuid(), :'tok_a'), 'CP404', 'unknown batch');
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a'), '42501', 'authenticated cannot call the engine read');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('x')), '42501', 'authenticated cannot call the replay lookup');
reset role;
-- A0b. image-completion engine reads (3H): scoped to the selection's own workspace/HUB; engine only; no bytes before an original exists
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.get_image_completion_inputs(:'ws', :'hub_a', :'sel') ->> 'story_id') is not null and jsonb_array_length(public.get_image_completion_inputs(:'ws', :'hub_a', :'sel') -> 'channels') >= 1
  and public.get_image_completion_inputs(:'ws', :'hub_a', :'sel') -> 'asset' = 'null'::jsonb and (public.get_image_completion_inputs(:'ws', :'hub_a', :'sel') -> 'source' ->> 'source_url') like 'http%', 'image completion inputs: pinned source, no asset yet, per-channel latest outcome');
select pg_temp.check_mode((select count(*) = 12 and bool_and(c ->> 'outcome' = 'candidate') from jsonb_array_elements(public.get_image_completion_inputs(:'ws', :'hub_a', :'sel') -> 'channels') c), 'planned channels with no outcome yet are listed as candidate (never omitted)');
select pg_temp.check_mode(jsonb_array_length(public.get_selection_profiles(:'ws', :'hub_a', :'sel')) >= 1, 'selection profiles: pinned CP05 layers');
select pg_temp.denied(format('select public.get_image_completion_inputs(%L,%L,%L)', :'ws', gen_random_uuid(), :'sel'), 'CP404', 'inputs: foreign HUB cannot read the selection');
select pg_temp.denied(format('select public.get_selection_profiles(%L,%L,%L)', :'ws', gen_random_uuid(), :'sel'), 'CP404', 'profiles: foreign HUB cannot read the selection');
select pg_temp.denied(format('select public.get_story_original_blob(%L,%L,gen_random_uuid())', :'ws', :'hub_a'), 'CP404', 'no original => no bytes');
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.get_image_completion_inputs(%L,%L,%L)', :'ws', :'hub_a', :'sel'), '42501', 'authenticated cannot call the engine image reads');
select pg_temp.denied(format('select public.get_story_original_blob(%L,%L,gen_random_uuid())', :'ws', :'hub_a'), '42501', 'authenticated cannot read original bytes');
reset role;
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o1', :'fact', 'Gamma thắng Delta 1-0 trong trận đấu tối qua.') || jsonb_build_object('hashtags', jsonb_build_array('#BóngĐá', '#Gamma')), pg_temp.item(:'o2', :'fact', 'Tối qua Gamma đã hạ Delta với tỷ số 1-0.')))::text as res_a \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o1', :'fact', 'Một nội dung khác hẳn.'), pg_temp.item(:'o2', :'fact', 'Tối qua Gamma đã hạ Delta với tỷ số 1-0.')))::text as res_a2 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-e0'), :'res_a'::jsonb) ->> 'revisions') = '2', 'two revisions persisted');
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-e0'), :'res_a'::jsonb) ->> 'replayed') = 'true', 'exact retry (hash + payload + usage) replays');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,1500,%L,%L::jsonb)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0'), :'res_a2'), 'CP614', 'SAME caller hash but a different payload CONFLICTS (identity is computed in the DB)');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,1501,%L,%L::jsonb)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0'), :'res_a'), 'CP614', 'same hash + payload but different usage CONFLICTS');
select pg_temp.denied(format('select public.record_generation_result(%L,%L,%L,%L,NULL,%L,%L::jsonb)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0'), :'res_a'), 'CP614', 'unknown usage vs actual usage is a different identity');
select pg_temp.check_mode((public.get_generation_inputs(:'ws', :'hub_a', :'b_a0', :'tok_a') ->> 'batch_id') = :'b_a0', 'SETTLED batch stays readable under its own claim token (exact replay needs no new model call)');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', :'b_a0', :'tok_b'), 'CP616', 'settled batch is not readable with another claim token');
-- A0c. get_settled_result: stable replay from the immutable stored row (no QC/profile/inputs involved)
select pg_temp.check_mode((public.get_settled_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-e0')) ->> 'replayed') = 'true' and (public.get_settled_result(:'ws', :'hub_a', :'b_a0', :'tok_a', 1500, pg_temp.sha('resp-e0')) ->> 'revisions') = '2', 'settled replay returns the stored result');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1500,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('other')), 'CP614', 'changed response identity conflicts');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1501,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0')), 'CP614', 'changed usage conflicts');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,NULL,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0')), 'CP614', 'unknown usage vs actual usage conflicts');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1500,%L)', :'ws', :'hub_a', :'b_a0', :'tok_b', pg_temp.sha('resp-e0')), 'CP616', 'other claim token refused');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1500,%L)', :'ws', :'hub_a', gen_random_uuid(), :'tok_a', pg_temp.sha('resp-e0')), 'CP404', 'unknown batch');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,1500,%L)', :'ws', gen_random_uuid(), :'b_a0', :'tok_a', pg_temp.sha('resp-e0')), 'CP404', 'foreign HUB scope refused');
select pg_temp.denied(format('select public.get_settled_result(%L,%L,%L,%L,-1,%L)', :'ws', :'hub_a', :'b_a0', :'tok_a', pg_temp.sha('resp-e0')), '22023', 'invalid usage refused');
reset role;
select pg_temp.check_mode((select count(*) = 1 and bool_and(payload_sha256 ~ '^[0-9a-f]{64}$') from public.cv_batch_results where batch_id = :'b_a0'), 'payload digest stored');
select pg_temp.check_mode((select count(*) = 2 from public.cv_variant_revisions where batch_id = :'b_a0'), 'replay lookups wrote nothing: still one result row, two revisions');

-- A1. QC-approved hashtags are part of the immutable publishable text (rendered_text + SHA-256 once), kept structured, never dropped
select pg_temp.check_mode((select r.hashtags = '["#BóngĐá", "#Gamma"]'::jsonb and r.rendered_text = 'Gamma thắng Delta 1-0 trong trận đấu tối qua.' || E'\n' || '#BóngĐá #Gamma'
    and r.content_sha256 = encode(sha256(convert_to(r.rendered_text, 'UTF8')), 'hex') from public.cv_variant_revisions r where r.batch_id = :'b_a0' and r.output_id = :'o1'), 'hashtags rendered once on the last line; sha covers the final text');
select pg_temp.check_mode((select r.hashtags = '[]'::jsonb and r.rendered_text !~ '#' from public.cv_variant_revisions r where r.batch_id = :'b_a0' and r.output_id = :'o2'), 'no tags => text unchanged, empty structured tags');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', jsonb_build_array('#ok')), :'ws', :'hub_a', :'sel', :'story') is distinct from 'hashtag', 'valid tag is not a hashtag problem');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', jsonb_build_array('no hash')), :'ws', :'hub_a', :'sel', :'story') = 'hashtag', 'malformed tag refused');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', jsonb_build_array('#a b')), :'ws', :'hub_a', :'sel', :'story') = 'hashtag', 'whitespace in tag refused');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', jsonb_build_array(E'#a​b')), :'ws', :'hub_a', :'sel', :'story') = 'hashtag', 'invisible separator in tag refused');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', jsonb_build_array('#Đội', '#đội')), :'ws', :'hub_a', :'sel', :'story') = 'hashtag_duplicate', 'case-insensitive Vietnamese duplicate refused');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', '"#a"'::jsonb), :'ws', :'hub_a', :'sel', :'story') = 'hashtags', 'non-array tags refused');
select pg_temp.check_mode(contentpilot_private.cv_item_problem(pg_temp.item(:'o1', :'fact') || jsonb_build_object('hashtags', (select jsonb_agg('#t' || g) from generate_series(1, 31) g)), :'ws', :'hub_a', :'sel', :'story') = 'hashtags', '31 tags refused');
select pg_temp.denied($q$insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, hashtags, segments, content_sha256, qc_code_version)
  select workspace_id, hub_id, variant_id, 99, story_id, channel_id, selection_id, snapshot_id, 'x', '["#t"]', segments, encode(sha256('x'::bytea), 'hex'), qc_code_version from public.cv_variant_revisions limit 1$q$, '23514', 'tags must be the exact text tail (CHECK)');

-- B. a pinned fact flagged conflicting is not assertable ---------------------------------------------------------------------------
alter table public.cv_selection_facts disable trigger cv_selection_facts_immutable; -- test-only: simulate a conflict-flagged pin
update public.cv_selection_facts set conflict = true where selection_id = :'sel';
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_b', pg_temp.sha('r2'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_b reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_b', :'tok_c'), 'b_b claimed');
reset role;
select output_id as o_c from public.cv_batch_channels where batch_id = :'b_b' limit 1 \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o_c', :'fact')))::text as res_c \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_b', :'tok_c', 900, pg_temp.sha('resp-e2'), :'res_c'::jsonb) ->> 'revisions') = '0', 'item linking a conflicting pinned fact is refused (no revision)');
reset role;
select pg_temp.check_mode((select count(*) = 1 from public.cv_channel_outcomes o join public.cv_batch_channels bc using (selection_id, channel_id) where bc.batch_id = :'b_b' and o.outcome = 'item_invalid'), 'outcome item_invalid for the conflicting link');
update public.cv_selection_facts set conflict = false where selection_id = :'sel';
alter table public.cv_selection_facts enable trigger cv_selection_facts_immutable;

-- C0. readiness: a round is refused while a batch is outstanding / channels are non-terminal; then b_a1 settles with a missing output (incomplete, terminal)
select contentpilot_private.cv_diff_set_hash(:'sel') as h1 \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub_a', :'sel', :'h1'), 'CP620', 'round refused while batches are outstanding / channels non-terminal');
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub_a', :'b_a1', pg_temp.sha('r1'), 1000, 100, 1000) ->> 'result') = 'reserved', 'b_a1 reserved');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub_a', :'sel', :'h1'), 'CP620', 'round refused while a batch is reserved but not yet sent (cv_batch_state status reserved)');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub_a', :'b_a1', :'tok_b'), 'b_a1 claimed');
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub_a', :'b_a1', :'tok_b', 800, pg_temp.sha('resp-e1'), '{"kind":"mapped","items":[]}'::jsonb) ->> 'revisions') = '0', 'b_a1 settled: missing output, no revision');
-- retry-eligible item_invalid/incomplete channels are NOT terminal any more (99p): the engine explicitly stops retrying here, which terminalises them
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,''[]''::jsonb)', :'ws', :'hub_a', :'sel', :'h1'), 'CP620', 'item_invalid/incomplete with retry headroom block the round (no premature differentiation)');
select pg_temp.check_mode(public.finalize_exhausted_channels(:'ws', :'hub_a', :'sel', true) >= 1, 'engine abandons the retry: retryable item_invalid/incomplete become skipped (retry_abandoned, not budget_exhausted)');
reset role;
-- C. differentiation round: stale hash, coverage, image gate, nothing written on refusal -----------------------------------------------
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'pass'), jsonb_build_object('channel_id', :'ch2', 'result', 'fail'))::text as v_ok \gset
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'pass'))::text as v_missing \gset
select jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'result', 'pass'), jsonb_build_object('channel_id', :'ch2', 'result', 'pass'))::text as v_allpass \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,%L::jsonb)', :'ws', :'hub_a', :'sel', pg_temp.sha('not-the-set'), :'v_ok'), 'CP617', 'stale/foreign set hash => stale_round, nothing written');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,%L::jsonb)', :'ws', :'hub_a', :'sel', :'h1', :'v_missing'), '22023', 'verdicts must cover the whole set');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,%L::jsonb)', :'ws', :'hub_a', :'sel', :'h1', :'v_ok'), 'CP618', 'pass without the exact-revision image binding is refused (qc_pass needs a valid image)');
reset role;
select pg_temp.check_mode((select count(*) = 0 from public.cv_differentiation_rounds where selection_id = :'sel') and (select count(*) = 0 from public.cv_channel_outcomes where selection_id = :'sel' and outcome = 'qc_pass'), 'refused round wrote nothing');
-- image: one original per story, one shared derivative, bound to each exact revision
set role contentpilot_cp06_engine;
select (j ->> 'asset_id') as asset1 from (select public.store_and_record_story_image(:'ws', :'hub_a', :'story', 'rss', 'https://img.example.test/e1.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-e1'), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hub_a', :'story', :'asset1', 'telegram_photo', pg_temp.sha('dk-e1'), pg_temp.jpg(800, 600, 'd-e1'));
reset role;
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hub_a', :'var1', 1, :'asset1', 'telegram_photo');
select public.bind_variant_asset(:'ws', :'hub_a', :'var2', 1, :'asset1', 'telegram_photo');
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub_a', :'sel', 1, :'h1', :'v_ok'::jsonb) ->> 'passed') = '1', 'round 1 recorded: 1 pass, 1 fail');
select pg_temp.check_mode((public.record_differentiation_round(:'ws', :'hub_a', :'sel', 1, :'h1', :'v_ok'::jsonb) ->> 'replayed') = 'true', 'exact round replay');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,%L::jsonb)', :'ws', :'hub_a', :'sel', :'h1', :'v_allpass'), 'CP614', 'same round, other verdicts CONFLICTS');
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,3,%L,%L::jsonb)', :'ws', :'hub_a', :'sel', :'h1', :'v_ok'), 'CP617', 'rounds are sequential');
reset role;
select pg_temp.check_mode((select outcome = 'qc_pass' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch1' order by seq desc limit 1)
  and (select outcome = 'qc_fail' and reason_code = 'insufficient_differentiation' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch2' order by seq desc limit 1), 'outcomes: ch1 qc_pass, ch2 qc_fail/insufficient_differentiation');
select pg_temp.denied(format('update public.cv_differentiation_verdicts set result = ''pass'' where selection_id = %L', :'sel'), '42501', 'verdicts immutable');

-- D. activation: pointer only, CAS, current verdict, Off, authority --------------------------------------------------------------------
select pointer_seq as seq1 from public.cv_variants where id = :'var1' \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var1', :'seq1'), '42501', 'engine role cannot activate (manager RPC)');
reset role;
set role authenticated; select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var1', :'seq1'), '42501', 'viewer cannot activate');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var2', 0), 'CP619', 'qc_fail revision cannot be activated');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var1', :seq1 + 5), 'CP604', 'stale pointer CAS');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,2,%L)', :'ws', :'hub_a', :'var1', :'seq1'), 'CP404', 'unknown revision');
select pg_temp.check_mode(public.activate_variant_revision(:'ws', :'hub_a', :'var1', 1, :'seq1') = :seq1 + 1, 'qc_pass + image + current pass verdict => pointer moves (CAS)');
select pg_temp.check_mode(public.activate_variant_revision(:'ws', :'hub_a', :'var1', 1, :seq1 + 1) = :seq1 + 1, 'activating the same revision again is a no-op');
select pg_temp.check_mode(public.deactivate_variant_revision(:'ws', :'hub_a', :'var1', :seq1 + 1) = :seq1 + 2, 'deactivate (always allowed)');
select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', false);
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var1', :seq1 + 2), 'CP601', 'HUB Off blocks activation');
select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
reset role;

-- E. a changed set makes the earlier pass stale: ch2 (qc_fail, no image) drops out of the set via record_no_image => the hash changes ------------------
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.record_no_image(%L,%L,%L,%L)', :'ws', :'hub_a', :'sel', :'ch1'), '42501', 'record_no_image is engine-only (a HUB manager is refused)');
reset role;
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_no_image(%L,%L,%L,%L)', :'ws', :'hub_a', :'sel', :'ch1'), 'CP619', 'a channel with qc_pass + image binding is not a no-image channel');
select pg_temp.denied(format('select public.record_no_image(%L,%L,%L,%L)', :'ws', :'hub_a', :'sel', gen_random_uuid()), 'CP404', 'channel not in the selection');
select pg_temp.denied(format('select public.record_no_image(%L,%L,%L,%L)', :'ws', :'hub_a', :'sel', :'ch2'), 'CP619', 'a revision that already has its image binding is not a no-image channel');
reset role;
select channel_id as chx from public.cv_batch_channels where batch_id = :'b_a0' and output_id not in (:'o1', :'o2') order by output_id limit 1 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_no_image(:'ws', :'hub_a', :'sel', :'chx') ->> 'replayed') = 'false', 'chx (no valid RSS/article image): durable skipped:no_image');
select pg_temp.check_mode((public.record_no_image(:'ws', :'hub_a', :'sel', :'chx') ->> 'replayed') = 'true', 'exact retry replays');
reset role;
select pg_temp.check_mode((select outcome = 'skipped' and reason_code = 'no_image' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'chx' order by seq desc limit 1), 'latest outcome skipped:no_image (nothing handed off)');
select pg_temp.check_mode(contentpilot_private.cv_diff_set_hash(:'sel') = :'h1', 'a no-image channel outside the set does not change the set hash');
-- fixture: ch2 leaves the set (superuser-side outcome, simulates a later skip) => the DB set hash changes
select contentpilot_private.cv_add_outcome(:'ws', :'hub_a', :'sel', :'ch2', :'story', 'skipped', 'budget_exhausted', null, null);
select pg_temp.check_mode(contentpilot_private.cv_diff_set_hash(:'sel') <> :'h1', 'set hash changed');
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'var1', :seq1 + 2), 'CP619', 'earlier pass is NOT reused against a changed set');
select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', false); reset role;
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_no_image(%L,%L,%L,%L)', :'ws', :'hub_a', :'sel', :'ch1'), 'CP601', 'HUB Off blocks record_no_image');
reset role;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub_a', true); reset role;

-- E2. registry pin is checked for EVERY selected revision (a DISTINCT/IN read would hide one unpinned revision among pinned ones)
select channel_id as chm from public.cv_batch_channels where batch_id = :'b_b' limit 1 \gset
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06e-story-2', 'event-v4', true, null, 'https://example.test/m', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('m1')) as story2 \gset
select cp06_test.pin_rights(:'ws', :'hub_a', :'story2', 1);
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story2', jsonb_build_array(
  jsonb_build_object('fact_id', 'f_3333333333333333', 'claim_sha256', pg_temp.sha('cm'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
select cp06_test.pin_registry(:'ws', :'hub_a', :'story2', 1, 'fx-v1'); -- revision 1 pinned
select cp06_test.append_source_revision(:'ws', :'hub_a', :'story2', 'https://example.test/m2', 'Gamma thang Delta 1-0 (cap nhat)', 'Tin ngan hon.', pg_temp.sha('m2')); -- revision 2 deliberately NOT pinned
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story2', array[:'chm']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-e002') as sel2 \gset
reset role;
select jsonb_agg(x)::text as pl_m from (select jsonb_build_object('channel_id', :'chm'::uuid, 'compat_key', pg_temp.sha('ka'), 'language', 'vi') x) q \gset
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub_a', :'sel2', :'pl_m'::jsonb, 'initial', 1);
reset role;
select id as b_m from public.cv_generation_batches where selection_id = :'sel2' \gset
set role contentpilot_cp06_engine;
select public.reserve_generation_budget(:'ws', :'hub_a', :'b_m', pg_temp.sha('rm'), 1000, 100, 1000);
select public.claim_batch_for_send(:'ws', :'hub_a', :'b_m', :'tok_c');
select pg_temp.denied(format('select public.get_generation_inputs(%L,%L,%L,%L)', :'ws', :'hub_a', :'b_m', :'tok_c'), 'CP620', 'one unpinned revision among several selected revisions refuses the inputs (registry_not_pinned)');
reset role;

-- F. QC evidence completeness (cv_item_problem): never raises, never trusts an empty/partial/malformed result list ------------------------------
create temp table qctx as select :'fact'::text as fact, :'ws'::uuid as ws, :'hub_a'::uuid as hub, :'sel'::uuid as sel, :'story'::uuid as story;
create function pg_temp.q(results jsonb, ver text default 'qc-1') returns text language sql as $$
  select contentpilot_private.cv_item_problem(jsonb_build_object('model_id', 'm', 'qc_code_version', ver,
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', 'Gamma thắng Delta 1-0.', 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(c.fact))),
    'qc', jsonb_build_object('outcome', 'qc_text_pass', 'results', results)), c.ws, c.hub, c.sel, c.story) from qctx c $$;
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass"}]') is null, 'complete mandatory coverage is accepted');
select pg_temp.check_mode(pg_temp.q('[]') = 'qc_incomplete', 'EMPTY QC results with qc_text_pass is refused');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"meta","result":"pass"}]') = 'qc_incomplete', 'mandatory rule missing (only an optional rule present) is refused');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass","segment_seq":1}]') = 'qc_segment', 'segment_seq beyond the actual segments is refused');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass"},{"rule_id":"facts","result":"pass"}]') = 'qc_duplicate', 'duplicate row is refused');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass"},{"rule_id":"nope","result":"pass"}]') = 'qc_rule', 'unregistered rule is refused');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass","segment_seq":"x"}]') = 'qc_row', 'malformed segment_seq is refused without raising');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"pass"}]', 'qc-other') = 'qc_version', 'item QC version must equal the selection''s pinned version');
select pg_temp.check_mode(pg_temp.q('[{"rule_id":"facts","result":"fail","reason_code":"c"},{"rule_id":"facts","result":"pass"}]') = 'qc_inconsistent', 'qc_text_pass with a failing row is refused');
select 'CP06 step 2E/2F QC finalization + integration tests passed' as done;
