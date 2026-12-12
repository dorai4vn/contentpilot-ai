\set ON_ERROR_STOP on
-- CP06: trusted source ingestion (ingest_story_source): SQL hash twins, code-point evidence offsets, atomic story+pin+facts (prefix c09). Disposable database only.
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
-- one directed match_result fact whose evidence is the WHOLE field text (offsets in code points, like the TS boundary sends)
create function pg_temp.facts(score text, field_text text, field text default 'title', bad_end integer default null) returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object(
    'claim', jsonb_build_object('subject', 't_a', 'predicate', 'match_result', 'object', 't_b', 'value', score, 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated', 'directed', true),
    'evidence', jsonb_build_array(jsonb_build_object('field', field, 'start', 0, 'end', coalesce(bad_end, char_length(field_text)), 'span_sha256', pg_temp.sha(field_text)))))
$$;
create function pg_temp.ing(ws text, hub text, story text, ekey text, url text, title text, summary text, rss text, facts jsonb) returns jsonb language sql as $$
  select public.ingest_story_source(ws::uuid, hub::uuid, story::uuid, ekey, 'event-v4', true, null, url, title, summary, rss, facts, current_setting('c09.reg')::uuid)
$$;

\set ws 'c0900000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0901'
\set title '😀 Alpha thang Beta 2-1.'
\set title2 '😀 Alpha thang Beta 3-1.'

reset role;
insert into auth.users (id, email) select u::uuid, 'c09-' || n || '@example.test' from (values (:'owner', 1)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 ingest WS', :'owner');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C09 Hub A', 'c09-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C09 Hub B', 'c09-hub-b') as hub_b \gset
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
select public.publish_entity_registry(:'ws', :'hub_a', 'c09-reg', '[{"id":"t_a","kind":"team","aliases":["Alpha"]},{"id":"t_b","kind":"team","aliases":["Beta"]}]'::jsonb, '[]'::jsonb) as reg \gset
select set_config('c09.reg', :'reg', false);

-- SQL twins of the TS canonical hashes (same fixtures as src/lib/variants/ingest.test.ts)
reset role;
select pg_temp.check_mode(contentpilot_private.cv_claim_sha256('{"subject":"t_a","predicate":"match_result","object":"t_b","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated","directed":true}'::jsonb)
  = '381bf5b449e8221be9d40ad385ee92e986fc01158267056db0ef729b15e0a5fe', 'cv_claim_sha256 == TS claimSha256 fixture');
select pg_temp.check_mode(contentpilot_private.cv_source_sha256(E'Đội "A" 😀 thắng\n', E'Tóm tắt\t') = '823a4cd9fe12d6a10def09bb0469c146af86a0b862599e1806f51d7c0c9d2a2a', 'cv_source_sha256 == TS sourceContentSha256 fixture (astral, quote, control chars)');
select pg_temp.check_mode(contentpilot_private.cv_claim_sha256('{"subject":"a","predicate":"match_result","polarity":"affirmed","modality":"stated","extra":"x"}'::jsonb) is null, 'unknown claim key => no hash');
select pg_temp.check_mode(contentpilot_private.cv_claim_sha256('{"subject":1}'::jsonb) is null, 'non-string claim value => no hash');

-- create: story + revision 1 + RSS pin + fact + evidence over an emoji-containing title, atomically
set role contentpilot_cp06_engine;
select pg_temp.ing(:'ws', :'hub_a', null, 'ingest-key-1', 'https://news.example.test/1', :'title', 's', 'https://cdn.example.test/a.jpg', pg_temp.facts('2-1', :'title')) as r1 \gset
select (:'r1'::jsonb ->> 'story_id') as st, (:'r1'::jsonb ->> 'revision') as rev1, (:'r1'::jsonb ->> 'new_facts') as nf1 \gset
reset role;
select pg_temp.check_mode(:'rev1' = '1' and :'nf1' = '1', 'ingest created revision 1 with one fact');
select pg_temp.check_mode((select content_sha256 from public.cv_source_revisions where story_id = :'st'::uuid and revision = 1) = contentpilot_private.cv_source_sha256(:'title', 's'), 'stored source hash was recomputed by the DB');
select pg_temp.check_mode((select f.fact_id from public.cv_facts f where f.story_id = :'st'::uuid) = 'f_' || left(pg_temp.sha(:'st' || '|' || '381bf5b449e8221be9d40ad385ee92e986fc01158267056db0ef729b15e0a5fe'), 16)
  and (select count(*) from public.cv_fact_evidence where story_id = :'st'::uuid and span_end = char_length(:'title')) = 1, 'fact id derived in SQL; emoji evidence stored in code points');
select pg_temp.check_mode((select rss_image_url from public.cv_source_images where story_id = :'st'::uuid and revision = 1) = 'https://cdn.example.test/a.jpg', 'RSS URL pinned in the same transaction');

-- exact retry = same ids, nothing new; changed payload / changed RSS pin conflict (never silent)
set role contentpilot_cp06_engine;
select pg_temp.ing(:'ws', :'hub_a', null, 'ingest-key-1', 'https://news.example.test/1', :'title', 's', 'https://cdn.example.test/a.jpg', pg_temp.facts('2-1', :'title')) as r1b \gset
reset role;
select pg_temp.check_mode((:'r1b'::jsonb ->> 'story_id') = :'st' and (:'r1b'::jsonb ->> 'new_facts') = '0', 'exact retry is idempotent');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,%L,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-1', 'https://news.example.test/1', :'title2', 's', 'https://cdn.example.test/a.jpg', '3-1', :'title2'), 'CP602', 'same event key, changed source => idempotency conflict');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-1', 'https://news.example.test/1', :'title', 's', '2-1', :'title'), 'CP602', 'RSS URL cannot change (url -> null) on retry');

-- forged / invalid evidence and malformed claims reject the WHOLE ingestion: no story is left behind
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-2', 'https://news.example.test/2', :'title', 's',
  replace(pg_temp.facts('2-1', :'title')::text, pg_temp.sha(:'title'), pg_temp.sha('forged'))), '22023', 'forged span hash rejected');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,pg_temp.facts(%L,%L,%L,%s))', :'ws', :'hub_a', 'ingest-key-3', 'https://news.example.test/3', :'title', 's', '2-1', :'title', 'title', 24 /* UTF-16 length: 23 code points + 1 surrogate pair */), '22023', 'UTF-16 length offset on an astral title rejected (DB offsets are code points)');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-4', 'https://news.example.test/4', :'title', 's',
  replace(pg_temp.facts('2-1', :'title')::text, '"unit"', '"bogus": "x", "unit"')), '22023', 'claim with an unknown key rejected (no smuggled fields)');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_stories where event_key in ('ingest-key-2', 'ingest-key-3', 'ingest-key-4')) = 0, 'rejected ingestions leave no story/revision/pin (atomic)');

-- append a revision: evidence is bound to the revision ingested by THIS call
set role contentpilot_cp06_engine;
select pg_temp.ing(:'ws', :'hub_a', :'st', null, 'https://news.example.test/1', :'title2', 's', null, pg_temp.facts('3-1', :'title2')) as r2 \gset
reset role;
select pg_temp.check_mode((:'r2'::jsonb ->> 'revision') = '2' and (select count(*) from public.cv_facts where story_id = :'st'::uuid) = 2
  and (select count(*) from public.cv_fact_evidence where story_id = :'st'::uuid and source_revision = 2) = 1
  and (select rss_image_url from public.cv_source_images where story_id = :'st'::uuid and revision = 2) is null, 'append: revision 2, second fact, evidence on revision 2, own (null) RSS pin');

-- scope / Off / role boundaries
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ing(%L,%L,%L,null,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_b', :'st', 'https://news.example.test/1', :'title', 's', '2-1', :'title'), 'CP601', 'HUB B is Off by default: refused (feature_disabled)');
reset role;
set role authenticated;
select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_b', true);
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ing(%L,%L,%L,null,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_b', :'st', 'https://news.example.test/9', :'title2', 's', '3-1', :'title2'), 'CP404', 'story of HUB A cannot be ingested into by HUB B');
reset role;
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-5', 'https://news.example.test/5', :'title', 's', '2-1', :'title'), '42501', 'authenticated (even the Owner) cannot call the engine-only RPC');
reset role;
set role anon;
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-5', 'https://news.example.test/5', :'title', 's', '2-1', :'title'), '42501', 'anon cannot call the engine-only RPC');
reset role;

-- ===== ingestion gate (migration 20261211270000): bypass closed, replay identity, closed claim shape, finalization =====
-- direct bypass: the engine role cannot call the four legacy writers any more (only ingest_story_source writes source data)
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.create_canonical_story(%L,%L,''k-bypass'',''event-v4'',true,null,''https://x.example.test/a'',''t'',''s'',%L)', :'ws', :'hub_a', pg_temp.sha('x')), '42501', 'engine cannot call create_canonical_story directly');
select pg_temp.denied(format('select public.append_source_revision(%L,%L,%L,''https://x.example.test/a'',''t'',''s'',%L)', :'ws', :'hub_a', :'st', pg_temp.sha('x')), '42501', 'engine cannot call append_source_revision directly');
select pg_temp.denied(format('select public.add_story_facts(%L,%L,%L,''[]'')', :'ws', :'hub_a', :'st'), '42501', 'engine cannot call add_story_facts directly');
select pg_temp.denied(format('select public.pin_source_rss_image(%L,%L,%L,1,null)', :'ws', :'hub_a', :'st'), '42501', 'engine cannot call pin_source_rss_image directly');

-- changed facts/evidence on the SAME finalized revision (same source text + same RSS pin) = conflict, never extra facts
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,%L,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-1', 'https://news.example.test/1', :'title', 's', 'https://cdn.example.test/a.jpg', '9-9', :'title'),
  'CP602', 'same revision, different fact set: conflict (a finalized revision cannot gain facts)');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,%L,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-1', 'https://news.example.test/1', :'title', 's', 'https://cdn.example.test/a.jpg', '[]'),
  'CP602', 'same revision, facts removed: conflict');

-- closed claim shape per predicate: nothing persists
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-6', 'https://news.example.test/6', :'title', 's',
  jsonb_build_array(jsonb_build_object('claim', '{}'::jsonb, 'evidence', pg_temp.facts('2-1', :'title') -> 0 -> 'evidence'))::text), '22023', 'empty claim {} rejected');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-6', 'https://news.example.test/6', :'title', 's',
  replace(pg_temp.facts('2-1', :'title')::text, '"value": "2-1"', '"value": "two"')), '22023', 'match_result with a non-score value rejected');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-6', 'https://news.example.test/6', :'title', 's',
  replace(pg_temp.facts('2-1', :'title')::text, '"stated"', '"certain"')), '22023', 'unknown modality rejected');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,%L::jsonb)', :'ws', :'hub_a', 'ingest-key-6', 'https://news.example.test/6', :'title', 's',
  replace(pg_temp.facts('2-1', :'title')::text, '"predicate": "match_result"', '"predicate": "quote"')), '22023', 'quote without speaker/text rejected');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,null,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-6', 'http://news.example.test/6', :'title', 's', '2-1', :'title'),
  '22023', 'non-https source URL rejected before any write');
select pg_temp.denied(format('select pg_temp.ing(%L,%L,null,%L,%L,%L,%L,%L,pg_temp.facts(%L,%L))', :'ws', :'hub_a', 'ingest-key-6', 'https://news.example.test/6', :'title', 's', 'http://cdn.example.test/a.jpg', '2-1', :'title'),
  '22023', 'non-https RSS URL rejected before any write');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_stories where event_key = 'ingest-key-6') = 0, 'rejected claims/URLs leave nothing behind');

-- finalization: ingested revisions are finalized; a revision created outside ingest_story_source is refused by selection (CP607), even if it has facts
select pg_temp.check_mode((select count(*) from public.cv_ingestions where story_id = :'st'::uuid) = 2, 'both ingested revisions are finalized (immutable rows)');
select pg_temp.denied(format('update public.cv_ingestions set payload_sha256 = %L where story_id = %L', pg_temp.sha('z'), :'st'), '42501', 'finalization rows are immutable');
select public.create_canonical_story(:'ws', :'hub_a', 'ingest-legacy-1', 'event-v4', true, null, 'https://legacy.example.test/1', 't', 's', pg_temp.sha('legacy')) as legacy_story \gset
select pg_temp.denied(format('insert into public.cv_selections (workspace_id, hub_id, story_id, request_key, snapshot_hash, requested_by, policy_version, policy_hash, qc_code_version) values (%L,%L,%L,%L,%L,%L,%L,%L,%L)',
  :'ws', :'hub_a', :'legacy_story', 'req-legacy-0001', pg_temp.sha('h'), :'owner', 'pv', pg_temp.sha('p'), 'qc'), 'CP607', 'selection refuses a story whose revision is not finalized');
