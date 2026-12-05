\set ON_ERROR_STOP on
-- CP02.1: RSS Source Management. Reuses the 60_/98_ fixtures (owner 6c1, admin 6c2, worker/member 6c3, outsider 6c4).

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

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set other_project '6c100000-0000-0000-0000-0000000000ee'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set admin '00000000-0000-0000-0000-0000000006c2'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set outsider '00000000-0000-0000-0000-0000000006c4'

reset role;
create temp table cp021_before as select
  (select count(*) from contentpilot_private.sports_automation_modes) modes,
  (select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'project') gate,
  (select count(*) from contentpilot_private.sports_automation_runs) runs;

select pg_temp.check_mode((select relrowsecurity from pg_class where oid = 'contentpilot_private.sports_rss_sources'::regclass), 'sources table has RLS enabled');
select pg_temp.check_mode(not has_table_privilege('authenticated', 'contentpilot_private.sports_rss_sources', 'select')
  and not has_table_privilege('anon', 'contentpilot_private.sports_rss_sources', 'select')
  and not has_table_privilege('service_role', 'contentpilot_private.sports_rss_sources', 'insert'), 'API roles have no direct table access');
select pg_temp.check_mode(not has_function_privilege('anon', 'public.add_sports_rss_source(uuid,uuid,text,text,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.list_sports_rss_sources(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.assert_rss_manager(uuid,uuid)', 'execute'), 'anon cannot call source RPCs; helper is private');

set role authenticated;
-- authorization: only Owner/Admin write; members/outsiders cannot
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'project'), '42501', 'a plain member (the worker) cannot add a source');
select pg_temp.check_mode((select count(*) = 0 from public.list_sports_rss_sources(:'ws', :'project')), 'a member can read the (empty) list: no seeded duplicates of the 11 built-ins');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'project'), '42501', 'an outsider cannot add a source (cross-tenant)');
select pg_temp.denied(format('select * from public.list_sports_rss_sources(%L,%L)', :'ws', :'project'), '42501', 'an outsider cannot list sources (cross-tenant)');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''bbbbbbb1'',''disabled'')', :'ws', :'project'), '42501', 'an outsider cannot disable a built-in source');

select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'other_project'), '42501', 'a project of another scope is rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''http://blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'project'), '23514', 'http (non-https) URL rejected by the database');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://user@blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'project'), '23514', 'URL with credentials rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,'' '',null,''https://blog.example.com/feed.xml'',''aaaaaaa1'')', :'ws', :'project'), '23514', 'blank name rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''NOT-HEX!'')', :'ws', :'project'), '23514', 'bad feed key rejected');
select set_config('cp021.id', public.add_sports_rss_source(:'ws', :'project', 'Blog', 'Tin mới', 'https://blog.example.com/feed.xml', 'aaaaaaa1')::text, false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Again'',null,''https://blog.example.com/feed.xml'',''aaaaaaa2'')', :'ws', :'project'), '23505', 'duplicate URL rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Again'',null,''https://other.example.com/f.xml'',''aaaaaaa1'')', :'ws', :'project'), '23505', 'duplicate feed key rejected');

-- admin can edit (optimistic version), member (worker) sees it
select set_config('request.jwt.claim.sub', :'admin', false);
select pg_temp.check_mode(public.update_sports_rss_source(:'ws', :'project', 'aaaaaaa1', 1, 'Blog 2', null, 'https://blog.example.com/new.xml', 'aaaaaaa3') = 2, 'admin edits name/URL; version increments');
select pg_temp.denied(format('select public.update_sports_rss_source(%L,%L,''aaaaaaa3'',1,''Stale'',null,''https://blog.example.com/new.xml'',''aaaaaaa3'')', :'ws', :'project'), '40001', 'stale version is rejected (no lost update)');
select pg_temp.denied(format('select public.update_sports_rss_source(%L,%L,''bbbbbbb1'',1,''X'',null,''https://x.example.com/f.xml'',''aaaaaaa9'')', :'ws', :'project'), '40001', 'built-in/unknown source cannot be edited');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_mode((select count(*) = 1 and bool_and(kind = 'custom' and status = 'active' and feed_key = 'aaaaaaa3' and name = 'Blog 2' and section is null) from public.list_sports_rss_sources(:'ws', :'project')), 'worker reads the edited active source');

-- built-in: disable / re-enable only, never archive
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''bbbbbbb1'',''archived'')', :'ws', :'project'), '22023', 'built-in sources cannot be archived');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'builtin', 'bbbbbbb1', 'disabled') = 1, 'built-in can be disabled');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'builtin', 'bbbbbbb1', 'active') = 2, 'built-in can be re-enabled (single row, no duplicate)');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''aaaaaaa3'',''disabled'')', :'ws', :'project'), '40001', 'a built-in change cannot hijack a custom source key');

-- custom: disable, archive keeps the row
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'custom', 'aaaaaaa3', 'disabled') = 3, 'custom source can be disabled');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'custom', 'aaaaaaa3', 'archived') = 4, 'custom source can be archived');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''custom'',''aaaaaaa3'',''active'')', :'ws', :'project'), '40001', 'archived source cannot be changed again');
select pg_temp.check_mode((select count(*) filter (where status = 'archived') = 1 from public.list_sports_rss_sources(:'ws', :'project')), 'archived row is kept (history preserved, not deleted)');
select public.add_sports_rss_source(:'ws', :'project', 'Blog re-added', null, 'https://blog.example.com/new.xml', 'aaaaaaa3');
select pg_temp.check_mode((select count(*) = 2 from public.list_sports_rss_sources(:'ws', :'project') where feed_key = 'aaaaaaa3'), 'the same URL can be re-added after archive; the archived row is untouched');

-- limit: at most 9 non-archived custom sources
select public.add_sports_rss_source(:'ws', :'project', 'S' || n, null, 'https://s' || n || '.example.com/f.xml', lpad(n::text, 8, 'c')) from generate_series(1, 8) n;
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Too many'',null,''https://toomany.example.com/f.xml'',''dddddddd'')', :'ws', :'project'), '54000', 'custom source limit (9) enforced: total feeds stay within 20');

reset role;
select pg_temp.check_mode((select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'project') = (select gate from cp021_before)
  and (select count(*) from contentpilot_private.sports_automation_modes) = (select modes from cp021_before)
  and (select count(*) from contentpilot_private.sports_automation_runs) = (select runs from cp021_before), 'mode, quota, per-scan cap and run history are untouched');
