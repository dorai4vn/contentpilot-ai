\set ON_ERROR_STOP on
-- CP08 Phase 7.1-A: public.cp08_read_effective_state (additive, SELECT-only, informational). Fixture ns c7a on committed CP07 data (after 99zh).
-- Disposable database only; ONE transaction ending in ROLLBACK; scenarios isolated with savepoints; fixture switches only, never a real send/network/provider.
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
-- the item of channel ch1 as the CURRENT role/user
create function pg_temp.es(ch uuid) returns jsonb language sql as $$
  select i from jsonb_array_elements(public.cp08_read_effective_state(current_setting('cp08t.ws')::uuid, current_setting('cp08t.hub')::uuid, array[ch])->'items') i $$;
-- parity: the existing read-only release preflight (same checks as the send hook, no quota/consume/audit) for the same channel, run as the table owner
create function pg_temp.rel() returns text language sql as $$ select contentpilot_private.pq_release_authorization(current_setting('cp08t.dl')::uuid) $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
-- active revision only: a superseded revision makes the hook return deny:internal (H1 variant_not_active); random-uuid order turned that into a flake
select d.id as dl, d.platform as plat from public.pq_deliveries d join public.cv_variants v on (v.workspace_id, v.hub_id, v.id) = (d.workspace_id, d.hub_id, d.variant_id) where d.hub_id = :'hub' and d.channel_id = :'ch1' and v.active_revision = d.revision order by d.id limit 1 \gset
select set_config('cp08t.ws', :'ws', false), set_config('cp08t.hub', :'hub', false), set_config('cp08t.dl', :'dl', false);
select md5(p.prosrc) as auth_md5 from pg_proc p where p.oid = 'contentpilot_private.cp08_authorize(uuid,boolean)'::regprocedure \gset
select md5(p.prosrc) as quota_md5 from pg_proc p where p.oid = 'contentpilot_private.cp08_quota_reserve(uuid,integer)'::regprocedure \gset

-- fixture (disposable): enabled gate, dynamic route, semi project mode (quota 5), caps 50, ch1 participates semi quota 3, no stops
select pg_temp.as_user(:'owner'); set role authenticated;
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx') as v0 \gset
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
update public.hubs set inert = false where id = :'hub';
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', true) on conflict (workspace_id, hub_id) do update set send_enabled = true;
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'semi', 5)
  on conflict (workspace_id, project_id) do update set mode = 'semi', daily_quota = 5, destination_id = excluded.destination_id;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 50 union all select :'ws'::uuid, :'hub'::uuid, 'platform', :'plat', 50;
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota) values (:'ws', :'hub', :'ch1', true, 'semi', 3)
  on conflict (channel_id) do update set participates = true, configured_mode = 'semi', daily_quota = 3, version = public.cp08_channel_automation.version + 1;
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 7.1A group') returning id as grp \gset
insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values (:'ws', :'hub', :'grp', :'ch1');

-- A. catalog / ACL ------------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""'] and has_function_privilege('authenticated', p.oid, 'execute')
      and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)
    from pg_proc p where p.oid = 'public.cp08_read_effective_state(uuid,uuid,uuid[])'::regprocedure), 'A1 SECURITY DEFINER STABLE, search_path pinned, authenticated only (no anon/PUBLIC/service_role)');
select pg_temp.ok((select md5(p.prosrc) = :'auth_md5' from pg_proc p where p.oid = 'contentpilot_private.cp08_authorize(uuid,boolean)'::regprocedure)
    and (select md5(p.prosrc) = :'quota_md5' from pg_proc p where p.oid = 'contentpilot_private.cp08_quota_reserve(uuid,integer)'::regprocedure), 'A2 cp08_authorize / cp08_quota_reserve untouched');
select pg_temp.ok((select p.prosrc !~* '(insert |update |delete |quota_reserve|cp08_authorize|set_config|service_role|for update)' from pg_proc p where p.oid = 'public.cp08_read_effective_state(uuid,uuid,uuid[])'::regprocedure),
  'A3 body: no write / reserve / authorize / lock / service-role reference');

-- B. negative permission / shape ---------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'stranger'); set role authenticated;
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, array[%L]::uuid[])$q$, :'ws', :'hub', :'ch1'), '42501', 'B1 outsider denied');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, gen_random_uuid(), array[%L]::uuid[])$q$, :'ws', :'ch1'), '42501', 'B2 unknown HUB = same 42501');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(gen_random_uuid(), %L, array[%L]::uuid[])$q$, :'hub', :'ch1'), '42501', 'B3 wrong workspace = 42501');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, array[%L, gen_random_uuid()]::uuid[])$q$, :'ws', :'hub', :'ch1'), '42501', 'B4 mixed known + unknown channel id = 42501, nothing returned');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(NULL, %L, array[%L]::uuid[])$q$, :'hub', :'ch1'), '42501', 'B5 NULL workspace');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, NULL)$q$, :'ws', :'hub'), '22023', 'B6 NULL ids');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, '{}'::uuid[])$q$, :'ws', :'hub'), '22023', 'B7 empty ids');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, array[%L, %L]::uuid[])$q$, :'ws', :'hub', :'ch1', :'ch1'), '22023', 'B8 duplicate ids');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, array[%L, NULL]::uuid[])$q$, :'ws', :'hub', :'ch1'), '22023', 'B9 NULL element');
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, (select array_agg(gen_random_uuid()) from generate_series(1, 51)))$q$, :'ws', :'hub'), '22023', 'B10 > 50 ids');
reset role; set role anon;
select pg_temp.denied(format($q$select public.cp08_read_effective_state(%L, %L, array[%L]::uuid[])$q$, :'ws', :'hub', :'ch1'), '42501', 'B11 anon cannot execute');
reset role;

-- C. authorized scoped result (baseline: semi, no blocker, channel cap 3 = min(project 5, channel 3)) ---------------------------------
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'status' = 'no_known_blocker' and pg_temp.es(:'ch1')->>'effective_mode' = 'semi' and pg_temp.es(:'ch1')->>'configured_mode' = 'semi'
    and pg_temp.es(:'ch1')->>'project_mode' = 'semi' and (pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 3 and pg_temp.es(:'ch1')#>>'{quota,status}' = 'known', 'C1 manager: semi, no known blocker, remaining 3');
select pg_temp.ok(pg_temp.es(:'ch1') ? 'channel_id' and not (pg_temp.es(:'ch1') ? 'allowed') and (public.cp08_read_effective_state(:'ws', :'hub', array[:'ch1']::uuid[])->>'informational')::boolean, 'C2 informational, never an "allowed" claim');
select pg_temp.as_user(:'viewer');
select pg_temp.ok(pg_temp.es(:'ch1')->>'status' = 'no_known_blocker' and (pg_temp.es(:'ch1')#>>'{quota,partial}')::boolean and not (pg_temp.es(:'ch1')#>'{quota,scopes}' ? 'project_day'), 'C3 viewer reads (read-only), project-day scope redacted -> partial');
select pg_temp.as_user(:'owner');
select pg_temp.ok(not (pg_temp.es(:'ch1')#>>'{quota,partial}')::boolean and (pg_temp.es(:'ch1')#>'{quota,scopes}' ? 'project_day'), 'C4 workspace owner sees the project-day scope');
-- channel with no config row = Off default
select pg_temp.ok(pg_temp.es(:'chx')->>'blocker' = 'mode_off' and pg_temp.es(:'chx')->>'configured_mode' = 'off' and pg_temp.es(:'chx')->>'effective_mode' = 'off', 'C5 absent channel config = Off / mode_off');
reset role;

-- D. blockers + parity with the existing read-only release preflight (one stop at a time; approval/dedup/image are delivery-specific and out of scope) --
savepoint s; update contentpilot_private.cp08_hub_settings set send_enabled = false where hub_id = :'hub';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'cp08_off' and pg_temp.es(:'ch1')->>'status' = 'blocked', 'D1 send_enabled=false => cp08_off') ;
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:cp08_off', 'D1p parity'); rollback to savepoint s;

savepoint s; update contentpilot_private.cp08_hub_settings set send_enabled = false where hub_id = :'hub'; delete from contentpilot_private.cp08_hub_settings where hub_id = :'hub';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'cp08_off' and (pg_temp.es(:'ch1')->>'send_enabled')::boolean = false, 'D2 absent settings row = closed (cp08_off)');
reset role; rollback to savepoint s;

savepoint s; select pg_temp.as_user(:'mgr'); set role authenticated; select public.cp08_set_stop('channel', :'ch1', 1, 'incident');
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'stopped_channel' and (pg_temp.es(:'ch1')#>>'{stop,channel}')::boolean, 'D3 channel stop');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:stopped_channel', 'D3p parity');
select pg_temp.as_user(:'mgr'); set role authenticated; select public.cp08_set_stop('hub', :'hub', 1, 'incident');
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'stopped_hub' and (pg_temp.es(:'ch1')#>>'{stop,channel}')::boolean and (pg_temp.es(:'ch1')#>>'{stop,hub}')::boolean,
  'D4 parent (HUB) stop takes precedence and the channel stop is still reported');
reset role; select pg_temp.ok(pg_temp.rel() in ('deny:stopped_hub', 'deny:stopped_channel'), 'D4p parity: still denied by a stop (the hook reports the first active stop in scope_id order; display precedence HUB>group>channel is the documented cp08_effective_stop order)'); rollback to savepoint s;

savepoint s; select pg_temp.as_user(:'mgr'); set role authenticated; select public.cp08_set_stop('group', :'grp', 1, 'incident'); reset role;
select pg_temp.as_user(:'viewer'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'stopped_group', 'D5 group stop (viewer reads it)');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:stopped_group', 'D5p parity'); rollback to savepoint s;

savepoint s; update contentpilot_private.sports_automation_modes set mode = 'off' where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'mode_off' and pg_temp.es(:'ch1')->>'effective_mode' = 'off' and pg_temp.es(:'ch1')->>'configured_mode' = 'semi', 'D6 project Off wins over channel semi (configured vs effective)');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:mode_off', 'D6p parity'); rollback to savepoint s;

savepoint s; set session_replication_role = replica; -- fixture-only: the route guard refuses this state
update contentpilot_private.sports_delivery_routes set route = 'legacy', channel_id = null, destination_id = null where (workspace_id, project_id) = (:'ws', :'proj'); set session_replication_role = origin;
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'channel_ineligible', 'D7 legacy route => channel_ineligible');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:channel_ineligible', 'D7p parity'); rollback to savepoint s;

savepoint s; update public.social_channels set enabled = false where id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'channel_ineligible', 'D8 disabled channel => channel_ineligible');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:channel_ineligible', 'D8p parity'); rollback to savepoint s;

-- E. Auto: timed window / persistent window + opt-in / expiry / schedule -----------------------------------------------------------------
savepoint a; update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
update public.cp08_channel_automation set configured_mode = 'auto', version = version + 1 where channel_id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'auto_window_expired' and pg_temp.es(:'ch1')->>'effective_mode' = 'auto', 'E1 Auto without any window => auto_window_expired (mode alone is never "running")');
reset role; select pg_temp.ok(pg_temp.rel() = 'deny:auto_window_expired', 'E1p parity');
savepoint w; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '3 hours', now() - interval '1 hour');
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'auto_window_expired', 'E2 expired timed window'); reset role; rollback to savepoint w;
savepoint w; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '1 hour', now() + interval '2 hours');
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'not_scheduled' and pg_temp.es(:'ch1')->>'auto_source' = 'auto_timed', 'E3 timed window valid but channel has no schedule => not_scheduled'); reset role;
select pg_temp.ok(pg_temp.rel() = 'deny:not_scheduled', 'E3p parity');
set session_replication_role = replica; update public.pq_deliveries set updated_at = now() - interval '2 days' where channel_id = :'ch1'; set session_replication_role = origin; -- fixture: clear the min-gap (in-flight/sent rows of ch1)
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1440, days_mask = 127, min_gap_minutes = 5, version = version + 1 where channel_id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'status' = 'no_known_blocker' and pg_temp.es(:'ch1')->>'auto_source' = 'auto_timed', 'E4  scheduled timed Auto: no known blocker (informational only)'); reset role;
select pg_temp.ok(pg_temp.rel() not in ('deny:not_scheduled', 'deny:auto_window_expired', 'deny:auto_not_opted_in', 'deny:mode_off', 'deny:channel_ineligible', 'deny:cp08_off'), 'E4p parity (no mode/schedule/window denial)');
rollback to savepoint w;
savepoint w; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at, persistent) values (:'ws', :'proj', :'dest', now() - interval '1 hour', 'infinity', true);
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1440, days_mask = 127, min_gap_minutes = 5, version = version + 1 where channel_id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'blocker' = 'auto_not_opted_in', 'E5 persistent window without channel opt-in'); reset role;
select pg_temp.ok(pg_temp.rel() = 'deny:auto_not_opted_in', 'E5p parity');
set session_replication_role = replica; update public.pq_deliveries set updated_at = now() - interval '2 days' where channel_id = :'ch1'; set session_replication_role = origin;
update public.cp08_channel_automation set auto_persistent_opt_in = true, version = version + 1 where channel_id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')->>'status' = 'no_known_blocker' and pg_temp.es(:'ch1')->>'auto_source' = 'auto_persistent', 'E6 persistent window + opt-in'); reset role;
rollback to savepoint w;
rollback to savepoint a;

-- F. quota: boundary / caps / reserved / ledger days / missing cap / project-day redaction ----------------------------------------------
select (clock_timestamp() at time zone 'Asia/Dubai')::date as day \gset
savepoint q; insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, hub_id, channel_id, dubai_day, cap, used, reserved) values (:'ws', 'channel', :'hub', :'ch1', :'day', 3, 1, 1);
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok((pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 1 and pg_temp.es(:'ch1')->>'status' = 'no_known_blocker', 'F1 used 1 + reserved 1 of 3 => remaining 1 (no double counting)'); reset role;
update contentpilot_private.cp08_quota_ledger set reserved = 2 where scope_kind = 'channel' and channel_id = :'ch1' and dubai_day = :'day';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok((pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 0 and pg_temp.es(:'ch1')#>>'{quota,status}' = 'exhausted' and pg_temp.es(:'ch1')->>'blocker' = 'quota_exhausted', 'F2 boundary: used+reserved = cap => exhausted'); reset role;
rollback to savepoint q;
savepoint q; insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, hub_id, channel_id, dubai_day, cap, used) values (:'ws', 'channel', :'hub', :'ch1', :'day'::date - 1, 3, 3);
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok((pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 3, 'F3 Dubai-day rollover: yesterday''s counter is not counted'); reset role; rollback to savepoint q;
savepoint q; insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, project_id, dubai_day, cap, used) values (:'ws', 'fn12_project_day', :'proj', :'day', 5, 5);
select pg_temp.as_user(:'owner'); set role authenticated;
select pg_temp.ok((pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 0 and pg_temp.es(:'ch1')->>'blocker' = 'quota_exhausted', 'F4 owner: project-day exhausted (5/5) is the limiting scope');
select pg_temp.as_user(:'viewer');
select pg_temp.ok((pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 3 and (pg_temp.es(:'ch1')#>>'{quota,partial}')::boolean and not (pg_temp.es(:'ch1')::text ~ '"project_day"'), 'F5 viewer: project aggregate not exposed (partial, HUB-visible scopes only)');
reset role; rollback to savepoint q;
savepoint q; delete from contentpilot_private.cp08_quota_caps where scope_kind = 'hub' and hub_id = :'hub';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')#>>'{quota,status}' = 'cap_missing' and pg_temp.es(:'ch1')->>'blocker' = 'quota_exhausted' and (pg_temp.es(:'ch1')#>'{quota,remaining}') = 'null'::jsonb, 'F6 missing mandatory HUB cap = denial, remaining unknown (null)'); reset role; rollback to savepoint q;
savepoint q; update public.cp08_channel_automation set daily_quota = 0, version = version + 1 where channel_id = :'ch1';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.es(:'ch1')#>>'{quota,status}' = 'exhausted' and (pg_temp.es(:'ch1')#>>'{quota,remaining}')::int = 0, 'F7 channel quota 0 = known zero (exhausted)'); reset role; rollback to savepoint q;

-- G. no writes by any call --------------------------------------------------------------------------------------------------------------
select (select count(*) from contentpilot_private.cp08_quota_ledger) + (select count(*) from contentpilot_private.cp08_quota_events) + (select count(*) from contentpilot_private.cp08_audit_log)
  + (select count(*) from public.cp08_stops) + (select count(*) from public.cp08_channel_automation) + (select count(*) from public.pq_deliveries where state in ('sending', 'sent')) as w1 \gset
select pg_temp.as_user(:'owner'); set role authenticated;
select public.cp08_read_effective_state(:'ws', :'hub', array[:'ch1', :'chx']::uuid[]) is not null as called \gset
reset role;
select pg_temp.ok((select count(*) from contentpilot_private.cp08_quota_ledger) + (select count(*) from contentpilot_private.cp08_quota_events) + (select count(*) from contentpilot_private.cp08_audit_log)
  + (select count(*) from public.cp08_stops) + (select count(*) from public.cp08_channel_automation) + (select count(*) from public.pq_deliveries where state in ('sending', 'sent')) = :w1 and :'called', 'G1 read call changes no ledger/event/audit/stop/config/delivery row');
rollback;
