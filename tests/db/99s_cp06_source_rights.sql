\set ON_ERROR_STOP on
-- CP06 source reuse-rights policy (publish_source_rights_policy / ingest_story_source_rights / get_source_rights, prefix c0e) + registry-pin gap. Disposable database only.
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
create function pg_temp.ing(hub text, story text, ekey text, title text, reg uuid, pol uuid) returns jsonb language sql as $$
  select public.ingest_story_source_rights('c0e00000-0000-0000-0000-000000000001'::uuid, hub::uuid, story::uuid, ekey, 'event-v4', true, null, 'https://news.example.test/' || ekey, title, 's', null,
    jsonb_build_array(jsonb_build_object('claim', jsonb_build_object('subject','t_a','predicate','match_result','object','t_b','value','2-1','unit','goals','polarity','affirmed','modality','stated','attribution',null,'time',null),
      'evidence', jsonb_build_array(jsonb_build_object('field','title','start',0,'end',char_length(title),'span_sha256',pg_temp.sha(title))))), reg, pol)
$$;
\set ws 'c0e00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0e01'
\set mgr '00000000-0000-0000-0000-0000000c0e02'
reset role;
insert into auth.users (id, email) values (:'owner', 'c0e-1@example.test'), (:'mgr', 'c0e-2@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 rights WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C0E Hub A', 'c0e-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C0E Hub B', 'c0e-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
select public.publish_entity_registry(:'ws', :'hub_a', 'r1', '[{"id":"t_a","kind":"team","aliases":["FC Alpha"]},{"id":"t_b","kind":"team","aliases":["Beta United"]}]'::jsonb, '[]'::jsonb) as reg \gset

-- publish: Owner only, closed shape, canonical (sorted/de-duplicated) and idempotent by (hub, version); conflict on changed content
select public.publish_source_rights_policy(:'ws', :'hub_a', 'p1', array['news.example.test','cdn.example.test','news.example.test'], true) as pol1 \gset
select public.publish_source_rights_policy(:'ws', :'hub_a', 'p1', array['cdn.example.test','news.example.test'], true) as pol1b \gset
select pg_temp.check_mode(:'pol1' = :'pol1b', 'same canonical policy = idempotent (order/duplicates ignored)');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'p1', '{news.example.test}'), 'CP602', 'same version, changed hosts: conflict');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],false)', :'ws', :'hub_a', 'p1', '{cdn.example.test,news.example.test}'), 'CP602', 'same version, changed authorization: conflict');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'bad1', '{}'), '22023', 'empty host list rejected');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'bad2', '{*.example.test}'), '22023', 'wildcard host rejected');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'bad3', '{Example.Test}'), '22023', 'non-lowercase host rejected');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'bad4', '{localhost}'), '22023', 'single-label host rejected');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'bad5', '{http://x.example.test/a}'), '22023', 'URL instead of host rejected');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],null)', :'ws', :'hub_a', 'bad6', '{a.example.test}'), '22023', 'null authorization rejected');
select public.publish_source_rights_policy(:'ws', :'hub_a', 'deny1', array['news.example.test'], false) as poldeny \gset
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'mgr1', '{a.example.test}'), '42501', 'a manager cannot publish a policy (Owner only)');
select pg_temp.check_mode((select count(*) from public.cv_source_rights_policies where hub_id = :'hub_a'::uuid) = 2, 'a manager can read the policies (RLS viewer)');
select pg_temp.denied(format('insert into public.cv_source_rights_policies (workspace_id, hub_id, version, allowed_hosts, reuse_authorized, policy_sha256) values (%L,%L,%L,%L,true,%L)', :'ws', :'hub_a', 'direct', '{a.example.test}', pg_temp.sha('x')), '42501', 'no direct INSERT for authenticated');
reset role;
select pg_temp.denied(format('update public.cv_source_rights_policies set reuse_authorized = true where id = %L', :'poldeny'), '42501', 'policy rows are immutable');
select pg_temp.denied(format('delete from public.cv_source_rights_policies where id = %L', :'pol1'), '42501', 'policy rows cannot be deleted');

-- engine: atomic ingestion + pin; policy of another HUB/unknown/null refused before any write; replay with another policy conflicts
set role contentpilot_cp06_engine;
select pg_temp.ing(:'hub_a', null, 'rt-key-1', 'FC Alpha thang Beta United 2-1', :'reg'::uuid, :'pol1'::uuid) as r1 \gset
select (:'r1'::jsonb ->> 'story_id') as st, (:'r1'::jsonb ->> 'rights_policy_id') as rid \gset
select pg_temp.check_mode(:'rid' = :'pol1', 'ingest returns the pinned policy id');
select pg_temp.ing(:'hub_a', null, 'rt-key-1', 'FC Alpha thang Beta United 2-1', :'reg'::uuid, :'pol1'::uuid) as r1b \gset
select pg_temp.check_mode((:'r1b'::jsonb ->> 'new_facts') = '0', 'exact replay with the same policy is idempotent');
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid,%L::uuid)', :'hub_a', 'rt-key-1', 'FC Alpha thang Beta United 2-1', :'reg', :'poldeny'), 'CP602', 'replay naming ANOTHER policy is a conflict (pin is immutable)');
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid,%L::uuid)', :'hub_a', 'rt-key-2', 'FC Alpha thang Beta United 2-1', :'reg', gen_random_uuid()), 'CP404', 'unknown policy id refused before any write');
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid,null)', :'hub_a', 'rt-key-3', 'FC Alpha thang Beta United 2-1', :'reg'), 'CP404', 'null policy refused (fail closed)');
select pg_temp.denied(format('select public.get_source_rights(%L,%L,%L)', :'ws', :'hub_a', gen_random_uuid()), 'CP404', 'unknown selection refused');
select pg_temp.denied(format('select public.publish_source_rights_policy(%L,%L,%L,%L::text[],true)', :'ws', :'hub_a', 'eng1', '{a.example.test}'), '42501', 'the engine role cannot publish policies');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_stories where event_key in ('rt-key-2', 'rt-key-3')) = 0, 'refused policy leaves no story behind');
select pg_temp.check_mode((select count(*) from public.cv_source_rights_pins where story_id = :'st'::uuid) = 1, 'exactly one pin per source revision');

-- no cross-hub policy use, anon/service_role boundary
select pg_temp.as_user(:'owner');
set role authenticated;
select public.set_cp06_hub_enabled(:'ws', :'hub_b', true);
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.ing(%L,null,%L,%L,%L::uuid,%L::uuid)', :'hub_b', 'rt-key-4', 'FC Alpha thang Beta United 2-1', :'reg', :'pol1'), 'CP404', 'policy of HUB A is not usable by HUB B');
reset role;
select pg_temp.check_mode(not has_function_privilege('anon', 'public.get_source_rights(uuid,uuid,uuid)', 'execute') and not has_function_privilege('service_role', 'public.ingest_story_source_rights(uuid,uuid,uuid,text,text,boolean,uuid,text,text,text,text,jsonb,uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.get_source_rights(uuid,uuid,uuid)', 'execute'), 'anon/service_role/authenticated cannot run the engine reads');
