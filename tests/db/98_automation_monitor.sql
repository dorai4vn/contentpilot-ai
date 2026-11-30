\set ON_ERROR_STOP on
-- FN12: Automation Live Monitor (observability). Reuses the 90_ fixtures.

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
\set other_project '6c100000-0000-0000-0000-0000000000ff'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set outsider '00000000-0000-0000-0000-0000000006c4'

reset role;
create temp table fn12_before as select
  (select count(*) from public.publish_deliveries) deliveries, (select count(*) from contentpilot_private.sports_auto_publish_deliveries) auto_deliveries,
  (select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'project') gate;

-- private tables: RLS on, no grants for API roles
select pg_temp.check_mode((select bool_and(relrowsecurity) from pg_class where oid in (
  'contentpilot_private.sports_automation_runs'::regclass, 'contentpilot_private.sports_automation_run_feeds'::regclass,
  'contentpilot_private.sports_automation_run_events'::regclass)), 'monitor tables have RLS enabled');
select pg_temp.check_mode(not has_table_privilege('authenticated', 'contentpilot_private.sports_automation_runs', 'select')
  and not has_table_privilege('anon', 'contentpilot_private.sports_automation_run_events', 'select')
  and not has_table_privilege('service_role', 'contentpilot_private.sports_automation_run_feeds', 'select'), 'API roles have no table access');
select pg_temp.check_mode(not has_function_privilege('anon', 'public.start_sports_run(uuid,uuid,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.get_sports_automation_monitor(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.clean_run_counters(jsonb)', 'execute'), 'anon has no monitor RPC access; helper is private');

set role authenticated;
-- write RPCs are worker-only
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.start_sports_run(%L,%L,''scan'',false)', :'ws', :'project'), '42501', 'an Owner who is not the worker cannot write runs');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select public.start_sports_run(%L,%L,''scan'',false)', :'ws', :'project'), '42501', 'an outsider cannot write runs');
select pg_temp.denied(format('select public.get_sports_automation_monitor(%L,%L)', :'ws', :'project'), '42501', 'an outsider cannot read the monitor (cross-tenant)');

select set_config('request.jwt.claim.sub', :'worker', false);
select set_config('fn12.run', public.start_sports_run(:'ws', :'project', 'scan', true)::text, false);
select pg_temp.denied(format('select public.start_sports_run(%L,%L,''bogus'',false)', :'ws', :'project'), '22023', 'unknown run kind rejected');
select public.update_sports_run(:'ws', :'project', current_setting('fn12.run')::uuid, 'collect',
  '{"feedsTotal": 11, "evil": 5, "collected": "x", "today": -1, "assessed": 1.5, "feedsOk": 9}'::jsonb, null, null);
select public.record_sports_run_feed(:'ws', :'project', current_setting('fn12.run')::uuid, 0, 'ok', 300, 12);
select public.record_sports_run_feed(:'ws', :'project', current_setting('fn12.run')::uuid, 0, 'failed', 5, null);
select public.record_sports_run_feed(:'ws', :'project', current_setting('fn12.run')::uuid, 1, 'failed', 8000, 99, 'a1b2c3d4', 'timeout');
select public.record_sports_run_feed(:'ws', :'project', current_setting('fn12.run')::uuid, 2, 'failed', 10, null, 'NOT-HEX!', 'secret=abc http://x');
select public.record_sports_run_feed(:'ws', :'project', current_setting('fn12.run')::uuid, 3, 'ok', 10, 3, '0a0b0c0d', 'timeout');
select public.record_sports_run_event(:'ws', :'project', current_setting('fn12.run')::uuid, 'filter', 'no_articles_today', '{"today": 0, "url": 7, "note": "x"}'::jsonb);
select pg_temp.denied(format('select public.record_sports_run_event(%L,%L,%L,''filter'',''Bad Code!'',''{}'')', :'ws', :'project', current_setting('fn12.run')), '23514', 'event code must be a fixed lower_snake code');

reset role;
select pg_temp.check_mode((select counters = '{"feedsTotal": 11, "feedsOk": 9}'::jsonb from contentpilot_private.sports_automation_runs where id = current_setting('fn12.run')::uuid),
  'only allow-listed integer counters are stored (unknown keys, text, negatives and fractions dropped)');
select pg_temp.check_mode((select scan_seq is not distinct from (select m.scan_seq from contentpilot_private.sports_automation_modes m where m.project_id = :'project') and is_retry and configured_mode in ('off','semi','auto') from contentpilot_private.sports_automation_runs where id = current_setting('fn12.run')::uuid),
  'run identity: scan_seq/mode come from the database, retry flag kept');
select pg_temp.check_mode((select count(*) = 4 and bool_or(feed_index = 0 and state = 'ok' and accepted_count = 12) and bool_or(feed_index = 1 and state = 'failed' and accepted_count is null) from contentpilot_private.sports_automation_run_feeds where run_id = current_setting('fn12.run')::uuid),
  'feeds: first write wins, failed feed has no accepted count (unknown, not 0)');
select pg_temp.check_mode((select bool_or(feed_index = 1 and feed_key = 'a1b2c3d4' and failure_code = 'timeout')
    and bool_or(feed_index = 2 and feed_key is null and failure_code is null)
    and bool_or(feed_index = 3 and feed_key = '0a0b0c0d' and failure_code is null)
  from contentpilot_private.sports_automation_run_feeds where run_id = current_setting('fn12.run')::uuid),
  'feed key must be 8 hex, failure code must be a fixed code and only for failed feeds (free text dropped)');
select pg_temp.check_mode((select data = '{"today": 0}'::jsonb from contentpilot_private.sports_automation_run_events where run_id = current_setting('fn12.run')::uuid), 'event data is sanitised to allow-listed integers');

-- scope: a run of another project cannot be updated through a mismatched scope
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.update_sports_run(:'ws', :'other_project', current_setting('fn12.run')::uuid, 'done', '{"drafted": 5}', 'completed', null);
reset role;
select pg_temp.check_mode((select finished_at is null and not counters ? 'drafted' from contentpilot_private.sports_automation_runs where id = current_setting('fn12.run')::uuid), 'cross-project update is a no-op');

-- terminal outcome is immutable
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select public.update_sports_run(:'ws', :'project', current_setting('fn12.run')::uuid, 'done', '{"drafted": 2}', 'partial', 'item_failures');
select public.update_sports_run(:'ws', :'project', current_setting('fn12.run')::uuid, 'collect', '{"drafted": 9}', 'completed', null);
select public.record_sports_run_event(:'ws', :'project', current_setting('fn12.run')::uuid, 'done', 'late_event', '{}');
reset role;
select pg_temp.check_mode((select outcome = 'partial' and reason = 'item_failures' and (counters->>'drafted')::int = 2 and finished_at is not null
  and not exists (select 1 from contentpilot_private.sports_automation_run_events where code = 'late_event') from contentpilot_private.sports_automation_runs where id = current_setting('fn12.run')::uuid),
  'a finished run is immutable');
select pg_temp.denied(format('update contentpilot_private.sports_automation_runs set outcome = null where id = %L', current_setting('fn12.run')), '23514', 'finished_at and outcome must be set together');

-- read RPC: members only, scoped, real data
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.check_mode((select jsonb_array_length(r->'runs') = 1 and r->'runs'->0->>'outcome' = 'partial' and jsonb_array_length(r->'runs'->0->'feeds') = 4
  and jsonb_array_length(r->'runs'->0->'events') = 1 and (r->>'confirmed_today')::int >= 0 from (select public.get_sports_automation_monitor(:'ws', :'project') r) x), 'member reads runs, feeds and events');
select pg_temp.check_mode((select jsonb_array_length(public.get_sports_automation_monitor(:'ws', :'other_project')->'runs') = 0), 'other project sees no runs');

-- retention: 35 scans + 14 non-scan runs -> newest 30 / 10 kept; bounded events
select set_config('request.jwt.claim.sub', :'worker', false);
do $$
declare i integer; ws uuid := '6c000000-0000-0000-0000-000000000001'; p uuid := '6c100000-0000-0000-0000-000000000001'; r uuid;
begin
  for i in 1..34 loop perform public.start_sports_run(ws, p, 'scan', false); end loop;
  for i in 1..14 loop perform public.start_sports_run(ws, p, 'tick_delivery', false); end loop;
  r := public.start_sports_run(ws, p, 'scan', false);
  for i in 1..70 loop perform public.record_sports_run_event(ws, p, r, 'collect', 'tick', '{}'); end loop;
end $$;
reset role;
select pg_temp.check_mode((select count(*) filter (where kind = 'scan') = 30 and count(*) filter (where kind <> 'scan') = 10 from contentpilot_private.sports_automation_runs where project_id = :'project'), 'retention keeps the newest 30 scans and 10 non-scan runs');
select pg_temp.check_mode((select count(*) = 0 from contentpilot_private.sports_automation_run_feeds f where not exists (select 1 from contentpilot_private.sports_automation_runs r where r.id = f.run_id)), 'children are pruned with their run');
select pg_temp.check_mode((select max(c) = 60 from (select count(*) c from contentpilot_private.sports_automation_run_events group by run_id) x), 'events per run are capped at 60');

-- the monitor never touches the gate or delivery paths
select pg_temp.check_mode((select (to_jsonb(m) - 'updated_at' is not distinct from b.gate)
  from contentpilot_private.sports_automation_modes m, fn12_before b where m.project_id = :'project'), 'scan gate state (scan_seq/status/retries/last_scan_at/quota) is untouched');
select pg_temp.check_mode((select b.deliveries = (select count(*) from public.publish_deliveries) and b.auto_deliveries = (select count(*) from contentpilot_private.sports_auto_publish_deliveries) from fn12_before b), 'no delivery rows were created');
