\set ON_ERROR_STOP on
-- FN11-B2: database guard for RSS "No Image No Publish" (trusted accepted-image evidence bound to exact bytes + version).

create function pg_temp.check_img(ok boolean, message text) returns void language plpgsql as $$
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

create function pg_temp.dg(b64 text) returns bytea language sql as $$ select sha256(decode(b64,'base64')) $$;

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set outsider '00000000-0000-0000-0000-0000000006c4'
\set channel '60000000-0000-4000-8000-000000000080'

reset role;
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
-- No backfill: an image without evidence is never ok (a hash alone is not enough; evidence is the only trust source).
select pg_temp.check_img((select count(*) = 0 from public.sports_news_items i where i.post_id is not null and i.image_base64 is not null
  and not exists (select 1 from contentpilot_private.sports_image_evidence e where e.post_id = i.post_id) and contentpilot_private.rss_image_ok(i.post_id, 1)), 'an image without evidence is never ok');

set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
-- A: valid stored image, NOT attested (legacy-like) -> approved delivery must not be claimed.
select public.record_sports_news(:'ws', :'project', 'https://img.example/a', repeat('9a',32), 8, 'Tin A', 'Caption A', 'aW1hZ2UtQQ==', 'RSS', array[:'channel'::uuid]) as post_a \gset
-- C: no image at all.
select public.record_sports_news_assessment(:'ws', :'project', 'https://img.example/c', repeat('9c',32), 8, 'Tin C', 'Caption C', null, 'RSS', array[:'channel'::uuid],
  jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) as post_c \gset
-- B: image, attested, then claimed normally.
select public.record_sports_news(:'ws', :'project', 'https://img.example/b', repeat('9b',32), 8, 'Tin B', 'Caption B', 'aW1hZ2UtQg==', 'RSS', array[:'channel'::uuid]) as post_b \gset
select pg_temp.check_img(not public.attest_sports_image(:'ws', :'post_c', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtQw==')), 'a post without image cannot be attested');
select pg_temp.check_img(not public.attest_sports_image(:'ws', :'post_b', 2, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtQg==')), 'a version without stored image cannot be attested');
select pg_temp.check_img(public.attest_sports_image(:'ws', :'post_b', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtQg==')), 'worker attests the stored image (hash computed by the database)');
select pg_temp.check_img(public.attest_sports_image(:'ws', :'post_b', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtQg==')), 'attestation is idempotent');

set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select id as req_a from public.content_publish_requests where post_id = :'post_a' and destination_id = :'channel' \gset
select id as req_b from public.content_publish_requests where post_id = :'post_b' and destination_id = :'channel' \gset
select id as req_c from public.content_publish_requests where post_id = :'post_c' and destination_id = :'channel' \gset
select pg_temp.check_img((select count(*) = 1 from public.approve_publish_request(:'req_a', 1, :'channel')), 'Semi editorial approval of A is unchanged');
select pg_temp.check_img((select count(*) = 1 from public.approve_publish_request(:'req_b', 1, :'channel')), 'Semi editorial approval of B is unchanged');
select pg_temp.check_img((select count(*) = 1 from public.approve_publish_request(:'req_c', 1, :'channel')), 'Semi editorial approval of C is unchanged');

select set_config('request.jwt.claim.sub', :'worker', false);
select count(*) as sending_before from public.publish_deliveries where status = 'sending' \gset
create temp table claimed_semi as select post_id from public.claim_social_deliveries(:'ws', array[:'channel'::uuid]);
select pg_temp.check_img(exists (select 1 from claimed_semi where post_id = :'post_b') and not exists (select 1 from claimed_semi where post_id in (:'post_a', :'post_c')),
  'the post with trusted evidence (B) is claimed; unattested A and imageless C are not');
select pg_temp.check_img((select count(*) = 0 from public.claim_social_deliveries(:'ws', array[:'channel'::uuid])), 'blocked rows stay unclaimed on retries (no stuck claim, no attempt consumed)');
reset role;
select pg_temp.check_img((select count(*) = 2 and bool_and(status = 'queued' and attempt_count = 0) from public.publish_deliveries where post_id in (:'post_a', :'post_c')),
  'blocked legacy rows remain queued, untouched and undeleted');
select pg_temp.check_img((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'post_a' and reason_code = 'image_evidence_missing' and stage = 'queue_claim'),
  'one bounded skip log row per blocked post/version/destination/reason (no duplicate spam over repeated claims)');
select pg_temp.check_img((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'post_c'), 'the imageless post is logged once');

-- Stale hash / stale version: bytes change after attestation, or evidence exists for another version only.
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news(:'ws', :'project', 'https://img.example/d', repeat('9d',32), 8, 'Tin D', 'Caption D', 'aW1hZ2UtRA==', 'RSS', array[:'channel'::uuid]) as post_d \gset
select public.attest_sports_image(:'ws', :'post_d', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtRA==')) as att_d \gset
reset role;
select pg_temp.check_img(contentpilot_private.rss_image_ok(:'post_d', 1), 'attested bytes are ok');
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_d', 2), 'evidence for version 1 never authorises version 2 (stale version)');
update public.sports_news_items set image_base64 = 'b3RoZXItYnl0ZXM=' where post_id = :'post_d';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_d', 1), 'changed bytes invalidate the evidence (hash binding)');
update public.sports_news_items set image_base64 = '***not-base64***' where post_id = :'post_d';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_d', 1), 'undecodable bytes are never ok');
select pg_temp.check_img(contentpilot_private.rss_image_hash(:'post_c', 1) is null, 'no image => no hash');
-- User-writable metadata is not trusted: a "passed" marker in the assessment gives no evidence.
update public.sports_news_items set assessment = coalesce(assessment,'{}'::jsonb) || '{"photo":{"qc":"accept"},"imageQc":[{"decision":"accept"}]}'::jsonb where post_id = :'post_a';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_a', 1), 'assessment/photo metadata claiming ACCEPT is not evidence');
-- Manual (non-RSS) posts are unaffected.
select pg_temp.check_img(contentpilot_private.rss_image_ok((select id from public.content_posts p where not exists (select 1 from public.sports_news_items i where i.post_id = p.id) limit 1), 1),
  'a manual non-RSS post is not subject to the image guard');

-- Auto (persistent): unattested -> no claim, no quota consumed, no stuck claim; attested -> claimed once (idempotent).
select count(*) as deliveries_before from contentpilot_private.sports_auto_publish_deliveries \gset
select (count(*) + 3) as quota from contentpilot_private.sports_auto_publish_deliveries d
  where (d.started_at at time zone 'Asia/Dubai')::date = (clock_timestamp() at time zone 'Asia/Dubai')::date \gset
update contentpilot_private.sports_auto_publish_deliveries set slot = slot + 2000000;
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.check_img(public.set_sports_automation_mode(:'ws', :'project', :'channel', 'auto', :quota) > 0, 'Owner enables Auto for the guard test');
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news_assessment(:'ws', :'project', 'https://img.example/e', repeat('9e',32), 9, 'Tin E', 'Caption E', 'aW1hZ2UtRQ==', 'T', array[:'channel'::uuid],
  jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) as post_e \gset
select public.record_sports_news_assessment(:'ws', :'project', 'https://img.example/f', repeat('9f',32), 9, 'Tin F', 'Caption F', null, 'T', array[:'channel'::uuid],
  jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) as post_f \gset
select pg_temp.check_img((select count(*) = 0 from public.claim_sports_auto_publish(:'ws', :'project', :'channel', :'post_e')), 'Auto: an unattested RSS image is not claimed');
select pg_temp.check_img((select count(*) = 0 from public.claim_sports_auto_publish(:'ws', :'project', :'channel', :'post_f')), 'Auto: an RSS post without image is not claimed');
reset role;
select pg_temp.check_img((select count(*) = :deliveries_before from contentpilot_private.sports_auto_publish_deliveries), 'rejected Auto claims consume no quota and leave no stuck delivery');
select pg_temp.check_img((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'post_e' and stage = 'auto_claim'), 'Auto reject is logged once with a structured reason');
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.attest_sports_image(:'ws', :'post_e', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtRQ==')) as att_e \gset
select pg_temp.check_img((select count(*) = 1 from public.claim_sports_auto_publish(:'ws', :'project', :'channel', :'post_e')), 'Auto: an attested image is claimed');
select pg_temp.check_img((select count(*) = 0 from public.claim_sports_auto_publish(:'ws', :'project', :'channel', :'post_e')), 'Auto: the same post is never claimed twice');

-- Permissions / tenant isolation.
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',sha256(''a''::bytea))', '6c000000-0000-0000-0000-00000000dead', :'post_e'), '42501', 'a worker of one workspace cannot attest for another');
select pg_temp.check_img(not public.attest_sports_image(:'ws', gen_random_uuid(), 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtRQ==')), 'attesting an unknown post is a no-op false');
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,%L,sha256(''a''::bytea))', :'ws', :'post_e', repeat('x', 41)), '22023', 'an arbitrary/oversized policy string is rejected');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',sha256(''a''::bytea))', :'ws', :'post_e'), '42501', 'a human owner (not the worker) cannot write evidence');
select pg_temp.denied(format('select public.record_sports_image_skip(%L,%L,%L,1,%L,''app_gate'',''no_image'')', :'ws', :'project', :'post_e', :'channel'), '42501', 'a human owner cannot write the skip log');
select pg_temp.denied('select count(*) from contentpilot_private.sports_image_evidence', '42501', 'authenticated cannot read the evidence table');
select pg_temp.denied('select count(*) from contentpilot_private.sports_image_skips', '42501', 'authenticated cannot read the skip log');
select pg_temp.denied(format('select contentpilot_private.rss_image_ok(%L,1)', :'post_e'), '42501', 'authenticated cannot call the internal guard');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',sha256(''a''::bytea))', :'ws', :'post_e'), '42501', 'a non-member cannot write evidence');
reset role;
set role anon;
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',sha256(''a''::bytea))', :'ws', :'post_e'), '42501', 'anon cannot attest');
select pg_temp.denied(format('select public.record_sports_image_skip(%L,%L,%L,1,%L,''app_gate'',''no_image'')', :'ws', :'project', :'post_e', :'channel'), '42501', 'anon cannot write the skip log');
reset role;

-- Skip log: bounded codes, deduplicated, no free text.
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_image_skip(:'ws', :'project', :'post_c', 1, :'channel', 'app_gate', 'no_image');
select public.record_sports_image_skip(:'ws', :'project', :'post_c', 1, :'channel', 'app_gate', 'no_image');
select pg_temp.denied(format('select public.record_sports_image_skip(%L,%L,%L,1,%L,''app_gate'',''free text with secrets'')', :'ws', :'project', :'post_c', :'channel'), '23514', 'only structured reason codes are accepted');
select public.record_sports_image_skip(:'ws', :'project', gen_random_uuid(), 1, :'channel', 'app_gate', 'no_image');
reset role;
select pg_temp.check_img((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'post_c' and stage = 'app_gate' and reason_code = 'no_image'), 'repeated app skips store one row');
select pg_temp.check_img((select count(*) = 0 from contentpilot_private.sports_image_skips s where not exists (select 1 from public.sports_news_items i where i.post_id = s.post_id)), 'skip log only references RSS posts');
-- Retention: rows older than 30 days are purged on later logging.
update contentpilot_private.sports_image_skips set created_at = clock_timestamp() - interval '40 days' where post_id = :'post_c';
select contentpilot_private.log_image_skip(:'ws', :'project', :'post_a', 1, :'channel', 'app_gate', 'image_invalid');
select pg_temp.check_img((select count(*) = 0 from contentpilot_private.sports_image_skips where post_id = :'post_c'), 'skip rows older than 30 days are purged');
select pg_temp.check_img((select not exists (select 1 from information_schema.columns where table_schema = 'contentpilot_private' and table_name in ('sports_image_skips','sports_image_evidence')
  and column_name ilike any (array['%image_base64%','%bytes%','%secret%','%token%']))), 'no image bytes or secrets are stored in the new tables');
select pg_temp.check_img((select count(*) = 2 from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'contentpilot_private'
  and c.relname in ('sports_image_skips','sports_image_evidence') and c.relrowsecurity), 'RLS enabled on the new tables');

-- ===== B2a: evidence bound to expected digest, active policy, version/workspace scope =====
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news_assessment(:'ws', :'project', 'https://img.example/g', repeat('c7',32), 9, 'Napoli cầm hòa Juventus bất ngờ', 'Caption G', 'aW1hZ2UtRw==', 'T', array[:'channel'::uuid],
  jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) as post_g \gset
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,%L,sha256(''a''::bytea))', :'ws', :'post_g', 'arbitrary-policy'), '22023', 'arbitrary policy string is rejected');
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-old.0'',sha256(''a''::bytea))', :'ws', :'post_g'), '22023', 'a stale/non-active policy string is rejected');
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',null)', :'ws', :'post_g'), '22023', 'a missing expected digest is rejected');
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''fn11-a3e.1'',''\x00''::bytea)', :'ws', :'post_g'), '22023', 'a wrong-length digest is rejected');
select pg_temp.check_img(not public.attest_sports_image(:'ws', :'post_g', 1, 'fn11-a3e.1', pg_temp.dg('b3RoZXI=')), 'digest of different bytes than stored => no evidence (QC-validated bytes != stored bytes)');
select pg_temp.check_img(not public.attest_sports_image(:'ws', :'post_g', 7, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtRw==')), 'a version that does not exist cannot be attested');
reset role;
select pg_temp.check_img(not exists (select 1 from contentpilot_private.sports_image_evidence where post_id = :'post_g'), 'refused attestations leave no evidence');
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_g', 1), 'post G is still blocked');
-- Bytes swapped before attestation (race): the worker QC-validated bytes A, the stored bytes became B => refused.
update public.sports_news_items set image_base64 = 'c3dhcHBlZA==' where post_id = :'post_g';
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_img(not public.attest_sports_image(:'ws', :'post_g', 1, 'fn11-a3e.1', pg_temp.dg('aW1hZ2UtRw==')), 'bytes swapped after QC are not attested');
select pg_temp.check_img(public.attest_sports_image(:'ws', :'post_g', 1, 'fn11-a3e.1', pg_temp.dg('c3dhcHBlZA==')), 'attestation of the digest that matches the stored bytes succeeds');
select pg_temp.check_img(public.verify_sports_image(:'ws', :'post_g', 1, pg_temp.dg('c3dhcHBlZA==')), 'verify_sports_image: exact attested bytes are verified');
select pg_temp.check_img(not public.verify_sports_image(:'ws', :'post_g', 1, pg_temp.dg('aW1hZ2UtRw==')), 'verify_sports_image: a different digest is refused');
select pg_temp.check_img(not public.verify_sports_image(:'ws', :'post_g', 2, pg_temp.dg('c3dhcHBlZA==')), 'verify_sports_image: evidence does not cover another version');
select pg_temp.check_img(not public.verify_sports_image(:'ws', :'post_g', 1, null), 'verify_sports_image: null digest refused');
select pg_temp.check_img(public.verify_sports_image(:'ws', (select id from public.content_posts p where not exists (select 1 from public.sports_news_items i where i.post_id = p.id) limit 1), 1, null),
  'verify_sports_image: manual non-RSS posts are exempt');
select pg_temp.denied(format('select public.verify_sports_image(%L,%L,1,sha256(''a''::bytea))', '6c000000-0000-0000-0000-00000000dead', :'post_g'), '42501', 'verify is worker-only per workspace');
reset role;
-- Mutation after attestation invalidates evidence at claim time.
update public.sports_news_items set image_base64 = 'bXV0YXRlZA==' where post_id = :'post_g';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_g', 1), 'bytes mutated after attestation => not ok');
-- Policy change: evidence recorded under a different policy string is stale even if the digest matches.
update public.sports_news_items set image_base64 = 'c3dhcHBlZA==' where post_id = :'post_g';
select pg_temp.check_img(contentpilot_private.rss_image_ok(:'post_g', 1), 'restored bytes + current policy => ok again');
update contentpilot_private.sports_image_evidence set policy_version = 'fn11-old.0' where post_id = :'post_g';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_g', 1), 'evidence under a non-active policy is stale');
-- Spoofed metadata: neither assessment.photo nor imageQc nor the image text make bytes ok.
update public.sports_news_items set assessment = coalesce(assessment,'{}'::jsonb) || '{"policyVersion":"fn11-a3e.1","imageSha256":"deadbeef"}'::jsonb where post_id = :'post_a';
select pg_temp.check_img(not contentpilot_private.rss_image_ok(:'post_a', 1), 'spoofed policy/hash metadata is not evidence');

-- Retention: age AND row cap, bounded work per call; backlog > 20 cannot hide newer unsafe rows.
select pg_temp.check_img(has_function_privilege('authenticated', 'contentpilot_private.prune_image_skips(uuid)', 'execute') = false, 'prune is internal only');
insert into contentpilot_private.sports_image_skips(workspace_id, post_id, post_version, stage, reason_code, created_at)
  select :'ws', :'post_a', 1000 + g, 'app_gate', 'no_image', clock_timestamp() - make_interval(mins => g) from generate_series(1, 2150) g;
select contentpilot_private.log_image_skip(:'ws', :'project', :'post_a', 1, :'channel', 'app_gate', 'image_invalid');
select contentpilot_private.prune_image_skips(:'ws');
select contentpilot_private.prune_image_skips(:'ws');
select pg_temp.check_img((select count(*) <= 2001 from contentpilot_private.sports_image_skips where workspace_id = :'ws'), 'per-workspace row cap is enforced incrementally (<= 200 deletions per call)');
