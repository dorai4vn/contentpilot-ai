\set ON_ERROR_STOP on
-- IPL: legacy fn11-a3e.1 + new ipl-1.0 evidence, workspace-scoped exact-byte image de-duplication, fail-closed unknowns.

create function pg_temp.check_ipl(ok boolean, message text) returns void language plpgsql as $$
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
\set channel '60000000-0000-4000-8000-000000000080'
\set X 'SVBMLVg='
\set Y 'SVBMLVk='
\set Z 'SVBMLVo='

reset role;
-- Existing legacy evidence (from earlier suites) is untouched by the migration and still valid under the legacy policy.
select pg_temp.check_ipl((select count(*) > 0 from contentpilot_private.sports_image_evidence where policy_version = 'fn11-a3e.1'
  and contentpilot_private.rss_image_ok(post_id, post_version)), 'existing legacy fn11-a3e.1 evidence remains valid after the IPL migration');
select pg_temp.check_ipl(contentpilot_private.image_policy_ok('fn11-a3e.1') and contentpilot_private.image_policy_ok('ipl-1.0')
  and not contentpilot_private.image_policy_ok('ipl-2.0') and not contentpilot_private.image_policy_ok('fn11-old.0') and not contentpilot_private.image_policy_ok('')
  and not contentpilot_private.image_policy_ok('IPL-1.0'), 'only the legacy and the current policy are active; unknown/stale strings fail closed');

set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p1', repeat('b1',32), 8, 'IPL P1', 'Caption', :'X', 'RSS', array[:'channel'::uuid]) as p1 \gset
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p2', repeat('b2',32), 8, 'IPL P2', 'Caption', :'X', 'RSS', array[:'channel'::uuid]) as p2 \gset
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p3', repeat('b3',32), 8, 'IPL P3', 'Caption', :'Y', 'RSS', array[:'channel'::uuid]) as p3 \gset
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p4', repeat('b4',32), 8, 'IPL P4', 'Caption', :'Z', 'RSS', array[:'channel'::uuid]) as p4 \gset
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p5', repeat('b5',32), 8, 'IPL P5', 'Caption', :'Z', 'RSS', array[:'channel'::uuid]) as p5 \gset
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p6', repeat('b6',32), 8, 'IPL P6', 'Caption', :'Z', 'RSS', array[:'channel'::uuid]) as p6 \gset

-- New policy attestation + idempotency
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p1', 1, 'ipl-1.0', pg_temp.dg(:'X')), 'worker attests the first image under ipl-1.0');
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p1', 1, 'ipl-1.0', pg_temp.dg(:'X')), 'same post/version re-attestation (retry) is idempotent');
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p3', 1, 'ipl-1.0', pg_temp.dg(:'Y')), 'a different image attests normally');
-- Exact-byte duplicate on a DIFFERENT post of the same workspace
select pg_temp.check_ipl(not public.attest_sports_image(:'ws', :'p2', 1, 'ipl-1.0', pg_temp.dg(:'X')), 'the same exact bytes on another post are refused (duplicate)');
reset role;
select pg_temp.check_ipl(not exists (select 1 from contentpilot_private.sports_image_evidence where post_id = :'p2'), 'a refused duplicate writes no evidence');
select pg_temp.check_ipl(not contentpilot_private.rss_image_ok(:'p2', 1), 'the duplicate post is not claimable/deliverable (stays in review)');
select pg_temp.check_ipl(exists (select 1 from contentpilot_private.sports_image_skips where post_id = :'p2' and reason_code = 'image_duplicate'), 'a distinct image_duplicate reason is logged');
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_ipl(public.verify_sports_image(:'ws', :'p2', 1, pg_temp.dg(:'X')) = false, 'final-send verification refuses the duplicate even with the right digest');
select pg_temp.check_ipl(public.verify_sports_image(:'ws', :'p1', 1, pg_temp.dg(:'X')), 'final-send verification accepts the holder with the exact digest');
select pg_temp.check_ipl(public.verify_sports_image(:'ws', :'p1', 1, pg_temp.dg(:'Y')) = false, 'final-send verification refuses a different digest (stale bytes)');
select pg_temp.check_ipl(not public.attest_sports_image(:'ws', :'p3', 1, 'ipl-1.0', pg_temp.dg(:'X')), 'stale/mismatched bytes are not attested');

-- Policy handling
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''ipl-2.0'',sha256(''a''::bytea))', :'ws', :'p2'), '22023', 'unknown policy strings are rejected');
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''ipl-1.0'',null)', :'ws', :'p2'), '22023', 'a missing digest is rejected');
-- Legacy holder counts for ipl duplicates, legacy attestations themselves are not de-duplicated (rollback-compatible)
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p4', 1, 'fn11-a3e.1', pg_temp.dg(:'Z')), 'legacy policy attestation still works');
select pg_temp.check_ipl(not public.attest_sports_image(:'ws', :'p5', 1, 'ipl-1.0', pg_temp.dg(:'Z')), 'a legacy-evidence holder blocks an ipl duplicate');
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p6', 1, 'fn11-a3e.1', pg_temp.dg(:'Z')), 'legacy attestation is not de-duplicated (code rollback compatible)');
reset role;
select pg_temp.check_ipl((select recorded_by from contentpilot_private.sports_image_evidence where post_id = :'p1') = :'worker'::uuid, 'evidence records the authorised worker');
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);

-- Authorization is unchanged: only the workspace worker can attest
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''ipl-1.0'',sha256(''a''::bytea))', :'ws', :'p2'), '42501', 'a human owner cannot write ipl evidence');
set role anon;
select pg_temp.denied(format('select public.attest_sports_image(%L,%L,1,''ipl-1.0'',sha256(''a''::bytea))', :'ws', :'p2'), '42501', 'anon cannot attest');

-- Cross-tenant isolation: a holder in ANOTHER workspace never blocks this one.
reset role;
insert into public.content_posts (id, workspace_id, project_id, title, status, last_change_source)
values ('40000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 'Foreign holder', 'draft', 'agent');
insert into contentpilot_private.sports_image_evidence(post_id, post_version, workspace_id, image_sha256, policy_version)
values ('40000000-0000-0000-0000-0000000000a1', 1, '20000000-0000-0000-0000-000000000001', pg_temp.dg('SVBMLVc='), 'ipl-1.0');
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p7', repeat('b7',32), 8, 'IPL P7', 'Caption', 'SVBMLVc=', 'RSS', array[:'channel'::uuid]) as p7 \gset
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p7', 1, 'ipl-1.0', pg_temp.dg('SVBMLVc=')), 'the same bytes held by another workspace do not block this workspace (tenant isolation)');

-- Release: archiving the holder, or holder evidence older than the 30-day retention, frees the bytes. Pending rows do not.
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p8', repeat('b8',32), 8, 'IPL P8', 'Caption', 'SVBMLVc=', 'RSS', array[:'channel'::uuid]) as p8 \gset
select pg_temp.check_ipl(not public.attest_sports_image(:'ws', :'p8', 1, 'ipl-1.0', pg_temp.dg('SVBMLVc=')), 'a pending (unarchived) holder still blocks its duplicate');
reset role;
update contentpilot_private.sports_image_evidence set recorded_at = clock_timestamp() - interval '31 days' where post_id = :'p7';
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p8', 1, 'ipl-1.0', pg_temp.dg('SVBMLVc=')), 'holder evidence older than the retention window no longer blocks');
reset role;
-- Retries after a refused duplicate are allowed once the holder is archived (explicit human release path).
select public.record_sports_news(:'ws', :'project', 'https://ipl.example/p9', repeat('b9',32), 8, 'IPL P9', 'Caption', 'SVBMLVg=', 'RSS', array[:'channel'::uuid]) as p9 \gset
select pg_temp.check_ipl(not public.attest_sports_image(:'ws', :'p9', 1, 'ipl-1.0', pg_temp.dg('SVBMLVg=')), 'p9 duplicates p1 (still live)');
update public.content_posts set archived_at = clock_timestamp() where id = :'p1';
select pg_temp.check_ipl(public.attest_sports_image(:'ws', :'p9', 1, 'ipl-1.0', pg_temp.dg('SVBMLVg=')), 'archiving the holder releases the bytes; a retry then succeeds');
select pg_temp.check_ipl((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'p9' and reason_code = 'image_duplicate'), 'the duplicate skip log stays deduplicated per (post, version, reason)');
-- No backfill / no auto-requeue: the migration created no evidence and no deliveries for posts that had none.
select pg_temp.check_ipl(not exists (select 1 from contentpilot_private.sports_image_evidence e where e.policy_version = 'ipl-1.0' and e.post_id in (:'p2', :'p5')), 'no ipl evidence exists for refused posts');
