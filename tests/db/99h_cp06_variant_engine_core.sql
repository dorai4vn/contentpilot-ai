\set ON_ERROR_STOP on
-- CP06 step 2: variant engine core schema / RLS / engine role / first RPCs (prefix c06). Disposable database only.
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

\set ws 'c0600000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0601'
\set mgr_a '00000000-0000-0000-0000-0000000c0602'
\set view_a '00000000-0000-0000-0000-0000000c0603'
\set mgr_b '00000000-0000-0000-0000-0000000c0604'
\set none '00000000-0000-0000-0000-0000000c0605'
\set outsider '00000000-0000-0000-0000-0000000c0606'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'

reset role;
insert into auth.users (id, email) select u::uuid, 'c06-' || n || '@example.test'
from (values (:'owner', 1), (:'mgr_a', 2), (:'view_a', 3), (:'mgr_b', 4), (:'none', 5), (:'outsider', 6)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values
  (:'ws', :'mgr_a', 'admin'), (:'ws', :'view_a', 'member'), (:'ws', :'mgr_b', 'admin'), (:'ws', :'none', 'member');

set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C06 Hub A', 'c06-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C06 Hub B', 'c06-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr_a', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'view_a', 'viewer');
select public.grant_hub_member(:'ws', :'hub_b', :'mgr_b', 'manager');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG A1', '-1006000000001') as tg_a1 \gset
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG A2', '-1006000000002') as tg_a2 \gset
select public.create_channel(:'ws', :'hub_a', 'discord', 'DC A', '6000000003') as dc_a \gset
select public.create_channel(:'ws', :'hub_b', 'telegram', 'TG B', '-1006000000004') as tg_b \gset
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_content_profile(:'ws', :'hub_b', 'platform', 'telegram', null, null, 'TG preset B', true);
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg_a1', :'pv', :'ph') as snap_a1 \gset
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg_a2', :'pv', :'ph') as snap_a2 \gset
select public.create_content_profile_snapshot(:'ws', :'hub_b', :'tg_b', :'pv', :'ph') as snap_b \gset

-- A. default Off, Owner-only switch, engine-only RPCs ---------------------------------------------------------------------------
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v4'',true,null,''https://example.test/a'',''Alpha thang Beta 2-1'',''Alpha thang Beta 2-1 hom nay.'',%L)',
  :'ws', :'hub_a', 'key-story-1', pg_temp.sha('x')), 'CP601', 'default Off: no row = Off, new work refused (feature_disabled)');
reset role; set role authenticated;
select pg_temp.as_user(:'mgr_a');
select pg_temp.denied(format('select public.set_cp06_hub_enabled(%L,%L,true)', :'ws', :'hub_a'), '42501', 'HUB manager (Admin) cannot flip the switch (Owner only)');
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v4'',true,null,''https://example.test/a'',''t'',''s'',%L)', :'ws', :'hub_a', 'key-story-1', pg_temp.sha('x')),
  '42501', 'authenticated manager cannot call an engine-only RPC (no EXECUTE)');
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,gen_random_uuid(),''[]'')', :'ws', :'hub_a'), '42501', 'authenticated manager cannot call add_story_facts');
select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
select pg_temp.denied('select count(*) from contentpilot_private.cp06_hub_settings', '42501', 'API roles cannot read the private switch table');
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v4'',true,null,''https://example.test/b'',''t'',''s'',%L)', :'ws', :'hub_b', 'key-story-b', pg_temp.sha('x')),
  'CP601', 'HUB A enabled does not enable HUB B');
reset role;
select pg_temp.check_mode((select count(*) from contentpilot_private.cv_audit_log where action = 'set_cp06_hub_enabled') = 1, 'switch change is audited');

-- B. story / source / facts / evidence ------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-story-1', 'event-v4', true, null, 'https://example.test/a', 'Alpha thang Beta 2-1',
  'Theo bao X, Alpha thang Beta 2-1 hom nay.', pg_temp.sha('r1')) as story \gset
select pg_temp.check_mode(cp06_test.create_canonical_story(:'ws', :'hub_a', 'key-story-1', 'event-v4', true, null, 'https://example.test/a', 'Alpha thang Beta 2-1', 'Theo bao X, Alpha thang Beta 2-1 hom nay.', pg_temp.sha('r1')) = :'story',
  'same story key + same identity + same source is an idempotent retry (same id)');
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v4'',true,null,''https://example.test/a'',''Alpha thang Beta 2-1'',''changed text'',%L)', :'ws', :'hub_a', 'key-story-1', pg_temp.sha('r1')),
  'CP602', 'same story key + same hash but different source text = conflict (not silently accepted)');
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v4'',true,null,''https://example.test/a'',''t'',''s'',%L)', :'ws', :'hub_a', 'key-story-1', pg_temp.sha('r-new')),
  'CP602', 'same story key with a changed source payload = conflict (append goes through append_source_revision)');
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,%L,''event-v5'',true,null,''https://example.test/a'',''t'',''s'',%L)', :'ws', :'hub_a', 'key-story-1', pg_temp.sha('r1')),
  'CP602', 'same story key with a different identity = idempotency conflict, never an overwrite');
select pg_temp.check_mode(cp06_test.append_source_revision(:'ws', :'hub_a', :'story', 'https://example.test/a', 'Alpha thang Beta 2-1', 'Theo bao X, Alpha thang Beta 2-1 hom nay.', pg_temp.sha('r1')) = 1, 'append same (url, sha, text) returns existing revision 1');
select pg_temp.denied(format('select cp06_test.append_source_revision(%L,%L,%L,''https://example.test/a'',''Alpha thang Beta 2-1'',''forged'',%L)', :'ws', :'hub_a', :'story', pg_temp.sha('r1')),
  'CP602', 'append with an existing hash but different text = conflict');
select pg_temp.check_mode(cp06_test.append_source_revision(:'ws', :'hub_a', :'story', 'https://example.test/a', 'Alpha thang Beta 2-1', 'y', pg_temp.sha('r2')) = 2, 'changed content appends immutable revision 2');
select pg_temp.denied(format('select cp06_test.append_source_revision(%L,%L,%L,''https://example.test/a'',''t'',''s'',%L)', :'ws', :'hub_b', :'story', pg_temp.sha('r9')), 'CP601', 'cross-HUB append refused (HUB B Off)');
reset role;
-- the story belongs to HUB A: with HUB B enabled the cross-HUB append is still a not-found (composite ownership)
select set_config('request.jwt.claim.sub', :'owner', false);
set role authenticated; select public.set_cp06_hub_enabled(:'ws', :'hub_b', true); reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.append_source_revision(%L,%L,%L,''https://example.test/a'',''t'',''s'',%L)', :'ws', :'hub_b', :'story', pg_temp.sha('r9')), 'CP404', 'story of HUB A cannot be extended through HUB B');

select jsonb_build_array(jsonb_build_object(
  'fact_id', 'f_0123456789abcdef', 'claim_sha256', pg_temp.sha('claim-1'),
  'claim', jsonb_build_object('subject', 'Alpha', 'predicate', 'match_result', 'object', 'Beta', 'value', '2-1', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'reported', 'attributedTo', 'bao X'),
  'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 20, 'span_sha256', pg_temp.sha(substr('Alpha thang Beta 2-1', 1, 20)))))) as good_facts \gset
select pg_temp.check_mode(cp06_test.add_story_facts(:'ws', :'hub_a', :'story', :'good_facts'::jsonb) = 1, 'fact + evidence stored (span hash verified in the DB)');
select pg_temp.check_mode(cp06_test.add_story_facts(:'ws', :'hub_a', :'story', :'good_facts'::jsonb) = 0, 'same claim again stores nothing new (idempotent, evidence deduplicated)');
select jsonb_set(:'good_facts'::jsonb, '{0,evidence,0,span_sha256}', to_jsonb(pg_temp.sha('forged'))) as forged \gset
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', :'story',
  jsonb_set(jsonb_set(:'forged'::jsonb, '{0,fact_id}', '"f_aaaaaaaaaaaaaaaa"'), '{0,claim_sha256}', to_jsonb(pg_temp.sha('claim-2')))::text), '22023', 'forged span hash is rejected by the DB');
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', :'story',
  jsonb_set(:'good_facts'::jsonb, '{0,claim_sha256}', to_jsonb(pg_temp.sha('other')))::text), 'CP603', 'same fact_id with a different claim = fact_id_collision');
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', :'story',
  jsonb_set(:'good_facts'::jsonb, '{0,claim,value}', '"9-9"')::text), 'CP603', 'same fact_id + hash but different claim JSON = conflict, evidence not silently added');
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', :'story',
  jsonb_set(jsonb_set(jsonb_set(:'good_facts'::jsonb, '{0,fact_id}', '"f_bbbbbbbbbbbbbbbb"'), '{0,claim_sha256}', to_jsonb(pg_temp.sha('claim-3'))),
    '{0,claim}', ((:'good_facts'::jsonb -> 0 -> 'claim') - 'attributedTo'))::text
  ), '23514', 'reported fact without attribution is not storable');
reset role;
-- astral (emoji) source text: DB evidence offsets are Unicode CODE POINTS (TS converts from UTF-16 at the trusted ingestion boundary)
set role contentpilot_cp06_engine;
select cp06_test.append_source_revision(:'ws', :'hub_a', :'story', 'https://example.test/emoji', E'Alpha \U0001F600 thang', 'x', pg_temp.sha('emoji')) as emoji_rev \gset
select cp06_test.add_story_facts(:'ws', :'hub_a', :'story',
  jsonb_set(:'good_facts'::jsonb, '{0,evidence}', jsonb_build_array(
    jsonb_build_object('source_revision', :emoji_rev, 'field', 'title', 'start', 0, 'end', 5, 'span_sha256', pg_temp.sha('Alpha')),
    jsonb_build_object('source_revision', :emoji_rev, 'field', 'title', 'start', 8, 'end', 13, 'span_sha256', pg_temp.sha('thang'))))::jsonb);
reset role;
select pg_temp.check_mode((select count(*) from public.cv_fact_evidence where story_id = :'story'::uuid and source_revision = :emoji_rev) = 2, 'evidence after an astral character is stored by code point (no wholesale rejection)');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', :'story',
  jsonb_set(:'good_facts'::jsonb, '{0,evidence}', jsonb_build_array(
    jsonb_build_object('source_revision', :emoji_rev, 'field', 'title', 'start', 9, 'end', 14, 'span_sha256', pg_temp.sha('thang'))))::text),
  '22023', 'UTF-16 style offsets past the code-point length are refused');
reset role;

-- C. RLS / immutability / no direct write ---------------------------------------------------------------------------------------
set role authenticated;
select pg_temp.as_user(:'view_a');
select pg_temp.check_mode((select count(*) from public.cv_stories) = 1 and (select count(*) from public.cv_facts) = 1 and (select count(*) from public.cv_fact_evidence) = 3, -- 1 ingested + 2 code-point spans over the astral revision
  'HUB viewer reads stories, facts and evidence');
select pg_temp.denied(format('insert into public.cv_stories (workspace_id, hub_id, event_key, identity_version, identity_resolved) values (%L,%L,''k-direct-1'',''event-v4'',true)', :'ws', :'hub_a'),
  '42501', 'no direct INSERT for authenticated (even a HUB viewer)');
select pg_temp.denied('delete from public.cv_stories', '42501', 'no direct DELETE for authenticated');
select pg_temp.as_user(:'mgr_a');
select pg_temp.denied(format('insert into public.cv_facts (workspace_id, hub_id, story_id, fact_id, claim_sha256, predicate, subject, polarity, modality, claim) values (%L,%L,%L,''f_cccccccccccccccc'',%L,''quote'',''x'',''affirmed'',''stated'',''{}'')',
  :'ws', :'hub_a', :'story', pg_temp.sha('d')), '42501', 'a manager cannot insert facts directly (cannot forge evidence)');
select pg_temp.as_user(:'mgr_b');
select pg_temp.check_mode((select count(*) from public.cv_stories) = 0 and (select count(*) from public.cv_source_revisions) = 0, 'same-workspace different-HUB manager reads nothing of HUB A');
select pg_temp.as_user(:'none');
select pg_temp.check_mode((select count(*) from public.cv_stories) = 0, 'member without HUB grant reads nothing');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) from public.cv_stories) = 0, 'outsider reads nothing');
reset role; set role anon;
select pg_temp.denied('select count(*) from public.cv_stories', '42501', 'anon has no table access');
select pg_temp.denied(format('select public.set_cp06_hub_enabled(%L,%L,true)', :'ws', :'hub_a'), '42501', 'anon cannot execute the switch RPC');
reset role; set role service_role;
select pg_temp.denied('select count(*) from public.cv_stories', '42501', 'service_role has no table access (no RLS bypass path)');
select pg_temp.denied(format('select cp06_test.create_canonical_story(%L,%L,''key-sr'',''event-v4'',true,null,''https://example.test/z'',''t'',''s'',%L)', :'ws', :'hub_a', pg_temp.sha('z')),
  '42501', 'service_role cannot execute engine RPCs');
reset role;
select pg_temp.denied('update public.cv_source_revisions set title = ''tampered''', '42501', 'source revisions are immutable (even for the owner role)');
select pg_temp.denied('delete from public.cv_fact_evidence', '42501', 'evidence is immutable');
select pg_temp.denied('truncate public.cv_facts cascade', '42501', 'facts cannot be truncated');
select pg_temp.denied('update contentpilot_private.cv_audit_log set action = ''x''', '42501', 'audit log is append-only');

-- D. selection / channel / variant ownership keys (superuser fixtures exercise the constraints) ------------------------------------
select pg_temp.check_mode(true, 'ownership fixtures follow');
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0600000-0000-0000-0000-0000000000a1', :'ws', :'hub_a', :'story', 'request-key-1', pg_temp.sha('sel1'), :'pv', :'ph', 'qc-1') ;
select pg_temp.denied(format('insert into public.cv_selections (workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version) values (%L,%L,%L,''request-key-1'',%L,%L,%L,''qc-1'')',
  :'ws', :'hub_a', :'story', pg_temp.sha('sel1b'), :'pv', :'ph'), '23505', 'same (story, request_key) = one selection (idempotency key)');
select pg_temp.denied(format('insert into public.cv_selections (workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version) values (%L,%L,%L,''request-key-2'',%L,%L,%L,''qc-1'')',
  :'ws', :'hub_b', :'story', pg_temp.sha('sel2'), :'pv', :'ph'), '23503', 'selection of a story through another HUB = FK violation');
select pg_temp.denied(format('insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id) values (%L,%L,%L,%L,%L,''telegram'',%L)',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', :'tg_a1', :'snap_a2'), '23503', 'channel A1 cannot bind channel A2''s snapshot (same HUB)');
select pg_temp.denied(format('insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id) values (%L,%L,%L,%L,%L,''discord'',%L)',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', :'tg_a1', :'snap_a1'), '23503', 'wrong platform for the channel = FK violation');
select pg_temp.denied(format('insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id) values (%L,%L,%L,%L,%L,''telegram'',%L)',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', :'tg_b', :'snap_b'), '23503', 'channel of another HUB = FK violation');
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', :'tg_a1', 'telegram', :'snap_a1'),
       (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', :'tg_a2', 'telegram', :'snap_a2');
select pg_temp.denied(format('insert into public.cv_selection_facts (workspace_id, hub_id, selection_id, story_id, fact_id) values (%L,%L,%L,%L,''f_0123456789abcdef'')',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story'), '22023', 'a fact needs evidence in a source revision pinned by the selection');
insert into public.cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision) values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', 1);
insert into public.cv_selection_facts (workspace_id, hub_id, selection_id, story_id, fact_id) values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'story', 'f_0123456789abcdef');
select pg_temp.check_mode(true, 'fact pinned once its evidence revision is pinned');

insert into public.cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform)
values ('c0600000-0000-0000-0000-0000000000b1', :'ws', :'hub_a', :'story', :'tg_a1', 'telegram'),
       ('c0600000-0000-0000-0000-0000000000b2', :'ws', :'hub_a', :'story', :'tg_a2', 'telegram');
select pg_temp.denied(format('insert into public.cv_variants (workspace_id, hub_id, story_id, channel_id, platform) values (%L,%L,%L,%L,''telegram'')', :'ws', :'hub_a', :'story', :'tg_a1'),
  '23505', 'one logical variant per (story, channel)');
select pg_temp.denied(format('insert into public.cv_variants (workspace_id, hub_id, story_id, channel_id, platform) values (%L,%L,%L,%L,''telegram'')', :'ws', :'hub_a', :'story', :'tg_b'),
  '23503', 'variant for another HUB''s channel = FK violation');
-- revisions
create function pg_temp.rev(v uuid, ch uuid, snap uuid, r integer, txt text) returns void language plpgsql as $$
begin
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
  values ('c0600000-0000-0000-0000-000000000001', (select s.hub_id from public.cv_variants s where s.id = v), v, r, (select story_id from public.cv_variants where id = v), ch,
          'c0600000-0000-0000-0000-0000000000a1', snap, txt, '[]', encode(sha256(convert_to(txt, 'UTF8')), 'hex'), 'qc-1');
end $$;
select pg_temp.rev('c0600000-0000-0000-0000-0000000000b1', :'tg_a1', :'snap_a1', 1, 'Noi dung 1');
select pg_temp.rev('c0600000-0000-0000-0000-0000000000b1', :'tg_a1', :'snap_a1', 2, 'Noi dung 2');
select pg_temp.rev('c0600000-0000-0000-0000-0000000000b2', :'tg_a2', :'snap_a2', 1, 'Noi dung B');
select pg_temp.denied(format('select pg_temp.rev(%L,%L,%L,3,''x'')', 'c0600000-0000-0000-0000-0000000000b1', :'tg_a2', :'snap_a2'), '23503', 'revision of variant A1 with channel A2''s selection row = FK violation');
select pg_temp.denied(format('select pg_temp.rev(%L,%L,%L,3,''x'')', 'c0600000-0000-0000-0000-0000000000b1', :'tg_a1', :'snap_a2'), '23503', 'revision with another channel''s snapshot = FK violation');
select pg_temp.denied(format('insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version) values (%L,%L,%L,9,%L,%L,%L,%L,''abc'',''[]'',%L,''qc-1'')',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1', :'story', :'tg_a1', 'c0600000-0000-0000-0000-0000000000a1', :'snap_a1', pg_temp.sha('not abc')), '23514', 'content_sha256 must match rendered_text');
select pg_temp.denied('update public.cv_variant_revisions set rendered_text = ''t''', '42501', 'variant revisions are immutable');
insert into public.cv_variant_revision_facts (workspace_id, hub_id, variant_id, revision, selection_id, story_id, fact_id, segment_seq)
values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1', 1, 'c0600000-0000-0000-0000-0000000000a1', :'story', 'f_0123456789abcdef', 0);
select pg_temp.denied(format('insert into public.cv_variant_revision_facts (workspace_id, hub_id, variant_id, revision, selection_id, story_id, fact_id, segment_seq) values (%L,%L,%L,1,%L,%L,''f_ffffffffffffffff'',1)',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1', 'c0600000-0000-0000-0000-0000000000a1', :'story'), '23503', 'a fact not pinned by the selection cannot be linked to a revision');

-- outcomes
insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'tg_a1', :'story', 1, 'skipped', 'no_image');
select pg_temp.denied(format('insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome) values (%L,%L,%L,%L,%L,2,''skipped'')',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'tg_a1', :'story'), '23514', 'a skipped outcome must carry a reason and no fabricated revision');
select pg_temp.denied(format('insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, variant_id, revision) values (%L,%L,%L,%L,%L,2,''candidate'',%L,1)',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'tg_a1', :'story', 'c0600000-0000-0000-0000-0000000000b2'), '23503', 'an outcome cannot point at another channel''s revision');
insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, variant_id, revision)
values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'tg_a1', :'story', 2, 'candidate', 'c0600000-0000-0000-0000-0000000000b1', 1);
select pg_temp.denied(format('insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code) values (%L,%L,%L,%L,%L,1,''skipped'',''no_image'')',
  :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000a1', :'tg_a1', :'story'), '23505', 'outcome seq is unique per (selection, channel): concurrent writers cannot interleave');

-- QC rows carry workspace/hub: they must match the revision's own scope
select pg_temp.denied(format('insert into public.cv_variant_qc_results (workspace_id, hub_id, variant_id, revision, rule_id, result) values (%L,%L,%L,1,''C1'',''pass'')',
  :'ws', :'hub_b', 'c0600000-0000-0000-0000-0000000000b1'), '23503', 'QC row cannot claim another HUB than its revision (RLS leak guard)');
select pg_temp.denied(format('insert into public.cv_variant_qc_results (workspace_id, hub_id, variant_id, revision, rule_id, result) values (%L,%L,%L,1,''C1'',''pass'')',
  'c0600000-0000-0000-0000-0000000000ff', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1'), '23503', 'QC row cannot claim another workspace than its revision');
insert into public.cv_variant_qc_results (workspace_id, hub_id, variant_id, revision, rule_id, result) values (:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1', 1, 'C1', 'pass');
select pg_temp.check_mode(true, 'correctly scoped QC row is accepted');

-- engine role isolation
select pg_temp.check_mode(
  (select not rolcanlogin and not rolsuper and not rolcreaterole and not rolcreatedb and not rolinherit and not rolbypassrls and not rolreplication
     from pg_roles where rolname = 'contentpilot_cp06_engine'), 'engine role is NOLOGIN, non-superuser, no-inherit, no bypassrls');
select pg_temp.check_mode(not exists (select 1 from pg_auth_members m join pg_roles r on r.oid = m.roleid where r.rolname = 'contentpilot_cp06_engine')
  and not exists (select 1 from pg_auth_members m join pg_roles r on r.oid = m.member where r.rolname = 'contentpilot_cp06_engine'),
  'engine role has no membership relation with any role (API roles cannot inherit it)');

-- E. active pointer CAS -----------------------------------------------------------------------------------------------------------
select pg_temp.check_mode(contentpilot_private.cv_set_active_revision('c0600000-0000-0000-0000-0000000000b1', 0, 1) = 1, 'pointer set to revision 1 (seq 0 -> 1)');
select pg_temp.denied(format('select contentpilot_private.cv_set_active_revision(%L, 0, 2)', 'c0600000-0000-0000-0000-0000000000b1'), 'CP604', 'stale writer (expected seq 0) loses the CAS');
select pg_temp.check_mode(contentpilot_private.cv_set_active_revision('c0600000-0000-0000-0000-0000000000b1', 1, 2) = 2, 'second writer with the current seq wins (single active by construction)');
select pg_temp.denied(format('update public.cv_variants set active_revision = 2, pointer_seq = 1 where id = %L', 'c0600000-0000-0000-0000-0000000000b2'), '23503',
  'pointer cannot reference a revision of another variant (composite FK: b2 has no revision 2)');
select pg_temp.denied(format('update public.cv_variants set active_revision = 1 where id = %L', 'c0600000-0000-0000-0000-0000000000b1'), 'CP604', 'direct pointer update without the seq bump is refused');
select pg_temp.denied(format('update public.cv_variants set platform = ''discord'' where id = %L', 'c0600000-0000-0000-0000-0000000000b1'), '42501', 'variant identity columns are immutable');
select pg_temp.denied('delete from public.cv_variants', '42501', 'variants cannot be deleted');

-- F. Off blocks new work but never risk reduction or Owner control ---------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', false);
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.add_story_facts(%L,%L,%L,''[]'')', :'ws', :'hub_a', :'story'), 'CP601', 'Off again: class N refused');
reset role; set role authenticated; select pg_temp.as_user(:'mgr_a');
select pg_temp.check_mode(public.deactivate_variant_revision(:'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1', 2) = 3, 'class X deactivate works while Off (CAS seq 2 -> 3)');
select pg_temp.denied(format('select public.deactivate_variant_revision(%L,%L,%L,2)', :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1'), 'CP604', 'deactivate with a stale seq refused');
select pg_temp.as_user(:'mgr_b');
select pg_temp.denied(format('select public.deactivate_variant_revision(%L,%L,%L,3)', :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1'), '42501', 'manager of HUB B cannot touch HUB A variants');
select pg_temp.as_user(:'view_a');
select pg_temp.denied(format('select public.deactivate_variant_revision(%L,%L,%L,3)', :'ws', :'hub_a', 'c0600000-0000-0000-0000-0000000000b1'), '42501', 'viewer cannot deactivate');
reset role;
select pg_temp.check_mode((select count(*) from contentpilot_private.cv_audit_log) = 3, 'audit log holds exactly the three switch changes');
