\set ON_ERROR_STOP on
-- CP08 phase 1 schema regression (disposable database only; single transaction ending in ROLLBACK). Catalog + guard behaviour on committed fixtures.
-- Not covered here (pending, see HANDOFF): approvals / quota-event row-level lifecycle on full CP06/CP07 fixtures, rollback smoke run.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.denied(stmt text, expected text, m text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', m;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', m, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', m;
end $$;

-- 1. legacy shared guard untouched; CP08 send stays DENY
select pg_temp.ok((select p.prosrc !~* 'cp08' from pg_proc p where p.oid = 'contentpilot_private.guard_mode_route()'::regprocedure), 'guard_mode_route() has no CP08 condition (CP04.1 positive path preserved)');
select pg_temp.ok((select p.prosrc ~ 'cp08_not_installed' from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'pq_send_authorization still the exact DENY stub');
select pg_temp.ok((select p.prosrc !~* 'cp08_hub_settings|cp08_stops' from pg_proc p where p.proname in ('claim_social_deliveries', 'finish_social_delivery') and p.pronamespace = 'public'::regnamespace limit 1), 'FN12 claim/finish do not read CP08 tables');

-- 2. closed audit detail: typed keys + closed values only; canary secrets / free text / URLs / ids rejected
select pg_temp.ok(contentpilot_private.cp08_detail_ok('{"code":"stop_set","scope":"hub","count":3,"ok":true}'), 'detail: closed keys/values accepted');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"note":"hello"}'), 'detail: unknown key rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"sk-live-abc123"}'), 'detail: token-like canary rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"abcdef0123456789abcdef0123456789"}'), 'detail: hex/id-like canary rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"https://example.test/x"}'), 'detail: URL rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"hub","count":-1}'), 'detail: negative number rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"hub","count":1.5}'), 'detail: non-integer rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":{"a":"hub"}}'), 'detail: nested object rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":null}'), 'detail: null rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('[]'), 'detail: non-object rejected');

-- 3. schema shape: attempt FK deferred (reserve before pq_begin_send inserts the attempt); self_approved has no NULL loophole
select pg_temp.ok((select c.condeferrable and c.condeferred from pg_constraint c where c.conname = 'cp08_quota_events_attempt_fkey'), 'quota events -> attempts FK is DEFERRABLE INITIALLY DEFERRED');
select pg_temp.ok((select pg_get_constraintdef(c.oid) ~ 'COALESCE' from pg_constraint c where c.conname = 'cp08_approvals_self'), 'approvals self_approved check uses COALESCE (no NULL loophole)');

-- 4. ACL: private tables have no API grant; public tables are select-only for authenticated, none for anon
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants g where g.table_schema = 'contentpilot_private' and g.table_name like 'cp08\_%'
    and g.grantee in ('anon', 'authenticated', 'service_role', 'PUBLIC')), 'private CP08 tables have no API grant');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants g where g.table_schema = 'public' and g.table_name like 'cp08\_%'
    and (g.grantee in ('anon', 'service_role', 'PUBLIC') or (g.grantee = 'authenticated' and g.privilege_type <> 'SELECT'))), 'public CP08 tables: authenticated SELECT only');
select pg_temp.ok((select bool_and(c.relrowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public', 'contentpilot_private') and c.relname like 'cp08\_%' and c.relkind = 'r'), 'RLS enabled on every CP08 table');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace in ('public'::regnamespace, 'contentpilot_private'::regnamespace) and p.proname like 'cp08\_%'
    and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))), 'no CP08 function is executable by API roles');

-- 5. stops: every existing object has exactly one inactive stop row; send switch absent = deny
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'hub') = (select count(*) from public.hubs), 'one hub stop per hub');
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'group') = (select count(*) from public.channel_groups), 'one group stop per group');
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'channel') = (select count(*) from public.social_channels), 'one channel stop per channel');
select pg_temp.ok(not exists (select 1 from public.cp08_stops where active or version <> 1), 'all backfilled stops inactive at version 1');
select pg_temp.ok(not exists (select 1 from contentpilot_private.cp08_hub_settings where send_enabled), 'no HUB has send_enabled');
select pg_temp.denied($$delete from public.cp08_stops where scope_kind = 'hub'$$, '42501', 'stop rows cannot be deleted');
select pg_temp.denied($$update public.cp08_stops set version = version + 2 where scope_kind = 'hub'$$, '23514', 'stop version must advance by exactly one');
select pg_temp.denied($$update public.cp08_stops set scope_kind = 'group' where scope_kind = 'hub'$$, '23514', 'stop scope immutable');
select pg_temp.denied($$insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) select workspace_id, id, 'x', '{"code":"sk-live-1"}' from public.hubs limit 1$$, '23514', 'audit rejects canary detail');
insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) select workspace_id, id, 'probe', '{"code":"stop_set"}' from public.hubs limit 1;
select pg_temp.denied($$update contentpilot_private.cp08_audit_log set action = 'y'$$, '42501', 'audit is immutable');
rollback;
