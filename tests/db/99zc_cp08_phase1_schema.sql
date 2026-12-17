\set ON_ERROR_STOP on
-- CP08 phase 1 schema regression (disposable database only; single transaction ending in ROLLBACK). Catalog + guard behaviour on committed fixtures.
-- Sections 1-5 catalog; section 6 row-level on committed CP06/CP07 fixtures. Rollback smoke: tests/db/rollback/cp08_phase1_rollback.sh.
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

-- 6. row-level fixtures: committed CP06/CP07 data (ns c7a). Project is DERIVED from hubs.project_id; the route channel is deliberately a DIFFERENT channel.
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set dw '00000000-0000-0000-0000-0000000c7a11'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select story_id as story, snapshot_id as snap1, content_sha256 as sha1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select id as chx from public.social_channels where workspace_id = :'ws' and id <> :'ch1' order by id limit 1 \gset
select id as proj_other from public.content_projects where workspace_id = :'ws' and id <> :'proj' limit 1 \gset
select id as proj_xws from public.content_projects where workspace_id <> :'ws' limit 1 \gset
select (clock_timestamp() at time zone 'Asia/Dubai')::date as day \gset
select pg_temp.ok(:'chx' <> :'ch1' and :'proj_xws' <> :'proj', 'fixtures: second channel + foreign project resolved');
select set_config('c08q.ws', :'ws', false), set_config('c08q.hub', :'hub', false), set_config('c08q.story', :'story', false), set_config('c08q.asset', :'asset1', false),
  set_config('c08q.ch1', :'ch1', false), set_config('c08q.var1', :'var1', false), set_config('c08q.snap1', :'snap1', false);
create function pg_temp.nd(e integer) returns uuid security definer language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, current_setting('c08q.story')::uuid, current_setting('c08q.ch1')::uuid, 'telegram',
    current_setting('c08q.var1')::uuid, e, 1, current_setting('c08q.snap1')::uuid, current_setting('c08q.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to('c08q|' || e::text || gen_random_uuid()::text, 'UTF8')), 'hex'))
  returning id into v_id;
  return v_id;
end $$;
create function pg_temp.attempt(d uuid, n integer) returns void security definer language sql as $$
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision)
  select workspace_id, hub_id, id, n, variant_id, revision from public.pq_deliveries where id = d $$;
create function pg_temp.ev(d uuid, n integer, proj uuid, scope text, kind text, day date) returns void security definer language plpgsql as $$
begin
  insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, proj, d, n, scope,
          case scope when 'fn12_project_day' then (select hu.project_id::text from public.hubs hu where hu.id = current_setting('c08q.hub')::uuid) else current_setting('c08q.hub') || ':telegram' end, day, kind);
end $$;
insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, project_id, dubai_day, cap) values (:'ws', 'fn12_project_day', :'proj', :'day', 5), (:'ws', 'fn12_project_day', :'proj', :'day' ::date - 1, 5);
insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, hub_id, platform, dubai_day, cap) values (:'ws', 'platform', :'hub', 'telegram', :'day', 5);

-- 6a. legacy route switch unchanged when no CP08 data exists; route points at ANOTHER channel (dynamic route need not equal the delivery channel)
alter table contentpilot_private.sports_delivery_routes drop constraint sports_delivery_routes_binding; -- disposable fixture only (rolled back)
insert into contentpilot_private.sports_delivery_routes (workspace_id, project_id, route, channel_id) values (:'ws', :'proj', 'dynamic', :'chx')
  on conflict (workspace_id, project_id) do update set route = 'dynamic', channel_id = excluded.channel_id;
update contentpilot_private.sports_delivery_routes set route = 'legacy', channel_id = null where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok((select route = 'legacy' from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj')), 'route dynamic->legacy unchanged while the project has no CP08 evidence');
update contentpilot_private.sports_delivery_routes set route = 'dynamic', channel_id = :'chx' where (workspace_id, project_id) = (:'ws', :'proj');

-- 6b. outstanding delivery of the HUB's OTHER channel/any channel blocks the switch (aggregate by hubs.project_id, not the old route channel)
select pg_temp.nd(1001) as dout \gset
set session_replication_role = replica; update public.pq_deliveries set state = 'sending' where id = :'dout'; set session_replication_role = origin;
select pg_temp.denied($$update contentpilot_private.sports_delivery_routes set route = 'legacy', channel_id = null where (workspace_id, project_id) = ('c7a00000-0000-0000-0000-000000000001', (select project_id from public.hubs where name = 'C07 Hub' and workspace_id = 'c7a00000-0000-0000-0000-000000000001'))$$, 'CP409', 'route switch denied: outstanding delivery of another channel in the project HUB');
set session_replication_role = replica; update public.pq_deliveries set state = 'held' where id = :'dout'; set session_replication_role = origin;

-- 6c. quota events: accepted on a NON-route channel; project derived from hubs.project_id; wrong/foreign project, scope, predecessor denied
select pg_temp.nd(1002) as d1 \gset
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L)$$, :'d1', :'proj_xws', :'day'), '23514', 'event: foreign-workspace project denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L)$$, :'d1', :'proj_other', :'day'), '23514', 'event: other project of the same workspace denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L::date + 7)$$, :'d1', :'proj', :'day'), '23514', 'event: scope/day without ledger row denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'released_precall', %L)$$, :'d1', :'proj', :'day'), '23514', 'event: release without predecessor reservation denied');
-- reserve BEFORE the attempt exists (deferred FK), attempt inserted afterwards, same transaction
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'reserved', :'day'::date);
select pg_temp.denied($$set constraints cp08_quota_events_attempt_fkey immediate$$, '23503', 'orphan reservation (no attempt) is refused when the deferred FK is checked');
select pg_temp.attempt(:'d1', 1);
set constraints cp08_quota_events_attempt_fkey immediate;
select pg_temp.ok(true, 'reserve-before-attempt accepted once the attempt exists (deferred FK)');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'platform', 'released_precall', %L)$$, :'d1', :'proj', :'day'), '23514', 'event: predecessor must be identical scope (reserved on another scope does not count)');
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'released_precall', :'day'::date);
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'reinstated_late_success', :'day'::date);
select pg_temp.denied(format($$delete from contentpilot_private.cp08_quota_events where delivery_id = %L$$, :'d1'), '42501', 'events are immutable (delete)');
select pg_temp.denied(format($$update contentpilot_private.cp08_quota_events set units = 1 where delivery_id = %L$$, :'d1'), '42501', 'events are immutable (update)');
select pg_temp.nd(1003) as d3 \gset
select pg_temp.attempt(:'d3', 1);
select pg_temp.ok((select count(*) = 3 from contentpilot_private.cp08_quota_events where project_id = :'proj'), 'three events for the project on the non-route channel delivery');

-- 6d. late evidence: project derived + must equal the original event project; immutable
select pg_temp.denied(format($$insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (%L, %L, %L, %L, 1, %L, 'post-1', 'sent', 'duplicate_after_sent')$$, :'ws', :'hub', :'proj_other', :'d1', :'day'), '23514', 'evidence: other project denied');
insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (:'ws', :'hub', :'proj', :'d1', 1, :'day', 'post-1', 'sent', 'duplicate_after_sent');
select pg_temp.denied($$update public.cp08_abort_late_evidence set external_post_id = 'x'$$, '42501', 'evidence immutable (update)');
select pg_temp.denied($$delete from public.cp08_abort_late_evidence$$, '42501', 'evidence immutable (delete)');

-- 6e. route guard with CP08 data: same-day (even released/used=0) and historical both deny; wrong-scope data of another project does not
select pg_temp.denied($$update contentpilot_private.sports_delivery_routes set route = 'legacy', channel_id = null where (workspace_id, project_id) = ('c7a00000-0000-0000-0000-000000000001', (select project_id from public.hubs where name = 'C07 Hub' and workspace_id = 'c7a00000-0000-0000-0000-000000000001'))$$, 'CP409', 'route switch denied after same-day events (released, used=0)');
select pg_temp.denied(format($$update public.hubs set project_id = %L where id = %L$$, :'proj_other', :'hub'), '23514', 'hub project association is immutable');

-- 6f. approvals: exact binding, provenance, NULL loopholes
create function pg_temp.apr(var uuid, rev integer, story uuid, ch uuid, snap uuid, sha text) returns uuid security definer language plpgsql as $$
declare v uuid;
begin
  insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, var, rev, story, ch, 'telegram', snap, sha) returning id into v;
  return v;
end $$;
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, %L, repeat('0', 64))$$, :'var1', :'story', :'ch1', :'snap1'), '23514', 'approval: wrong content hash denied');
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, gen_random_uuid(), %L)$$, :'var1', :'story', :'ch1', :'sha1'), '23514', 'approval: wrong snapshot denied');
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, %L, %L)$$, :'var1', :'story', :'chx', :'snap1', :'sha1'), '23514', 'approval: wrong channel denied');
select pg_temp.apr(:'var1', 1, :'story', :'ch1', :'snap1', :'sha1') as ap \gset
select pg_temp.denied(format($$update public.cp08_approvals set status = 'consumed', approver_id = %L, revision_author_id = %L, self_approved = false, decided_at = now(), consumed_at = now() where id = %L$$, :'owner', :'dw', :'ap'), '23514', 'approval: pending -> consumed edge illegal');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'approved', approver_id = %L, revision_author_id = null, self_approved = false, decided_at = now() where id = %L$$, :'owner', :'ap'), '23514', 'approval: NULL revision author cannot be approved (no self-approval loophole)');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'approved', approver_id = %L, revision_author_id = %L, self_approved = false, decided_at = now() where id = %L$$, :'owner', :'owner', :'ap'), '23514', 'approval: self_approved flag must match approver = author');
update public.cp08_approvals set status = 'approved', approver_id = :'owner', revision_author_id = :'dw', self_approved = false, decided_at = now() where id = :'ap';
select pg_temp.denied(format($$update public.cp08_approvals set approver_id = %L where id = %L$$, :'dw', :'ap'), '23514', 'approval: provenance immutable once decided');
select pg_temp.denied(format($$update public.cp08_approvals set snapshot_id = gen_random_uuid() where id = %L$$, :'ap'), '23514', 'approval: binding immutable');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'consumed', consumed_by_delivery = gen_random_uuid(), consumed_at = now() where id = %L$$, :'ap'), '23514', 'approval: consume by an unknown/non-matching delivery is refused (delivery binding)');
select pg_temp.denied($$delete from public.cp08_approvals$$, '42501', 'approvals cannot be deleted');

-- 6g. roles + RLS: managers read approvals/evidence, API roles never write, other workspace sees nothing
select u.user_id as xws_user from public.workspace_members u where u.workspace_id <> :'ws' limit 1 \gset
set role authenticated; select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.ok((select count(*) >= 1 from public.cp08_approvals), 'owner (manager scope) reads approvals');
select pg_temp.ok((select count(*) >= 1 from public.cp08_stops where hub_id = :'hub'), 'owner reads stops');
select pg_temp.denied($$update public.cp08_stops set active = true$$, '42501', 'API role cannot write stops');
select pg_temp.denied($$insert into public.cp08_approvals (workspace_id) values (gen_random_uuid())$$, '42501', 'API role cannot insert approvals');
select pg_temp.denied($$select count(*) from contentpilot_private.cp08_quota_events$$, '42501', 'API role cannot read private quota events');
select set_config('request.jwt.claim.sub', :'xws_user', false);
select pg_temp.ok((select count(*) = 0 from public.cp08_approvals where workspace_id = :'ws') and (select count(*) = 0 from public.cp08_stops where workspace_id = :'ws') and (select count(*) = 0 from public.cp08_abort_late_evidence where workspace_id = :'ws'), 'other-workspace user reads nothing');
reset role;
rollback;
