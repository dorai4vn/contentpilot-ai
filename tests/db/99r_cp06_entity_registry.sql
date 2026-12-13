\set ON_ERROR_STOP on
-- CP06 D-13 (partial): trusted entity/outlet registry (publish_entity_registry / get_entity_registry / 13-arg ingest_story_source) + engine role boundary (prefix c0d). Disposable database only.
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
create function pg_temp.ing(hub text, story text, ekey text, title text, reg uuid) returns jsonb language sql as $$
  select public.ingest_story_source('c0d00000-0000-0000-0000-000000000001'::uuid, hub::uuid, story::uuid, ekey, 'event-v4', true, null, 'https://news.example.test/' || ekey, title, 's', null,
    jsonb_build_array(jsonb_build_object('claim', jsonb_build_object('subject','alpha','predicate','match_result','object','beta','value','2-1','unit','goals','polarity','affirmed','modality','stated','directed',true),
      'evidence', jsonb_build_array(jsonb_build_object('field','title','start',0,'end',char_length(title),'span_sha256',pg_temp.sha(title))))), reg)
$$;

\set ws 'c0d00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0d01'
\set mgr '00000000-0000-0000-0000-0000000c0d02'
\set ents '[{"id":"alpha","kind":"team","aliases":["FC Alpha","Alpha"]},{"id":"beta","kind":"team","aliases":["Beta United","Beta"]},{"id":"quang","kind":"person","aliases":["Nam Quang"]}]'

reset role;
insert into auth.users (id, email) values (:'owner', 'c0d-1@example.test'), (:'mgr', 'c0d-2@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 registry WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C0D Hub A', 'c0d-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C0D Hub B', 'c0d-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);

-- publish: Owner only, closed shape, idempotent by (hub, version), conflict on changed content
select public.publish_entity_registry(:'ws', :'hub_a', 'v1', :'ents'::jsonb, '["Báo Mẫu"]'::jsonb) as reg1 \gset
select public.publish_entity_registry(:'ws', :'hub_a', 'v1', :'ents'::jsonb, '["Báo Mẫu"]'::jsonb) as reg1b \gset
select pg_temp.check_mode(:'reg1' = :'reg1b', 'same version + same content = replay (same id)');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'v1', :'ents', '["Other"]'), 'CP602', 'same version, changed content: conflict');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'bad1', '[]', '[]'), '22023', 'empty entity list rejected');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'bad2', '[{"id":"a","kind":"club","aliases":["A"]}]', '[]'), '22023', 'unknown entity kind rejected');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'bad3', '[{"id":"a","kind":"team","aliases":["Same"]},{"id":"b","kind":"team","aliases":["same"]}]', '[]'), '22023', 'alias shared by two entities (case-insensitive) rejected: ambiguous binding');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'bad4', '[{"id":"a","kind":"team","aliases":["A"],"x":1}]', '[]'), '22023', 'extra entity key rejected');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'bad5', '[{"id":"a","kind":"team","aliases":["A"]}]', '[1]'), '22023', 'non-string outlet rejected');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.publish_entity_registry(%L,%L,%L,%L::jsonb,%L::jsonb)', :'ws', :'hub_a', 'mgr1', :'ents', '[]'), '42501', 'a manager cannot publish a registry (Owner only)');
select pg_temp.check_mode((select count(*) from public.cv_entity_registries where hub_id = :'hub_a'::uuid) = 1, 'a manager can read the registry (RLS viewer)');
select pg_temp.denied(format('insert into public.cv_entity_registries (workspace_id, hub_id, version, entities, outlets, registry_sha256) values (%L,%L,%L,%L,%L,%L)', :'ws', :'hub_a', 'direct', :'ents', '[]', pg_temp.sha('x')), '42501', 'no direct INSERT for authenticated');
reset role;
select pg_temp.denied(format('update public.cv_entity_registries set outlets = ''[]'' where id = %L', :'reg1'), '42501', 'registry rows are immutable');
select pg_temp.denied(format('delete from public.cv_entity_registries where id = %L', :'reg1'), '42501', 'registry rows cannot be deleted');

-- engine: read + pinned ingestion; unknown/other-hub registry and replays with another registry fail closed
set role contentpilot_cp06_engine;
select (public.get_entity_registry(:'ws', :'hub_a', :'reg1') ->> 'registry_sha256') = pg_temp.sha('cv_registry_v1|' || (:'ents'::jsonb)::text || '|' || '["Báo Mẫu"]'::jsonb::text) as sha_ok \gset
select pg_temp.check_mode(:'sha_ok', 'get_entity_registry returns the DB-computed content hash');
select pg_temp.denied(format('select public.get_entity_registry(%L,%L,%L)', :'ws', :'hub_b', :'reg1'), 'CP404', 'registry of HUB A is not readable through HUB B');
select pg_temp.ing(:'hub_a', null, 'reg-key-1', 'FC Alpha thang Beta 2-1', :'reg1'::uuid) as r1 \gset
select (:'r1'::jsonb ->> 'story_id') as st, (:'r1'::jsonb ->> 'registry_id') as rid \gset
select pg_temp.check_mode(:'rid' = :'reg1', 'ingest returns the pinned registry id');
select pg_temp.ing(:'hub_a', null, 'reg-key-1', 'FC Alpha thang Beta 2-1', :'reg1'::uuid) as r1b \gset
select pg_temp.check_mode((:'r1b'::jsonb ->> 'new_facts') = '0', 'exact replay with the same registry is idempotent');
reset role; set role authenticated; select pg_temp.as_user(:'owner');
select public.publish_entity_registry(:'ws', :'hub_a', 'v2', :'ents'::jsonb, '[]'::jsonb) as reg2 \gset
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid)', :'hub_a', 'reg-key-1', 'FC Alpha thang Beta 2-1', :'reg2'), 'CP602', 'replay naming ANOTHER registry is a conflict (pin is immutable)');
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid)', :'hub_a', 'reg-key-2', 'FC Alpha thang Beta 2-1', gen_random_uuid()), 'CP404', 'unknown registry id refused before any write');
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,null)', :'hub_a', 'reg-key-3', 'FC Alpha thang Beta 2-1'), 'CP404', 'null registry refused (fail closed)');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_stories where event_key in ('reg-key-2', 'reg-key-3')) = 0, 'refused registry leaves no story behind');
select pg_temp.check_mode((select registry_id from public.cv_source_registries where story_id = :'st'::uuid and revision = 1) = :'reg1'::uuid, 'registry pinned to the source revision');
select pg_temp.denied(format('update public.cv_source_registries set registry_id = %L where story_id = %L', :'reg2', :'st'), '42501', 'registry pin is immutable');

-- role boundary (D-13): engine is NOLOGIN, no inheritance chain to/from API roles, no service-role, no table writes, no registry write
select pg_temp.check_mode((select not rolcanlogin and not rolsuper and not rolinherit and not rolbypassrls and not rolcreaterole and not rolcreatedb and not rolreplication from pg_roles where rolname = 'contentpilot_cp06_engine'), 'engine role: NOLOGIN, noinherit, no superuser/bypassrls/createrole/createdb/replication');
select pg_temp.check_mode(not exists (select 1 from pg_auth_members m join pg_roles r on r.oid = m.roleid join pg_roles u on u.oid = m.member where r.rolname = 'contentpilot_cp06_engine' or u.rolname = 'contentpilot_cp06_engine'),
  'engine role has no role membership in either direction (cannot be assumed via authenticated/anon/service_role, assumes none)');
select pg_temp.check_mode(not exists (select 1 from information_schema.role_table_grants g where g.grantee = 'contentpilot_cp06_engine' and g.table_schema in ('public', 'contentpilot_private') and g.privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')), 'engine role has no direct table write privilege');
select pg_temp.check_mode(not has_function_privilege('contentpilot_cp06_engine', 'public.publish_entity_registry(uuid,uuid,text,jsonb,jsonb)', 'EXECUTE')
  and not has_function_privilege('contentpilot_cp06_engine', 'public.set_cp06_hub_enabled(uuid,uuid,boolean)', 'EXECUTE')
  and not has_function_privilege('contentpilot_cp06_engine', 'public.ingest_story_source(uuid,uuid,uuid,text,text,boolean,uuid,text,text,text,text,jsonb)', 'EXECUTE'), 'engine cannot publish registries, switch the HUB on, or use the internal 12-arg writer');
select pg_temp.check_mode(not has_function_privilege('authenticated', 'public.ingest_story_source(uuid,uuid,uuid,text,text,boolean,uuid,text,text,text,text,jsonb,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.get_entity_registry(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.publish_entity_registry(uuid,uuid,text,jsonb,jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.publish_entity_registry(uuid,uuid,text,jsonb,jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.get_entity_registry(uuid,uuid,uuid)', 'EXECUTE'), 'API roles cannot call engine-only ingestion/registry reads; anon/service_role cannot publish');
select pg_temp.check_mode(not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosecdef and has_function_privilege('contentpilot_cp06_engine', p.oid, 'EXECUTE') and (p.proconfig is null or not 'search_path=""' = any (p.proconfig))),
  'every SECURITY DEFINER function the engine can execute pins an empty search_path');
set role contentpilot_cp06_engine;
select pg_temp.denied('insert into public.cv_entity_registries (workspace_id, hub_id, version, entities, outlets, registry_sha256) values (gen_random_uuid(), gen_random_uuid(), ''x'', ''[]'', ''[]'', repeat(''a'', 64))', '42501', 'engine cannot insert registry rows directly');
reset role;

-- claim membership in the pinned registry (CP622, before any write): unknown ids, scalar-as-entity, wrong kinds, unapproved outlet; valid reported rumour with a Unicode outlet passes
create function pg_temp.ingc(hub text, ekey text, claim jsonb, reg uuid) returns jsonb language sql as $$
  select public.ingest_story_source('c0d00000-0000-0000-0000-000000000001'::uuid, hub::uuid, null, ekey, 'event-v4', true, null, 'https://news.example.test/' || ekey, 'FC Alpha thang Beta 2-1', 's', null,
    jsonb_build_array(jsonb_build_object('claim', claim, 'evidence', jsonb_build_array(jsonb_build_object('field','title','start',0,'end',23,'span_sha256',pg_temp.sha('FC Alpha thang Beta 2-1'))))), reg)
$$;
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-1', '{"subject":"t_a","predicate":"match_result","object":"beta","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated","directed":true}', :'reg1'), 'CP622', 'unknown subject id refused');
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-2', '{"subject":"alpha","predicate":"match_result","object":"2-1","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated","directed":true}', :'reg1'), 'CP622', 'scalar used as object entity refused');
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-3', '{"subject":"quang","predicate":"match_result","object":"beta","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated","directed":true}', :'reg1'), 'CP622', 'match_result with a person subject refused');
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-4', '{"subject":"alpha","predicate":"match_result","object":"alpha","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated","directed":true}', :'reg1'), 'CP622', 'match_result team against itself refused');
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-5', '{"subject":"alpha","predicate":"transfer_status","object":"beta","stage":"talks","polarity":"affirmed","modality":"reported","attributedTo":"Báo Lạ"}', :'reg1'), 'CP622', 'attributedTo outside the registry outlets refused');
select pg_temp.denied(format('select pg_temp.ingc(%L, %L, %L::jsonb, %L::uuid)', :'hub_a', 'mem-6', '{"subject":"quang","predicate":"quote","speaker":"alpha","text":"x","polarity":"affirmed","modality":"stated"}', :'reg1'), 'CP622', 'quote speaker must be a person');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_stories where event_key like 'mem-%') = 0, 'membership refusals leave no story behind');
set role contentpilot_cp06_engine;
select (pg_temp.ingc(:'hub_a', 'mem-key-ok', '{"subject":"quang","predicate":"transfer_status","object":"alpha","stage":"talks","polarity":"affirmed","modality":"rumour","attributedTo":"Báo Mẫu"}', :'reg1') ->> 'new_facts') = '1' as mem_ok \gset
select pg_temp.check_mode(:'mem_ok', 'valid reported rumour from an approved Unicode outlet is accepted');
reset role;
