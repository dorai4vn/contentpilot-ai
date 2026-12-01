\set ON_ERROR_STOP on
-- FN12-R2.1: read-only image-gate status of publish requests (get_publish_request_image_gates).

create function pg_temp.check_gate(ok boolean, message text) returns void language plpgsql as $$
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
-- Gate of one request as "gate:reason" for exactly the (request, version, destination) it really has.
create function pg_temp.gate_of(p_ws uuid, p_req uuid) returns text language sql as $$
  select g.gate || ':' || coalesce(g.reason, '')
  from public.content_publish_requests r,
       lateral public.get_publish_request_image_gates(p_ws, jsonb_build_array(jsonb_build_object(
         'request_id', r.id, 'post_version', r.post_version, 'destination_id', r.destination_id))) g
  where r.id = p_req
$$;

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set outsider '00000000-0000-0000-0000-0000000006c4'
\set channel '60000000-0000-4000-8000-000000000080'
\set foreign_ws '20000000-0000-0000-0000-000000000001'

reset role;
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.record_sports_news(:'ws', :'project', 'https://gate.example/ipl', md5('gate1') || md5('gateb1'), 8, 'Gate IPL', 'C', 'R0lQTA==', 'RSS', array[:'channel'::uuid]) as g_ipl \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/legacy', md5('gate2') || md5('gateb2'), 8, 'Gate legacy', 'C', 'R0xFRw==', 'RSS', array[:'channel'::uuid]) as g_legacy \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/dup', md5('gate3') || md5('gateb3'), 8, 'Gate dup', 'C', 'R0lQTA==', 'RSS', array[:'channel'::uuid]) as g_dup \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/none', md5('gate4') || md5('gateb4'), 8, 'Gate unattested', 'C', 'Tk9ORQ==', 'RSS', array[:'channel'::uuid]) as g_none \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/stale', md5('gate5') || md5('gateb5'), 8, 'Gate stale', 'C', 'U1RBTEU=', 'RSS', array[:'channel'::uuid]) as g_stale \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/bad', md5('gate6') || md5('gateb6'), 8, 'Gate invalid', 'C', 'QkFELUlNRw==', 'RSS', array[:'channel'::uuid]) as g_bad \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/mism', md5('gate7') || md5('gateb7'), 8, 'Gate mismatch', 'C', 'TUlTTQ==', 'RSS', array[:'channel'::uuid]) as g_mism \gset
select public.record_sports_news_assessment(:'ws', :'project', 'https://gate.example/noimg', md5('gate8') || md5('gateb8'), 8, 'Gate no image', 'C', null, 'RSS', array[:'channel'::uuid],
  jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) as g_noimg \gset
select public.record_sports_news(:'ws', :'project', 'https://gate.example/rel', md5('gate9') || md5('gateb9'), 8, 'Gate released', 'C', 'R0lQTA==', 'RSS', array[:'channel'::uuid]) as g_rel \gset

select pg_temp.check_gate(public.attest_sports_image(:'ws', :'g_ipl', 1, 'ipl-1.0', pg_temp.dg('R0lQTA==')), 'ipl holder attested');
select pg_temp.check_gate(public.attest_sports_image(:'ws', :'g_legacy', 1, 'fn11-a3e.1', pg_temp.dg('R0xFRw==')), 'legacy evidence attested');
select pg_temp.check_gate(not public.attest_sports_image(:'ws', :'g_dup', 1, 'ipl-1.0', pg_temp.dg('R0lQTA==')), 'duplicate refused (logs image_duplicate)');
select pg_temp.check_gate(not public.attest_sports_image(:'ws', :'g_rel', 1, 'ipl-1.0', pg_temp.dg('R0lQTA==')), 'second duplicate refused');

reset role;
-- Stale policy evidence, evidence for other bytes, undecodable stored bytes (set up directly as the table owner).
insert into contentpilot_private.sports_image_evidence(post_id, post_version, workspace_id, image_sha256, policy_version)
values (:'g_stale', 1, :'ws', pg_temp.dg('U1RBTEU='), 'fn11-old.0'),
       (:'g_mism', 1, :'ws', pg_temp.dg('b3RoZXI='), 'ipl-1.0');
update public.sports_news_items set image_base64 = '@@not-base64@@' where post_id = :'g_bad';
-- A released duplicate: holder archived, a retry attests, but the OLD image_duplicate skip row is still there.
update public.content_posts set archived_at = clock_timestamp() where id = :'g_ipl';
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_gate(public.attest_sports_image(:'ws', :'g_rel', 1, 'ipl-1.0', pg_temp.dg('R0lQTA==')), 'retry attests once the holder is archived');
reset role;
select pg_temp.check_gate((select count(*) = 1 from contentpilot_private.sports_image_skips where post_id = :'g_rel' and reason_code = 'image_duplicate'), 'the stale duplicate skip row still exists');
update public.content_posts set archived_at = null where id = :'g_ipl';

set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select id as r_ipl from public.content_publish_requests where post_id = :'g_ipl' and destination_id = :'channel' \gset
select id as r_legacy from public.content_publish_requests where post_id = :'g_legacy' and destination_id = :'channel' \gset
select id as r_dup from public.content_publish_requests where post_id = :'g_dup' and destination_id = :'channel' \gset
select id as r_none from public.content_publish_requests where post_id = :'g_none' and destination_id = :'channel' \gset
select id as r_stale from public.content_publish_requests where post_id = :'g_stale' and destination_id = :'channel' \gset
select id as r_bad from public.content_publish_requests where post_id = :'g_bad' and destination_id = :'channel' \gset
select id as r_mism from public.content_publish_requests where post_id = :'g_mism' and destination_id = :'channel' \gset
select id as r_noimg from public.content_publish_requests where post_id = :'g_noimg' and destination_id = :'channel' \gset
select id as r_rel from public.content_publish_requests where post_id = :'g_rel' and destination_id = :'channel' \gset

select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_ipl') = 'ok:', 'valid ipl-1.0 evidence -> ok');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_legacy') = 'ok:', 'valid legacy fn11-a3e.1 evidence -> ok');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_dup') = 'blocked:image_duplicate', 'duplicate with a stored image -> blocked image_duplicate');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_rel') = 'ok:', 'valid evidence wins over an old image_duplicate skip row');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_none') = 'blocked:evidence_missing', 'stored image without evidence -> blocked evidence_missing');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_stale') = 'blocked:evidence_stale', 'evidence under a stale policy -> blocked evidence_stale');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_mism') = 'blocked:evidence_stale', 'evidence for other bytes -> blocked evidence_stale');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_bad') = 'blocked:image_invalid', 'undecodable stored bytes -> blocked image_invalid');
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_noimg') = 'blocked:no_image', 'no stored image -> blocked no_image');

-- Output shape: only request_id, gate, reason.
select pg_temp.check_gate((select proargnames = array['p_workspace_id','p_items','request_id','gate','reason']
  from pg_proc where proname = 'get_publish_request_image_gates'), 'the function returns only request_id, gate, reason');

-- Mismatched IDs are omitted (caller fails closed): wrong version, wrong destination, unknown request, duplicate ids.
select pg_temp.check_gate((select count(*) = 0 from public.get_publish_request_image_gates(:'ws',
  jsonb_build_array(jsonb_build_object('request_id', :'r_ipl', 'post_version', 2, 'destination_id', :'channel')))), 'wrong version -> omitted');
select pg_temp.check_gate((select count(*) = 0 from public.get_publish_request_image_gates(:'ws',
  jsonb_build_array(jsonb_build_object('request_id', :'r_ipl', 'post_version', 1, 'destination_id', gen_random_uuid())))), 'wrong destination -> omitted');
select pg_temp.check_gate((select count(*) = 0 from public.get_publish_request_image_gates(:'ws',
  jsonb_build_array(jsonb_build_object('request_id', gen_random_uuid(), 'post_version', 1, 'destination_id', :'channel')))), 'unknown request -> omitted');
select pg_temp.check_gate((select count(*) = 1 from public.get_publish_request_image_gates(:'ws', jsonb_build_array(
  jsonb_build_object('request_id', :'r_ipl', 'post_version', 1, 'destination_id', :'channel'),
  jsonb_build_object('request_id', :'r_ipl', 'post_version', 1, 'destination_id', :'channel')))), 'duplicate items collapse to one row');

-- Authorization
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, ''[]''::jsonb)', :'foreign_ws'), 'CP404', 'a non-member of the workspace is refused');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, ''[]''::jsonb)', :'ws'), 'CP404', 'an outsider cannot read another tenant''s gate status');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_gate(pg_temp.gate_of(:'ws', :'r_dup') = 'blocked:image_duplicate', 'a workspace member (not only owner/admin) can read the status');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, ''{}''::jsonb)', :'ws'), '22023', 'non-array items are refused');
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, null)', :'ws'), '22023', 'null items are refused');
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, (select jsonb_agg(jsonb_build_object(''request_id'', gen_random_uuid(), ''post_version'', 1, ''destination_id'', gen_random_uuid())) from generate_series(1, 31)))', :'ws'),
  '22023', 'more than 30 items are refused');
select pg_temp.check_gate((select count(*) = 0 from public.get_publish_request_image_gates(:'ws', (select jsonb_agg(jsonb_build_object('request_id', gen_random_uuid(), 'post_version', 1, 'destination_id', gen_random_uuid())) from generate_series(1, 30)))), 'exactly 30 items are accepted');
set role anon;
select pg_temp.denied(format('select * from public.get_publish_request_image_gates(%L, ''[]''::jsonb)', :'ws'), '42501', 'anon cannot execute the function');
reset role;

-- Manual / internal paths are not gated by this function.
select pg_temp.check_gate((select g.gate = 'not_applicable' and g.reason is null from contentpilot_private.publish_image_gate(:'ws', gen_random_uuid(), 1, 'telegram') g), 'manual (non-RSS) post -> not_applicable');
select pg_temp.check_gate((select g.gate = 'not_applicable' from contentpilot_private.publish_image_gate(:'ws', :'g_none', 1, 'internal') g), 'internal destination -> not_applicable');
select pg_temp.check_gate((select g.gate = 'blocked' and g.reason = 'unverified' from contentpilot_private.publish_image_gate('20000000-0000-0000-0000-000000000001', :'g_none', 1, 'telegram') g), 'RSS post of another workspace -> blocked unverified');

-- Read-only: nothing was written by the reads above.
select pg_temp.check_gate(not exists (select 1 from contentpilot_private.sports_image_evidence where post_id = :'g_none'), 'reading the gate wrote no evidence');

-- Grants
select pg_temp.check_gate(has_function_privilege('authenticated', 'public.get_publish_request_image_gates(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.get_publish_request_image_gates(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.get_publish_request_image_gates(uuid,jsonb)', 'EXECUTE'), 'exact grants on the public RPC');
select pg_temp.check_gate(not has_function_privilege('authenticated', 'contentpilot_private.publish_image_gate(uuid,uuid,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'contentpilot_private.publish_image_gate(uuid,uuid,integer,text)', 'EXECUTE'), 'the private helper is not executable by API roles');
select pg_temp.check_gate((select 'search_path=""' = any (proconfig) and prosecdef and provolatile = 's' from pg_proc where proname = 'get_publish_request_image_gates'), 'pinned empty search_path, SECURITY DEFINER, STABLE');
