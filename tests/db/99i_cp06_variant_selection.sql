\set ON_ERROR_STOP on
-- CP06 step 2c: create_variant_selection (prefix c06s). Disposable database only. Two-session concurrency lives in tests/db/concurrency/cp06_selection.sh.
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
\set ws 'c0610000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0611'
\set mgr '00000000-0000-0000-0000-0000000c0612'
\set viewer '00000000-0000-0000-0000-0000000c0613'
\set outsider '00000000-0000-0000-0000-0000000c0614'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
reset role;
insert into auth.users (id, email) select u::uuid, 'c06s-' || n || '@example.test'
from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3), (:'outsider', 4)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 selection WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member'), (:'ws', :'outsider', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C06S Hub A', 'c06s-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C06S Hub B', 'c06s-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG1', '-1006100000001') as ch1 \gset
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG2 no credential', '-1006100000002') as ch2 \gset
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG3 disabled', '-1006100000003') as ch3 \gset
select public.create_channel(:'ws', :'hub_a', 'discord', 'DC no profile', '6100000004') as ch4 \gset
select public.create_channel(:'ws', :'hub_b', 'telegram', 'TG B', '-1006100000005') as chb \gset
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.store_channel_credential(:'ws', :'hub_a', :'ch1', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40)));
select public.store_channel_credential(:'ws', :'hub_a', :'ch3', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('B', 40)));
select public.store_channel_credential(:'ws', :'hub_a', :'ch4', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('C', 40)));
reset role;
-- the CP04.1 guard only lets a channel be enabled through the dynamic route; this suite needs enabled channels without a route, so the guard is
-- bypassed for the fixture only (re-enabled at the end of the file).
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id in (:'ch1', :'ch2');

-- A. authorisation first, then Off, then input ---------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  '42501', 'the engine role has no EXECUTE on create_variant_selection (manager-only, no client/engine forging)');
reset role; set role authenticated;
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  '42501', 'viewer cannot create a selection');
select pg_temp.as_user(:'outsider');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  '42501', 'workspace member without HUB grant cannot create a selection (no existence oracle)');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  'CP601', 'default Off: manager call refused (feature_disabled)');
select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''short'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  '22023', 'request key shorter than 8 chars refused');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'pv', :'ph'),
  '22023', 'empty channel list refused');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,gen_random_uuid(),array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'ch1', :'pv', :'ph'),
  'CP404', 'unknown story = not found');

-- B. story + facts through the engine only -------------------------------------------------------------------------------------
reset role; set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06s-unresolved', 'event-v4', false, null, 'https://example.test/u', 'Unresolved', 'Unresolved story', pg_temp.sha('u')) as story_u \gset
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06s-story-1', 'event-v4', true, null, 'https://example.test/a', 'Alpha thang Beta 2-1',
  'Theo bao X, Alpha thang Beta 2-1 hom nay.', pg_temp.sha('r1')) as story \gset
reset role; set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'story_u', :'ch1', :'pv', :'ph'),
  'CP605', 'unresolved story refused (story_unresolved)');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'story', :'ch1', :'pv', :'ph'),
  'CP606', 'story without evidence-backed facts refused (facts_unresolved)');
reset role; set role contentpilot_cp06_engine;
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', 'f_0123456789abcdef', 'claim_sha256', pg_temp.sha('c1'),
    'claim', jsonb_build_object('subject', 'Alpha', 'predicate', 'match_result', 'object', 'Beta', 'value', '2-1', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 20, 'span_sha256', pg_temp.sha('Alpha thang Beta 2-1')))),
  jsonb_build_object('fact_id', 'f_fedcba9876543210', 'claim_sha256', pg_temp.sha('c2'),
    'claim', jsonb_build_object('subject', 'Alpha', 'predicate', 'match_result', 'object', 'Beta', 'value', '3-1', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'reported', 'attributedTo', 'bao X'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 20, 'span_sha256', pg_temp.sha('Alpha thang Beta 2-1'))))));
reset role;

-- C. selection: derived pins, eligibility, retry vs conflict ---------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story', array[:'ch2', :'ch1', :'ch3', :'ch4']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-0001') as sel \gset
select pg_temp.check_mode(public.create_variant_selection(:'ws', :'hub_a', :'story', array[:'ch1', :'ch4', :'ch3', :'ch2']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-0001') = :'sel',
  'same key + same derived set (any input order) = same selection (idempotent retry)');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'story', :'ch1', :'pv', :'ph'),
  'CP602', 'same key + different channel set = request_key_conflict');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L,%L,%L,%L]::uuid[],%L,%L,''qc-2'',''req-key-0001'')', :'ws', :'hub_a', :'story', :'ch1', :'ch2', :'ch3', :'ch4', :'pv', :'ph'),
  'CP602', 'same key + different qc_code_version = request_key_conflict');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0002'')', :'ws', :'hub_a', :'story', :'chb', :'pv', :'ph'),
  'CP404', 'channel of another HUB = not found (composite scope)');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L,%L]::uuid[],%L,%L,''qc-1'',''req-key-0002'')', :'ws', :'hub_a', :'story', :'ch1', :'ch1', :'pv', :'ph'),
  '22023', 'duplicate channel ids are REJECTED (no silent dedup), consistent with the TS DuplicateChannelError');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,''%s'',''qc-1'',''req-key-0002'')', :'ws', :'hub_a', :'story', :'ch1', :'pv', repeat('0', 64)),
  '22023', 'unregistered policy pair refused');
reset role;
-- no downgrade of the mandatory policy: once a newer pair is registered, the older registered pair is refused (rolled back afterwards)
begin;
insert into public.content_policy_versions (policy_version, policy_hash, registered_at) values ('cp05-2099-01-01', repeat('a', 64), now() + interval '1 day');
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0099'')', :'ws', :'hub_a', :'story', :'ch1', :'pv', :'ph'),
  '22023', 'a caller cannot select an older registered policy version than the newest (no downgrade)');
reset role;
rollback;
select pg_temp.check_mode((select count(*) = 1 from public.cv_selection_sources where selection_id = :'sel'), 'latest revision of the story URL pinned (1 source)');
select pg_temp.check_mode((select count(*) = 2 and bool_and(conflict) from public.cv_selection_facts where selection_id = :'sel'),
  'both evidence-backed facts pinned and flagged conflict (same predicate+subject, different value)');
select pg_temp.check_mode((select count(*) = 4 from public.cv_selection_channels where selection_id = :'sel'), 'every requested distinct channel has a durable row');
select pg_temp.check_mode((select snapshot_id is null and eligibility -> 'codes' ? 'profile_unresolvable' from public.cv_selection_channels where selection_id = :'sel' and channel_id = :'ch4'),
  'ch4 (discord, no profile): row without snapshot, code profile_unresolvable (never generated)');
select pg_temp.check_mode((select eligibility -> 'codes' = '[]'::jsonb from public.cv_selection_channels where selection_id = :'sel' and channel_id = :'ch1'), 'ch1 eligible');
select pg_temp.check_mode((select eligibility -> 'codes' = '["credential_inactive"]'::jsonb from public.cv_selection_channels where selection_id = :'sel' and channel_id = :'ch2'), 'ch2 without credential: credential_inactive');
select pg_temp.check_mode((select eligibility -> 'codes' = '["channel_disabled"]'::jsonb from public.cv_selection_channels where selection_id = :'sel' and channel_id = :'ch3'), 'ch3 disabled: channel_disabled');
select pg_temp.check_mode((select count(*) = 3 and count(*) filter (where reason_code = 'channel_ineligible') = 2 and count(*) filter (where reason_code = 'profile_unresolvable') = 1
    from public.cv_channel_outcomes where selection_id = :'sel' and outcome = 'skipped'),
  'ineligible channels get skipped/channel_ineligible, unresolved profile gets skipped/profile_unresolvable; the eligible one has none and no variant is fabricated');
select pg_temp.check_mode((select count(*) = 0 from public.cv_variants where story_id = :'story'), 'selection creates no variant/revision (no fabricated candidate)');
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.cv_audit_log where action = 'create_variant_selection'), 'selection audited');
select snapshot_hash as hash1 from public.cv_selections where id = :'sel' \gset

-- changed eligibility under the same key = conflict; credential/enabled drift is part of the hash
update public.social_channels set enabled = false where id = :'ch1';
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L,%L,%L,%L]::uuid[],%L,%L,''qc-1'',''req-key-0001'')', :'ws', :'hub_a', :'story', :'ch1', :'ch2', :'ch3', :'ch4', :'pv', :'ph'),
  'CP602', 'same key after eligibility drift (ch1 disabled) = request_key_conflict, never silently reused');
select public.create_variant_selection(:'ws', :'hub_a', :'story', array[:'ch1', :'ch2', :'ch3', :'ch4']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-0003') as sel2 \gset
reset role;
update public.social_channels set enabled = true where id = :'ch1';
select pg_temp.check_mode(:'sel2' <> :'sel' and (select snapshot_hash <> :'hash1' from public.cv_selections where id = :'sel2'), 'new key = new selection with a different eligibility hash');
select pg_temp.check_mode((select count(distinct snapshot_id) = 3 from public.cv_selection_channels where selection_id in (:'sel', :'sel2')), 'snapshots reused per ancestry (idempotent CP05 snapshot)');

-- T-PIN: later source revisions / facts do not change a pinned selection
set role contentpilot_cp06_engine;
select cp06_test.append_source_revision(:'ws', :'hub_a', :'story', 'https://example.test/a', 'Alpha thang Beta 2-1', 'Cap nhat moi.', pg_temp.sha('r2'));
reset role;
select pg_temp.check_mode((select snapshot_hash = :'hash1' and (select count(*) = 1 and min(source_revision) = 1 from public.cv_selection_sources where selection_id = :'sel')
                             from public.cv_selections where id = :'sel'), 'T-PIN: a later revision leaves the existing selection (sources, hash) unchanged');
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_variant_selection(%L,%L,%L,array[%L]::uuid[],%L,%L,''qc-1'',''req-key-0004'')', :'ws', :'hub_a', :'story', :'ch1', :'pv', :'ph'),
  'CP606', 'new selection pins the latest revision; it has no evidence-backed fact yet (never reuses stale facts silently)');
select pg_temp.denied('delete from public.cv_selections', '42501', 'API roles cannot delete selections');
-- RLS: viewer reads, outsider does not
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 2 from public.cv_selections), 'HUB viewer can read selections');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) = 0 from public.cv_selections), 'workspace member without HUB grant reads nothing');
reset role;
-- D. generation batch planning (create_generation_batches): contract, caps, language, facts, attempts, scope -------------------------------------
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG5', '-1006100000006') as ch5 \gset
select public.store_channel_credential(:'ws', :'hub_a', :'ch5', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('D', 40)));
reset role;
update public.social_channels set enabled = true where id = :'ch5';
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-c06s-story-2', 'event-v4', true, null, 'https://example.test/g', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('g1')) as story2 \gset
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story2', jsonb_build_array(
  jsonb_build_object('fact_id', 'f_1111111111111111', 'claim_sha256', pg_temp.sha('c3'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
reset role; set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub_a', :'story2', array[:'ch1', :'ch4', :'ch5']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-0010') as sel3 \gset
select public.create_variant_selection(:'ws', :'hub_a', :'story2', array[:'ch1', :'ch5']::uuid[], :'pv', :'ph', 'qc-1', 'req-key-0011') as sel4 \gset
reset role;
select pg_temp.check_mode((select count(*) = 3 and count(*) filter (where snapshot_id is null) = 1 from public.cv_selection_channels where selection_id = :'sel3'), 'sel3: all 3 channels durable, one unresolved');
select pg_temp.check_mode((select count(*) = 1 and not bool_or(conflict) from public.cv_selection_facts where selection_id = :'sel3'), 'story2 has one conflict-free assertable fact');
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'),
  jsonb_build_object('channel_id', :'ch5', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'), jsonb_build_object('channel_id', :'ch4', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'))) as chans \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'compat_key', pg_temp.sha('ck-a'), 'language', 'en'),
  jsonb_build_object('channel_id', :'ch5', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'))) as chans_en \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'))) as chan1 \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'compat_key', 'bad', 'language', 'vi'))) as chan_bad \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'chb', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'))) as chan_b \gset
select format('%L', jsonb_build_array(jsonb_build_object('channel_id', :'ch1', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'),
  jsonb_build_object('channel_id', :'ch1', 'compat_key', pg_temp.sha('ck-a'), 'language', 'vi'))) as chan_dup \gset

-- authority: nobody but the engine role can plan batches
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan1'), '42501', 'a HUB manager cannot plan batches (engine only)');
select pg_temp.denied('insert into public.cv_generation_batches (workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, chunk, reason, output_map) select workspace_id, hub_id, id, story_id, ''telegram'', repeat(''a'', 64), 1, 0, ''initial'', ''{}'' from public.cv_selections limit 1',
  '42501', 'no direct insert into batches for API roles');
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan1'), 'CP608', 'no D-8 selection_cap configured => generation refused');
reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub_a', 2);
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan1'), 'CP609', 'selection larger than selection_cap refused (not truncated)');
reset role;
update contentpilot_private.cp06_generation_config set selection_cap = 90 where hub_id = :'hub_a';
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan_bad'), '22023', 'malformed compat_key refused');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan_dup'), '22023', 'duplicate channel ids refused');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'sel3', :'chan_b'), 'CP404', 'channel outside the selection = not found');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,gen_random_uuid(),%s::jsonb,''initial'',1)', :'ws', :'hub_a', :'chan1'), 'CP404', 'unknown selection = not found');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',2)', :'ws', :'hub_a', :'sel3', :'chan1'), '22023', 'initial must be attempt 1');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''retry'',2)', :'ws', :'hub_a', :'sel3', :'chan1'), 'CP610', 'attempt 2 without a prior attempt / retryable outcome refused');
select pg_temp.denied(format('select public.create_generation_batches(%L,%L,%L,%s::jsonb,''initial'',1)', :'ws', :'hub_b', :'sel3', :'chan1'), 'CP601', 'other HUB (still Off) cannot plan: Off is per HUB');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel3', :chans::jsonb, 'initial', 1) = 1, 'sel3: one batch planned (unresolved ch4 is excluded, never generated)');
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel3', :chans::jsonb, 'initial', 1) = 0, 'replay plans nothing (idempotent)');
reset role;
select pg_temp.check_mode((select count(*) = 1 and bool_and(status = 'planned') from public.cv_generation_batches where selection_id = :'sel3'), 'exactly one planned batch');
select pg_temp.check_mode((select count(*) = 2 and not bool_or(channel_id = :'ch4') from public.cv_batch_channels where selection_id = :'sel3'), 'batch holds ch1+ch5 only');
select pg_temp.check_mode((select output_map = jsonb_build_object('o1', least(:'ch1'::uuid, :'ch5'::uuid)::text, 'o2', greatest(:'ch1'::uuid, :'ch5'::uuid)::text) from public.cv_generation_batches where selection_id = :'sel3'),
  'opaque output ids follow SORTED channel ids, never request/model order');
select pg_temp.denied('update public.cv_generation_batches set status = ''sent''', '42501', 'batches are append-only (no status change before claim exists)');
select pg_temp.denied(format('insert into public.cv_batch_channels (workspace_id, hub_id, batch_id, selection_id, story_id, channel_id, attempt, output_id) select %L, %L, id, selection_id, story_id, %L, 1, ''o9'' from public.cv_generation_batches where selection_id = %L', :'ws', :'hub_b', :'ch4', :'sel3'),
  '23503', 'composite scope: a batch channel row with a foreign HUB id is rejected');
-- language: non-vi => explicit skipped/language_unsupported; the vi sibling is still batched
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel4', :chans_en::jsonb, 'initial', 1) = 1, 'sel4: en channel skipped, vi channel batched');
reset role;
select pg_temp.check_mode((select outcome = 'skipped' and reason_code = 'language_unsupported' from public.cv_channel_outcomes where selection_id = :'sel4' and channel_id = :'ch1'), 'ch1 en => skipped/language_unsupported');
select pg_temp.check_mode((select count(*) = 1 from public.cv_batch_channels where selection_id = :'sel4' and channel_id = :'ch5'), 'ch5 batched');
-- all-conflict selection (story 1): never a generation batch, explicit skipped/facts_unresolved
set role contentpilot_cp06_engine;
select pg_temp.check_mode(public.create_generation_batches(:'ws', :'hub_a', :'sel', :chan1::jsonb, 'initial', 1) = 0, 'all-conflict selection plans no batch');
reset role;
select pg_temp.check_mode((select outcome = 'skipped' and reason_code = 'facts_unresolved' from public.cv_channel_outcomes where selection_id = :'sel' and channel_id = :'ch1' order by seq desc limit 1), 'ch1 => skipped/facts_unresolved');
select pg_temp.check_mode((select count(*) = 0 from public.cv_batch_channels where selection_id = :'sel'), 'no batch rows for the all-conflict selection');
-- RLS reads
set role authenticated; select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 2 from public.cv_generation_batches), 'HUB viewer reads batches');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) = 0 from public.cv_generation_batches) and (select count(*) = 0 from public.cv_batch_channels), 'outsider reads no batches');
reset role;
alter table public.social_channels enable trigger social_channels_enabled_guard;
