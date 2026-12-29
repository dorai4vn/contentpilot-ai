\set ON_ERROR_STOP on
-- CP08 phase 3 (design §5.3, §8, §9, §10, §19.3-4, §15: N-4/N-7/N-12/N-13/N-16/N-17, P-6/P-8 helper level, FQ-1/2/4 helper level, AT-3, C-4/C-7/C-8 helper/stop writer,
-- UX-06/07/08/09/14 server contracts; fixture ns c7a on committed CP07 data, runs after 99zd). Disposable database only; no network/provider/credential.
-- ONE transaction ending in ROLLBACK. Real race/deadlock sessions: tests/db/concurrency/cp08_phase3_stop_quota.sh. begin_send allow/races = phase 4, abort/reinstate = phase 5.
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
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
-- active revision only: a superseded revision makes the hook return deny:internal (H1 variant_not_active); random-uuid order turned that into a flake
select d.id as dl from public.pq_deliveries d join public.cv_variants v on (v.workspace_id, v.hub_id, v.id) = (d.workspace_id, d.hub_id, d.variant_id) where d.hub_id = :'hub' and d.channel_id = :'ch1' and v.active_revision = d.revision order by d.id limit 1 \gset
select count(*) as n_sent0 from public.pq_deliveries where state in ('sending', 'sent') \gset
select md5(p.prosrc) as send_md5 from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure \gset
select md5(p.prosrc) as rel_md5 from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure \gset
select md5(p.prosrc) as begin_md5 from pg_proc p where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure \gset
select count(*) as n_cv_ledger from contentpilot_private.cv_budget_ledgers \gset
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 P3 group') returning id as grp \gset
insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values (:'ws', :'hub', :'grp', :'ch1');
select pg_temp.ok((select count(*) = 1 from public.cp08_stops where scope_kind = 'group' and scope_id = :'grp'), 'fixtures: group + its seeded stop row');

-- A. catalog / ACL / hooks ----------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select count(*) = 5 and bool_and(p.prosecdef) and bool_and(p.proconfig = array['search_path=""']) from pg_proc p where p.pronamespace = 'public'::regnamespace
    and p.proname in ('cp08_set_stop', 'cp08_clear_stop', 'cp08_effective_stop', 'cp08_set_channel_automation', 'cp08_set_channel_automation_bulk')), 'A1 five phase-3 RPCs: SECURITY DEFINER, search_path pinned');
select pg_temp.ok((select bool_and(has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0))
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cp08_set_stop', 'cp08_clear_stop', 'cp08_effective_stop', 'cp08_set_channel_automation', 'cp08_set_channel_automation_bulk')),
  'A2 authenticated executes; no anon/PUBLIC/service_role');
select pg_temp.ok(count(*) = 5 and not bool_or(has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute')
      or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)), 'A3 quota helper / stop writer / config core are private (no API role, no PUBLIC)')
  from pg_proc p where p.pronamespace = 'contentpilot_private'::regnamespace and p.proname in ('cp08_stop_write', 'cp08_channel_config_apply', 'cp08_fn12_used', 'cp08_legacy_claims', 'cp08_quota_reserve');
select pg_temp.ok(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed' and contentpilot_private.pq_release_authorization(gen_random_uuid()) = 'deny:cp08_not_installed'
    and (select md5(p.prosrc) = :'send_md5' from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure)
    and (select md5(p.prosrc) = :'rel_md5' from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure), 'A4 BOTH hooks are still the exact DENY stubs');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace in ('public'::regnamespace, 'contentpilot_private'::regnamespace) and p.proname = 'x_no_such_fn' -- phase 5 adds precall/abort (asserted in 99zg)
    or (p.proname = 'pq_begin_send' and p.prosrc ~ 'cp08_quota_reserve')), 'A5 no precall/abort exists and begin_send does not call the quota helper (no authorization hookup)');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cp08_set_stop', 'cp08_clear_stop', 'cp08_set_channel_automation', 'cp08_set_channel_automation_bulk')
    and p.prosrc ~* '(service_role|credential|token|password)'), 'A6 no service-role/credential reference in the writers');

-- B. stop set/clear (OD-3) ---------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'viewer'); set role authenticated;
select pg_temp.denied(format($q$select public.cp08_set_stop('channel', %L, 1, 'incident')$q$, :'ch1'), '42501', 'B1 viewer cannot set a stop');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format($q$select public.cp08_set_stop('channel', %L, 1, 'incident')$q$, :'ch1'), '42501', 'B2 stranger cannot set a stop');
select pg_temp.denied($q$select public.cp08_set_stop('channel', gen_random_uuid(), 1, 'incident')$q$, '42501', 'B3 unknown scope = same 42501 (no existence oracle)');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format($q$select public.cp08_set_stop('hub', %L, 1, 'incident')$q$, :'hub'), '42501', 'B4 delivery worker cannot set a stop');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format($q$select public.cp08_set_stop('bogus', %L, 1, null)$q$, :'hub'), '22023', 'B5 bad scope kind');
select pg_temp.denied(format($q$select public.cp08_set_stop('hub', %L, 0, null)$q$, :'hub'), '22023', 'B6 bad expected version');
select pg_temp.denied(format($q$select public.cp08_set_stop('hub', %L, 1, 'free text')$q$, :'hub'), '22023', 'B7 reason must be an enum code');
select pg_temp.denied(format($q$select public.cp08_set_stop('group', %L, 1, null)$q$, :'ch1'), '42501', 'B8 scope kind/id mismatch (a channel id as group) = 42501');
select public.cp08_set_stop('hub', :'hub', 1, 'incident') ->> 'result' as r1 \gset
select pg_temp.ok(:'r1' = 'stopped' and (select active and version = 2 and set_by = :'mgr'::uuid from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub'), 'B9 manager sets the HUB stop: active, version 2, set_by recorded');
select public.cp08_set_stop('hub', :'hub', 1, 'incident') ->> 'result' = 'conflict' as rpc1 \gset
select pg_temp.ok(:'rpc1' and (select version from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub') = 2, 'B10 stale expected version => conflict, no write');
select public.cp08_set_stop('hub', :'hub', 2, 'incident') ->> 'result' = 'unchanged' as rpc2 \gset
select pg_temp.ok(:'rpc2' and (select version from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub') = 2, 'B11 already active => unchanged, no version bump');
select pg_temp.ok(public.cp08_set_stop('group', :'grp', 1, 'maintenance') ->> 'result' = 'stopped' and public.cp08_set_stop('channel', :'ch1', 1, 'other') ->> 'result' = 'stopped', 'B12 manager sets group and channel stops');
reset role;
select pg_temp.ok((select count(*) = 3 from contentpilot_private.cp08_audit_log where action = 'stop_set' and hub_id = :'hub'), 'B13 one audit row per transition');
set role authenticated;
-- OD-3 clear
select pg_temp.denied(format($q$select public.cp08_clear_stop('hub', %L, 2)$q$, :'hub'), '42501', 'B14 manager CANNOT clear a HUB stop (Owner only)');
select pg_temp.denied(format($q$select public.cp08_clear_stop('group', %L, 2)$q$, :'grp'), '42501', 'B15 manager CANNOT clear a group stop (Owner only)');
select pg_temp.ok((select active from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub') and (select active from public.cp08_stops where scope_kind = 'group' and scope_id = :'grp'), 'B16 refused clears changed nothing');
select pg_temp.ok(public.cp08_clear_stop('channel', :'ch1', 1) ->> 'result' = 'conflict', 'B17 channel clear with a stale version => conflict');
select pg_temp.ok(public.cp08_effective_stop(:'ch1') ->> 'code' = 'stopped_hub', 'B18 effective stop: HUB wins, channel stop still set');
select public.cp08_clear_stop('channel', :'ch1', 2) ->> 'result' = 'cleared' as rpc3 \gset
select pg_temp.ok(:'rpc3' and not (select active from public.cp08_stops where scope_kind = 'channel' and scope_id = :'ch1'), 'B19 manager clears the CHANNEL stop in his scope');
select pg_temp.ok(public.cp08_effective_stop(:'ch1') ->> 'code' = 'stopped_hub' and (public.cp08_effective_stop(:'ch1') ->> 'channel')::boolean = false,
  'B20 UX-14/N-12: the channel stop is cleared but the inherited HUB stop STILL denies (no ancestor override)');
select pg_temp.ok(public.cp08_effective_stop(:'chx') ->> 'code' = 'stopped_hub', 'B21 the sibling channel is stopped by the HUB stop too');
reset role; select pg_temp.as_user(:'owner'); set role authenticated;
select pg_temp.ok(public.cp08_clear_stop('hub', :'hub', 2) ->> 'result' = 'cleared', 'B22 Owner clears the HUB stop');
select pg_temp.ok(public.cp08_effective_stop(:'ch1') ->> 'code' = 'stopped_group', 'B23 after the HUB clear the GROUP stop still denies the channel (N-12)');
select pg_temp.ok(public.cp08_clear_stop('group', :'grp', 2) ->> 'result' = 'cleared' and public.cp08_effective_stop(:'ch1') ->> 'code' is null and public.cp08_effective_stop(:'chx') ->> 'code' is null, 'B24 Owner clears the group: nothing stops any more');
reset role;
select pg_temp.ok((select count(*) = 3 from contentpilot_private.cp08_audit_log where action = 'stop_cleared' and hub_id = :'hub')
    and (select bool_and(contentpilot_private.cp08_detail_ok(detail)) from contentpilot_private.cp08_audit_log where hub_id = :'hub'), 'B25 clears audited; audit detail is enum scalars only (canary-free)');
-- missing stop state denies (never "no stop")
alter table public.cp08_stops disable trigger cp08_stops_no_delete;
delete from public.cp08_stops where scope_kind = 'channel' and scope_id = :'chx';
alter table public.cp08_stops enable trigger cp08_stops_no_delete;
select pg_temp.as_user(:'owner'); set role authenticated;
select pg_temp.ok(public.cp08_effective_stop(:'chx') ->> 'code' = 'stop_state_missing', 'B26 N-7/C-7: a missing stop row => stop_state_missing (fail closed), never "no stop"');
select pg_temp.denied(format($q$select public.cp08_set_stop('channel', %L, 1, null)$q$, :'chx'), '42501', 'B27 a missing row cannot be created through the RPC');
reset role;

-- C. Channel Automation configuration (UX-06..09/14, N-16/N-17) -------------------------------------------------------------------------------
select pg_temp.as_user(:'viewer'); set role authenticated;
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"participates":true}')$q$, :'ch1'), '42501', 'C1 viewer cannot configure');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"participates":true}')$q$, :'ch1'), '42501', 'C2 stranger cannot configure');
select pg_temp.as_user(:'mgr');
select pg_temp.ok((select count(*) = 0 from public.cp08_channel_automation where channel_id = :'ch1'), 'C3 absent row = unconfigured (Off / not participating)');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"nope":1}')$q$, :'ch1'), '22023', 'C4 unknown key refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"configured_mode":"semi"}')$q$, :'ch1'), '22023', 'C5 semi without participation refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"participates":"true"}')$q$, :'ch1'), '22023', 'C6 wrong JSON type refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"daily_quota":121}')$q$, :'ch1'), '22023', 'C7 quota above the FN12 range refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"min_gap_minutes":4}')$q$, :'ch1'), '22023', 'C8 gap below 5 refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"window_start_min":600}')$q$, :'ch1'), '22023', 'C9 half a window refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"window_start_min":900,"window_end_min":600}')$q$, :'ch1'), '22023', 'C10 inverted window refused');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, null, '{"days_mask":128}')$q$, :'ch1'), '22023', 'C11 days mask out of range refused');
select pg_temp.ok(public.cp08_set_channel_automation(:'ch1', 1, '{"participates":true}') ->> 'result' = 'conflict', 'C13 a version for a row that does not exist => conflict');
select public.cp08_set_channel_automation(:'ch1', null, '{"participates":true,"configured_mode":"semi","window_start_min":540,"window_end_min":1080,"days_mask":127,"min_gap_minutes":30,"daily_quota":5}') ->> 'result' as c1 \gset
select pg_temp.ok(:'c1' = 'created' and (select version = 1 and configured_mode = 'semi' and participates and updated_by = :'mgr'::uuid from public.cp08_channel_automation where channel_id = :'ch1'), 'C14 manager creates a Semi configuration (version 1)');
select pg_temp.ok(public.cp08_set_channel_automation(:'ch1', null, '{"daily_quota":9}') ->> 'result' = 'conflict', 'C15 creating again without the version => conflict (no silent overwrite)');
select public.cp08_set_channel_automation(:'ch1', 1, '{"daily_quota":5}') ->> 'result' = 'unchanged' as rpc4 \gset
select pg_temp.ok(:'rpc4' and (select version from public.cp08_channel_automation where channel_id = :'ch1') = 1, 'C16 identical patch => unchanged, no version bump');
select public.cp08_set_channel_automation(:'ch1', 1, '{"daily_quota":7}') ->> 'result' = 'updated' as rpc5 \gset
select pg_temp.ok(:'rpc5' and (select version = 2 and daily_quota = 7 and min_gap_minutes = 30 from public.cp08_channel_automation where channel_id = :'ch1'), 'C17 patch keeps the omitted fields, version +1');
select pg_temp.ok(public.cp08_set_channel_automation(:'ch1', 1, '{"daily_quota":8}') ->> 'result' = 'conflict', 'C18 stale version => conflict, no write');
-- OD-1: Auto / persistent opt-in is an explicit Owner act; timed FN12 windows are untouched
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, 2, '{"configured_mode":"auto"}')$q$, :'ch1'), '42501', 'C19 a manager cannot enter Auto');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, 2, '{"configured_mode":"auto","auto_persistent_opt_in":true}')$q$, :'ch1'), '42501', 'C20 a manager cannot opt in to persistent Auto');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, 2, '{"auto_persistent_opt_in":true}')$q$, :'ch1'), '22023', 'C21 persistent opt-in without Auto is invalid (even before the role check order matters)');
reset role; select pg_temp.as_user(:'owner'); set role authenticated;
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, 2, '{"auto_persistent_opt_in":true}')$q$, :'ch1'), '22023', 'C22 Owner: opt-in needs Auto first (no implicit Auto)');
select public.cp08_set_channel_automation(:'ch1', 2, '{"configured_mode":"auto"}') ->> 'result' = 'updated' as rpc6 \gset
select pg_temp.ok(:'rpc6' and (select configured_mode = 'auto' and not auto_persistent_opt_in from public.cp08_channel_automation where channel_id = :'ch1'), 'C23 Owner sets timed-style Auto: no persistent opt-in implied');
select public.cp08_set_channel_automation(:'ch1', 3, '{"auto_persistent_opt_in":true}') ->> 'result' = 'updated' as rpc7 \gset
select pg_temp.ok(:'rpc7' and (select auto_persistent_opt_in from public.cp08_channel_automation where channel_id = :'ch1'), 'C24 Owner opts in to persistent Auto explicitly');
reset role; select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(public.cp08_set_channel_automation(:'ch1', 4, '{"daily_quota":6}') ->> 'result' = 'updated', 'C25 a manager may still tune the non-Auto fields of an Auto channel');
select public.cp08_set_channel_automation(:'ch1', 5, '{"configured_mode":"semi","auto_persistent_opt_in":false}') ->> 'result' = 'updated' as rpc26 \gset
select pg_temp.ok(:'rpc26'
    and (select configured_mode = 'semi' and not auto_persistent_opt_in from public.cp08_channel_automation where channel_id = :'ch1'), 'C26 a manager may LOWER Auto -> Semi and drop the opt-in');
select pg_temp.ok(public.cp08_set_channel_automation(:'ch1', 6, '{"participates":false,"configured_mode":"off"}') ->> 'result' = 'updated', 'C27 a manager disables participation (fail closed direction)');
reset role;
select pg_temp.ok((select count(*) >= 5 and bool_and(detail ? 'channel_id' and not (detail::text ~* '(token|secret|password|http|content)')) from contentpilot_private.pq_audit_log where action = 'cp08_channel_config_set' and hub_id = :'hub'),
  'C28 each write audited with ids/enum scalars only (no content, no secret)');
select pg_temp.ok((select count(*) = 0 from public.cp08_channel_automation where channel_id = :'chx'), 'C29 no other channel row appeared; no channel CRUD / credential touched by config');
-- bulk
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.denied($q$select public.cp08_set_channel_automation_bulk('{}'::jsonb)$q$, '22023', 'C30 bulk needs an array');
select pg_temp.denied($q$select public.cp08_set_channel_automation_bulk('[]'::jsonb)$q$, '22023', 'C31 bulk needs 1..50 items');
select pg_temp.denied($q$select public.cp08_set_channel_automation_bulk('[{"channel_id":"not-a-uuid"}]'::jsonb)$q$, '22023', 'C32 malformed item => generic 22023');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation_bulk((select jsonb_agg(jsonb_build_object('channel_id', %L, 'config', '{}'::jsonb)) from generate_series(1, 51)))$q$, :'ch1'), '22023', 'C33 more than 50 items refused');
-- UX-09: audit baseline (DB owner) before the first valid bulk, then back to the same manager
reset role;
select count(*) filter (where detail ->> 'channel_id' = :'chx') as a0x, count(*) filter (where detail ->> 'channel_id' = :'ch1') as a0c, count(*) as a0t
  from contentpilot_private.pq_audit_log where action = 'cp08_channel_config_set' and hub_id = :'hub' \gset
select pg_temp.as_user(:'mgr'); set role authenticated;
select public.cp08_set_channel_automation_bulk(jsonb_build_array(
    jsonb_build_object('channel_id', :'chx', 'expected_version', null, 'config', '{"participates":true,"configured_mode":"semi","daily_quota":3}'::jsonb),
    jsonb_build_object('channel_id', :'chx', 'expected_version', null, 'config', '{"participates":true,"configured_mode":"semi","daily_quota":3}'::jsonb),
    jsonb_build_object('channel_id', :'ch1', 'expected_version', 1, 'config', '{"daily_quota":9}'::jsonb),
    jsonb_build_object('channel_id', gen_random_uuid(), 'expected_version', null, 'config', '{"participates":true}'::jsonb),
    jsonb_build_object('config', '{}'::jsonb))) as bres \gset
select pg_temp.ok((select jsonb_array_length(:'bres'::jsonb -> 'items') = 5), 'C34 bulk returns one result per item');
select pg_temp.ok((select count(*) filter (where i ->> 'result' = 'created' and i ->> 'channel_id' = :'chx') = 1
      and count(*) filter (where i ->> 'result' = 'conflict' and i ->> 'channel_id' = :'ch1') = 1 and count(*) filter (where i ->> 'reason' = 'not_allowed') = 1
      and count(*) filter (where i ->> 'reason' = 'invalid_item') = 2 from jsonb_array_elements(:'bres'::jsonb -> 'items') i),
  'C35 per-target outcomes: created, version conflict, unknown channel = not_allowed, duplicate/no-id item = invalid_item; no all-or-nothing leak');
select pg_temp.ok((select configured_mode = 'semi' and version = 1 from public.cp08_channel_automation where channel_id = :'chx')
    and (select version = 7 and daily_quota = 6 from public.cp08_channel_automation where channel_id = :'ch1'), 'C36 the conflicting/refused items changed nothing');
-- UX-09: audit delta of the first bulk (read as DB owner)
reset role;
select count(*) filter (where detail ->> 'channel_id' = :'chx') as a1x, count(*) filter (where detail ->> 'channel_id' = :'ch1') as a1c, count(*) as a1t
  from contentpilot_private.pq_audit_log where action = 'cp08_channel_config_set' and hub_id = :'hub' \gset
select pg_temp.ok(:'a1x'::int - :'a0x'::int = 1 and :'a1c'::int - :'a0c'::int = 0 and :'a1t'::int - :'a0t'::int = 1
    and (select actor_id = :'mgr'::uuid and detail ->> 'version' = '1' and not (detail::text ~* '(token|secret|password|http|content)') from contentpilot_private.pq_audit_log
         where action = 'cp08_channel_config_set' and hub_id = :'hub' and detail ->> 'channel_id' = :'chx' order by id desc limit 1),
  'C36a UX-09: first bulk audits exactly the one created target (chx, actor = manager); duplicate, conflict, unknown and invalid items have no audit');
select pg_temp.as_user(:'mgr'); set role authenticated;
-- UX-09: baseline (DB owner) before the second bulk, then back to the same manager
reset role;
select count(*) filter (where detail ->> 'channel_id' = :'chx') as a1x, count(*) filter (where detail ->> 'channel_id' = :'ch1') as a1c, count(*) as a1t
  from contentpilot_private.pq_audit_log where action = 'cp08_channel_config_set' and hub_id = :'hub' \gset
select pg_temp.as_user(:'mgr'); set role authenticated;
select public.cp08_set_channel_automation_bulk(jsonb_build_array(
    jsonb_build_object('channel_id', :'chx', 'expected_version', 1, 'config', '{"configured_mode":"auto"}'::jsonb),
    jsonb_build_object('channel_id', :'ch1', 'expected_version', 7, 'config', '{"daily_quota":9}'::jsonb))) as bres2 \gset
select pg_temp.ok((select count(*) filter (where i ->> 'reason' = 'not_allowed' and i ->> 'channel_id' = :'chx') = 1 and count(*) filter (where i ->> 'result' = 'updated' and i ->> 'channel_id' = :'ch1') = 1
    from jsonb_array_elements(:'bres2'::jsonb -> 'items') i) and (select configured_mode = 'semi' from public.cp08_channel_automation where channel_id = :'chx'),
  'C36b per-target authorization: a manager cannot move one target to Auto while the other target in the same bulk still applies');
-- UX-09: audit delta of the second bulk (read as DB owner; same actor restored below)
reset role;
select count(*) filter (where detail ->> 'channel_id' = :'chx') as b2x, count(*) filter (where detail ->> 'channel_id' = :'ch1') as b2c, count(*) as b2t
  from contentpilot_private.pq_audit_log where action = 'cp08_channel_config_set' and hub_id = :'hub' \gset
select pg_temp.ok(:'b2x'::int - :'a1x'::int = 0 and :'b2c'::int - :'a1c'::int = 1 and :'b2t'::int - :'a1t'::int = 1
    and (select actor_id = :'mgr'::uuid and detail ->> 'version' = '8' and detail ->> 'mode' = 'off' from contentpilot_private.pq_audit_log
         where action = 'cp08_channel_config_set' and hub_id = :'hub' and detail ->> 'channel_id' = :'ch1' order by id desc limit 1),
  'C36c UX-09: second bulk audits exactly the one accepted target (ch1, actor = manager, safe detail); the refused Auto target has no audit');
reset role;
-- no channel/credential/CRUD surface and no duplicate channel table
select pg_temp.ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cp08_channel_automation' and column_name ~* '(token|secret|credential|name|target)'), 'C37 config table carries no channel metadata or credential columns');

-- D. quota helper: atomic multi-scope + FN12 merged cap -----------------------------------------------------------------------------------
select pg_temp.as_user(:'owner'); set role authenticated;
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx') as v0 \gset
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
select (clock_timestamp() at time zone 'Asia/Dubai')::date as day \gset
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'off', 3)
  on conflict (workspace_id, project_id) do update set daily_quota = 3, destination_id = excluded.destination_id;
-- OD-4: explicit HUB + platform caps for this disposable fixture (a real tenant has none => deny); large so FN12 / channel stay binding in D1..D13
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 50 union all select :'ws'::uuid, :'hub'::uuid, 'platform', d.platform, 50 from public.pq_deliveries d where d.id = :'dl';
-- fixture: ch1 participates with quota 2; attempts 90/91 are the charged ones, 92+ are refused probes of the same delivery
update public.cp08_channel_automation set participates = true, configured_mode = 'semi', daily_quota = 2, version = version + 1 where channel_id = :'ch1';
select (contentpilot_private.cp08_quota_reserve(:'dl', 90) ->> 'ok')::boolean as r1 \gset
select pg_temp.ok(:'r1' and (select count(*) = 4 and bool_and(used = 1) from contentpilot_private.cp08_quota_ledger where workspace_id = :'ws' and dubai_day = :'day')
    and (select count(*) = 4 and bool_and(kind = 'reserved') from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = 90),
  'D1 N-4/FQ-1: one attempt = ONE unit on channel, platform, HUB and project-day scopes + 4 exact events (delivery, attempt, scope, Dubai day)');
select pg_temp.ok((select cap = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1')
    and (select cap = 3 from contentpilot_private.cp08_quota_ledger where scope_kind = 'fn12_project_day' and dubai_day = :'day' and project_id = :'proj'), 'D2 effective cap = min(channel config, FN12 daily_quota) per scope');
select contentpilot_private.cp08_quota_reserve(:'dl', 90) ->> 'result' as again \gset
select pg_temp.ok(:'again' = 'already_reserved' and (select bool_and(used = 1) from contentpilot_private.cp08_quota_ledger where workspace_id = :'ws' and dubai_day = :'day')
    and (select count(*) = 4 from contentpilot_private.cp08_quota_events where delivery_id = :'dl'), 'D3 FQ-2: the same attempt is never charged twice (idempotent, no extra event)');
select (contentpilot_private.cp08_quota_reserve(:'dl', 91) ->> 'ok')::boolean as r4 \gset
select pg_temp.ok(:'r4' and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1'), 'D4 a retry (new attempt) costs one more unit');
select contentpilot_private.cp08_quota_reserve(:'dl', 92) as full \gset
select pg_temp.ok(:'full'::jsonb ->> 'code' = 'quota_exhausted' and not (:'full'::jsonb ->> 'ok')::boolean, 'D5 channel cap (2) reached => quota_exhausted');
select pg_temp.ok((select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'fn12_project_day' and dubai_day = :'day')
    and (select count(*) = 8 from contentpilot_private.cp08_quota_events where dubai_day = :'day') and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no >= 92),
  'D6 AT-3: the refused reservation left NO partial write (scopes and events identical)');
-- partial failure: the channel scope has room, a LATER scope (project-day) does not => whole reservation rolled back
update public.cp08_channel_automation set daily_quota = 9, version = version + 1 where channel_id = :'ch1';
update contentpilot_private.sports_automation_modes set daily_quota = 2 where (workspace_id, project_id) = (:'ws', :'proj');
select contentpilot_private.cp08_quota_reserve(:'dl', 92) ->> 'code' as pf \gset
select pg_temp.ok(:'pf' = 'quota_exhausted' and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1')
    and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no >= 92),
  'D7 FQ-4: FN12 daily_quota lowered to 2 denies although the channel config (9) has room: the effective cap is the minimum');
-- legacy claim rows of ANY destination of the project count toward the same cap (no reset by a route/destination change)
update contentpilot_private.sports_automation_modes set daily_quota = 3 where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok(contentpilot_private.cp08_fn12_used(:'ws', :'proj', :'day') = 2, 'D8 merged usage = CP08 attempts (2) + legacy rows (0)');
set session_replication_role = replica;
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now(), now() + interval '1 hour') returning id as win \gset
insert into contentpilot_private.sports_auto_publish_deliveries (window_id, request_id, slot, state) values (:'win', gen_random_uuid(), 0, 'failed');
set session_replication_role = origin;
select pg_temp.ok(contentpilot_private.cp08_fn12_used(:'ws', :'proj', :'day') = 3, 'D9 N-17: a legacy claim row (even a failed one) is counted in the project-day usage');
select contentpilot_private.cp08_quota_reserve(:'dl', 92) ->> 'code' as lg \gset
select pg_temp.ok(:'lg' = 'quota_exhausted' and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'fn12_project_day' and dubai_day = :'day')
    and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'hub' and dubai_day = :'day')
    and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1') and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no >= 92),
  'D10 AT-3: 2 CP08 + 1 legacy = cap 3 denies at the project-day scope AFTER the channel scope (room 1) was incremented: the whole reservation rolled back, no event, legacy table never written');
select pg_temp.ok((select count(*) = 1 from contentpilot_private.sports_auto_publish_deliveries where window_id = :'win'), 'D11 FN12 claim rows unchanged (no cross-write, no double count)');
-- fail closed on configuration
update public.cp08_channel_automation set participates = false, configured_mode = 'off', version = version + 1 where channel_id = :'ch1';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 95) ->> 'code' = 'quota_exhausted', 'D12 non-participating channel => denied (fail closed)');
update public.cp08_channel_automation set participates = true, daily_quota = 0, version = version + 1 where channel_id = :'ch1';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 95) ->> 'code' = 'quota_exhausted', 'D13 channel quota 0 => denied');
update public.cp08_channel_automation set daily_quota = 9, version = version + 1 where channel_id = :'ch1';
delete from contentpilot_private.sports_automation_modes where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 95) ->> 'code' = 'quota_exhausted', 'D14 missing FN12 mode row (no daily_quota) => denied (fail closed)');
select pg_temp.denied($q$select contentpilot_private.cp08_quota_reserve(gen_random_uuid(), 1)$q$, '22023', 'D15 unknown delivery => hard error');
select pg_temp.denied(format($q$select contentpilot_private.cp08_quota_reserve(%L, 0)$q$, :'dl'), '22023', 'D16 bad attempt number');
-- API roles cannot reach the helper or the ledger
set role authenticated;
select pg_temp.denied(format($q$select contentpilot_private.cp08_quota_reserve(%L, 99)$q$, :'dl'), '42501', 'D17 authenticated cannot call the quota helper');
select pg_temp.denied($q$select * from contentpilot_private.cp08_quota_ledger$q$, '42501', 'D18 authenticated cannot read the ledger');
reset role;
select pg_temp.ok((select count(*) = :n_cv_ledger from contentpilot_private.cv_budget_ledgers), 'D19 N-16/FQ-2: source/variant (CP06 budget) ledger untouched by every quota call');
-- OD-4 configured HUB / platform caps (fail closed, each independently binding)
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'off', 10);
update public.cp08_channel_automation set participates = true, configured_mode = 'semi', daily_quota = 9, version = version + 1 where channel_id = :'ch1';
select pg_temp.denied($q$insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values (gen_random_uuid(), gen_random_uuid(), 'hub', null, 5)$q$, '23503', 'D20 cap row needs an existing (workspace, hub) (cross-tenant/unknown HUB refused)');
select pg_temp.denied(format($q$insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values (%L, %L, 'hub', 'telegram', 5)$q$, :'ws', :'hub'), '23514', 'D21 scope/platform typing enforced');
select pg_temp.denied(format($q$insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values (%L, %L, 'hub', null, 5)$q$, :'ws', :'hub'), '23505', 'D22 one cap row per HUB/platform scope');
delete from contentpilot_private.cp08_quota_caps where scope_kind = 'hub' and hub_id = :'hub';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 96) ->> 'code' = 'quota_exhausted' and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = 96),
  'D23 N-7: missing HUB cap => denied, no write (platform cap present)');
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values (:'ws', :'hub', 'hub', null, 50);
delete from contentpilot_private.cp08_quota_caps where scope_kind = 'platform' and hub_id = :'hub';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 96) ->> 'code' = 'quota_exhausted' and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = 96),
  'D24 N-7: missing platform cap => denied, no write (HUB cap present)');
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) select :'ws'::uuid, :'hub'::uuid, 'platform', d.platform, 50 from public.pq_deliveries d where d.id = :'dl';
update contentpilot_private.cp08_quota_caps set daily_cap = 2 where scope_kind = 'hub' and hub_id = :'hub';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 96) ->> 'code' = 'quota_exhausted' and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'hub' and dubai_day = :'day')
    and (select used = 2 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1') and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = 96),
  'D25 HUB cap (2) binds although FN12 (10), platform (50) and channel (9) have room; whole reservation rolled back');
update contentpilot_private.cp08_quota_caps set daily_cap = 50 where scope_kind = 'hub' and hub_id = :'hub';
update contentpilot_private.cp08_quota_caps set daily_cap = 2 where scope_kind = 'platform' and hub_id = :'hub';
select pg_temp.ok(contentpilot_private.cp08_quota_reserve(:'dl', 96) ->> 'code' = 'quota_exhausted' and (select count(*) = 0 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = 96),
  'D26 platform cap (2) binds independently of the HUB cap (50)');
update contentpilot_private.cp08_quota_caps set daily_cap = 9 where hub_id = :'hub';
-- separate statement: same-statement subselects would read the pre-reserve snapshot
select contentpilot_private.cp08_quota_reserve(:'dl', 96) ->> 'result' as r27 \gset
select pg_temp.ok(:'r27' = 'reserved'
    and (select cap = 9 from contentpilot_private.cp08_quota_ledger where scope_kind = 'hub' and dubai_day = :'day') and (select cap = 9 from contentpilot_private.cp08_quota_ledger where scope_kind = 'platform' and dubai_day = :'day')
    and (select cap = 9 from contentpilot_private.cp08_quota_ledger where scope_kind = 'channel' and dubai_day = :'day' and channel_id = :'ch1') and (select cap = 10 from contentpilot_private.cp08_quota_ledger where scope_kind = 'fn12_project_day' and dubai_day = :'day'),
  'D27 all caps configured => reserved; each scope cap = min(its configured cap, FN12)');
set role authenticated;
select pg_temp.denied($q$select * from contentpilot_private.cp08_quota_caps$q$, '42501', 'D28 authenticated cannot read or write the cap table');
reset role;

-- E. regression pins -------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select md5(p.prosrc) = :'begin_md5' from pg_proc p where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure)
    and (select md5(p.prosrc) = :'send_md5' from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure)
    and (select md5(p.prosrc) = :'rel_md5' from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure), 'E1 begin_send and BOTH hook bodies unchanged by phase 3');
select pg_temp.ok((select count(*) = :n_sent0 from public.pq_deliveries where state in ('sending', 'sent')), 'E2 no send happened during this suite (no allow path exists)');
rollback;
