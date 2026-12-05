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

-- Independent copy of the TypeScript feedKey() (FNV-1a 32). Hard-coded value below was computed by the TS function.
create function pg_temp.fnv(u text) returns text language plpgsql immutable as $$
declare h bigint := 2166136261; b bytea := convert_to(u, 'UTF8'); i integer;
begin
  for i in 0 .. length(b) - 1 loop h := ((h # get_byte(b, i)::bigint) * 16777619) & 4294967295; end loop;
  return lpad(to_hex(h), 8, '0');
end $$;

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set other_project '6c100000-0000-0000-0000-0000000000ee'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set admin '00000000-0000-0000-0000-0000000006c2'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set outsider '00000000-0000-0000-0000-0000000006c4'

reset role;
select pg_temp.check_mode(contentpilot_private.rss_feed_key('https://blog.example.com/feed.xml') = 'd3cf9141'
  and contentpilot_private.rss_feed_key('https://blog.example.com/feed.xml') = pg_temp.fnv('https://blog.example.com/feed.xml'), 'database feed key equals the TypeScript feedKey()');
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

select pg_temp.fnv('https://blog.example.com/new.xml') as knew, pg_temp.fnv('https://x.example.com/f.xml') as kx \gset
set role authenticated;
-- authorization: only Owner/Admin write; members/outsiders cannot
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''d3cf9141'')', :'ws', :'project'), '42501', 'a plain member (the worker) cannot add a source');
select pg_temp.check_mode((select count(*) = 0 from public.list_sports_rss_sources(:'ws', :'project')), 'a member can read the (empty) list: no seeded duplicates of the 11 built-ins');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''d3cf9141'')', :'ws', :'project'), '42501', 'an outsider cannot add a source (cross-tenant)');
select pg_temp.denied(format('select * from public.list_sports_rss_sources(%L,%L)', :'ws', :'project'), '42501', 'an outsider cannot list sources (cross-tenant)');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''4a7d831b'',''disabled'')', :'ws', :'project'), '42501', 'an outsider cannot disable a built-in source');

select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''d3cf9141'')', :'ws', :'other_project'), '42501', 'a project of another scope is rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''http://blog.example.com/feed.xml'',%L)', :'ws', :'project', pg_temp.fnv('http://blog.example.com/feed.xml')), '23514', 'http (non-https) URL rejected by the database');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://user@blog.example.com/feed.xml'',%L)', :'ws', :'project', pg_temp.fnv('https://user@blog.example.com/feed.xml')), '23514', 'URL with credentials rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,'' '',null,''https://blog.example.com/feed.xml'',''d3cf9141'')', :'ws', :'project'), '23514', 'blank name rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Blog'',null,''https://blog.example.com/feed.xml'',''NOT-HEX!'')', :'ws', :'project'), '22023', 'malformed feed key rejected');
select set_config('cp021.id', public.add_sports_rss_source(:'ws', :'project', 'Blog', 'Tin mới', 'https://blog.example.com/feed.xml', 'd3cf9141')::text, false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Again'',null,''https://blog.example.com/feed.xml'',''d3cf9141'')', :'ws', :'project'), '23505', 'duplicate URL rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Again'',null,''https://other.example.com/f.xml'',''d3cf9141'')', :'ws', :'project'), '22023', 'forged feed key (not derived from the URL) rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Uni'',null,%L,%L)', :'ws', :'project', 'https://caf'||chr(233)||'.example.com/f.xml', pg_temp.fnv('https://caf'||chr(233)||'.example.com/f.xml')), '23514', 'non-ASCII URL rejected by the database');

-- admin can edit (optimistic version), member (worker) sees it
select set_config('request.jwt.claim.sub', :'admin', false);
select pg_temp.check_mode(public.update_sports_rss_source(:'ws', :'project', 'd3cf9141', 1, 'Blog 2', null, 'https://blog.example.com/new.xml', :'knew') = 2, 'admin edits name/URL; version increments');
select pg_temp.denied(format('select public.update_sports_rss_source(%L,%L,%L,1,''Stale'',null,''https://blog.example.com/new.xml'',%L)', :'ws', :'project', :'knew', :'knew'), '40001', 'stale version is rejected (no lost update)');
select pg_temp.denied(format('select public.update_sports_rss_source(%L,%L,''bbbbbbb1'',1,''X'',null,''https://x.example.com/f.xml'',%L)', :'ws', :'project', :'kx'), '40001', 'built-in/unknown source cannot be edited');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_mode((select count(*) = 1 and bool_and(kind = 'custom' and status = 'active' and feed_key = :'knew' and name = 'Blog 2' and section is null) from public.list_sports_rss_sources(:'ws', :'project')), 'worker reads the edited active source');

-- built-in: disable / re-enable only, never archive
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''4a7d831b'',''archived'')', :'ws', :'project'), '22023', 'built-in sources cannot be archived');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'builtin', '4a7d831b', 'disabled') = 1, 'built-in can be disabled');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'builtin', '4a7d831b', 'active') = 2, 'built-in can be re-enabled (single row, no duplicate)');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',%L,''disabled'')', :'ws', :'project', :'knew'), '22023', 'a built-in change cannot hijack a custom source key');

-- custom: disable, archive keeps the row
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'custom', :'knew', 'disabled') = 3, 'custom source can be disabled');
select pg_temp.check_mode(public.set_sports_rss_source_status(:'ws', :'project', 'custom', :'knew', 'archived') = 4, 'custom source can be archived');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''custom'',%L,''active'')', :'ws', :'project', :'knew'), '40001', 'archived source cannot be changed again');
select pg_temp.check_mode((select count(*) filter (where status = 'archived') = 1 from public.list_sports_rss_sources(:'ws', :'project')), 'archived row is kept (history preserved, not deleted)');
select public.add_sports_rss_source(:'ws', :'project', 'Blog re-added', null, 'https://blog.example.com/new.xml', :'knew');
select pg_temp.check_mode((select count(*) = 2 from public.list_sports_rss_sources(:'ws', :'project') where feed_key = :'knew'), 'the same URL can be re-added after archive; the archived row is untouched');

-- limit: at most 9 non-archived custom sources
select public.add_sports_rss_source(:'ws', :'project', 'S' || n, null, 'https://s' || n || '.example.com/f.xml', pg_temp.fnv('https://s' || n || '.example.com/f.xml')) from generate_series(1, 8) n;
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Too many'',null,''https://toomany.example.com/f.xml'',%L)', :'ws', :'project', pg_temp.fnv('https://toomany.example.com/f.xml')), '54000', 'custom source limit (9) enforced: total feeds stay within 20');

-- archived history never crowds live sources out of the 100-row list; built-in flag rows are capped (no junk rows)
select public.set_sports_rss_source_status(:'ws', :'project', 'custom', pg_temp.fnv('https://s1.example.com/f.xml'), 'archived');
create function pg_temp.churn(w uuid, pr uuid) returns void language plpgsql as $$
declare n integer; u text;
begin
  for n in 1..105 loop
    u := 'https://t' || n || '.example.com/f.xml';
    perform public.add_sports_rss_source(w, pr, 'T', null, u, pg_temp.fnv(u));
    perform public.set_sports_rss_source_status(w, pr, 'custom', pg_temp.fnv(u), 'archived');
  end loop;
end $$;
select pg_temp.churn(:'ws', :'project');
select pg_temp.check_mode((select count(*) = 100 and count(*) filter (where status <> 'archived') = 9 from public.list_sports_rss_sources(:'ws', :'project')), 'list keeps every live row (8 custom + 1 built-in flag) first even with >100 archived rows');
-- DB-derived built-in catalogue: exactly the 11 keys of the code catalogue (independent literal copy computed by TS feedKey())
reset role;
select pg_temp.check_mode(contentpilot_private.rss_builtin_keys() = (select array_agg(k order by k) from unnest(array['4a7d831b','d00ee711','6013206a','edd83b70','3dd8270f','d8748594','47560726','46857ab8','a00fbcba','6166ee74','726b9b3b']) k)
  and cardinality(contentpilot_private.rss_builtin_urls()) = 11
  and (select array_agg(pg_temp.fnv(u) order by pg_temp.fnv(u)) from unnest(contentpilot_private.rss_builtin_urls()) u) = contentpilot_private.rss_builtin_keys(), 'database derives exactly the 11 built-in keys from the catalogue URLs');
select count(*) as builtin_rows_before from contentpilot_private.sports_rss_sources where (workspace_id, project_id) = (:'ws', :'project') and kind = 'builtin' \gset
select count(*) as live_before from contentpilot_private.sports_rss_sources where (workspace_id, project_id) = (:'ws', :'project') and status <> 'archived' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''0000ffff'',''disabled'')', :'ws', :'project'), '22023', 'an arbitrary built-in key is rejected');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',''bbbbbbb1'',''disabled'')', :'ws', :'project'), '22023', 'a well-formed but unknown built-in key is rejected');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',%L,''disabled'')', :'ws', :'project', :'knew'), '22023', 'a custom source key cannot be flagged as built-in');
select pg_temp.denied(format('select public.set_sports_rss_source_status(%L,%L,''builtin'',null,''disabled'')', :'ws', :'project'), '22023', 'a null built-in key is rejected');
reset role;
select pg_temp.check_mode((select count(*) = :builtin_rows_before from contentpilot_private.sports_rss_sources where (workspace_id, project_id) = (:'ws', :'project') and kind = 'builtin')
  and (select count(*) = :live_before from contentpilot_private.sports_rss_sources where (workspace_id, project_id) = (:'ws', :'project') and status <> 'archived'), 'rejected built-in keys consume no slot');
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
-- every legitimate built-in stays manageable (disable then re-enable); never more than 11 built-in rows
select public.set_sports_rss_source_status(:'ws', :'project', 'builtin', k, 'disabled') from unnest(array['4a7d831b','d00ee711','6013206a','edd83b70','3dd8270f','d8748594','47560726','46857ab8','a00fbcba','6166ee74','726b9b3b']) k;
select public.set_sports_rss_source_status(:'ws', :'project', 'builtin', k, 'active') from unnest(array['4a7d831b','d00ee711','6013206a','edd83b70','3dd8270f','d8748594','47560726','46857ab8','a00fbcba','6166ee74','726b9b3b']) k;
reset role;
select pg_temp.check_mode((select count(*) = 11 and bool_and(status = 'active') from contentpilot_private.sports_rss_sources where (workspace_id, project_id) = (:'ws', :'project') and kind = 'builtin'), 'all 11 legitimate built-ins are manageable; exactly 11 flag rows');
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
-- custom sources cannot collide with built-in URLs/keys (exact and canonical variants), on add and on update
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Dup'',null,''https://tuoitre.vn/rss/the-thao.rss'',%L)', :'ws', :'project', pg_temp.fnv('https://tuoitre.vn/rss/the-thao.rss')), '23505', 'custom add of an exact built-in URL is rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Dup'',null,''https://tuoitre.vn/rss/the-thao.rss/'',%L)', :'ws', :'project', pg_temp.fnv('https://tuoitre.vn/rss/the-thao.rss/')), '23505', 'trailing-slash variant of a built-in URL is rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Dup'',null,''https://tuoitre.vn/rss/the-thao.rss?x=1'',%L)', :'ws', :'project', pg_temp.fnv('https://tuoitre.vn/rss/the-thao.rss?x=1')), '23505', 'query variant of a built-in URL is rejected');
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Dup'',null,''https://tuoitre.vn/rss/The-Thao.rss'',%L)', :'ws', :'project', pg_temp.fnv('https://tuoitre.vn/rss/The-Thao.rss')), '23505', 'case variant of a built-in URL is rejected');
select set_config('cp021.id2', public.add_sports_rss_source(:'ws', :'project', 'Edit me', null, 'https://edit.example.com/f.xml', pg_temp.fnv('https://edit.example.com/f.xml'))::text, false);
select pg_temp.denied(format('select public.update_sports_rss_source(%L,%L,%L,1,''Edit me'',null,''https://thanhnien.vn/rss/the-thao.rss'',%L)', :'ws', :'project', pg_temp.fnv('https://edit.example.com/f.xml'), pg_temp.fnv('https://thanhnien.vn/rss/the-thao.rss')), '23505', 'custom edit to a built-in URL is rejected');
select pg_temp.check_mode((select count(*) = 1 from public.list_sports_rss_sources(:'ws', :'project') where feed_key = pg_temp.fnv('https://edit.example.com/f.xml') and version = 1), 'rejected edit left the custom source unchanged');
select public.set_sports_rss_source_status(:'ws', :'project', 'custom', pg_temp.fnv('https://edit.example.com/f.xml'), 'archived');

reset role;
select pg_temp.check_mode((select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'project') = (select gate from cp021_before)
  and (select count(*) from contentpilot_private.sports_automation_modes) = (select modes from cp021_before)
  and (select count(*) from contentpilot_private.sports_automation_runs) = (select runs from cp021_before), 'mode, quota, per-scan cap and run history are untouched');
