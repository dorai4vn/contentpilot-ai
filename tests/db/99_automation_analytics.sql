\set ON_ERROR_STOP on
-- FN12-D: Publication Analytics (read-only RPC) + measured counters allow-list. Reuses the 90_/96_ fixtures.

create function pg_temp.check_an(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.denied_an(stmt text, expected text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.draft_an(p_url text) returns uuid language plpgsql as $$
declare v uuid;
begin
  select public.record_sports_news_assessment('6c000000-0000-0000-0000-000000000001', '6c100000-0000-0000-0000-000000000001',
    p_url, encode(sha256(convert_to('fn12d' || p_url, 'UTF8')), 'hex'), 9, 'Tin ' || p_url, 'Caption', 'aW1hZ2U=', 'Test', array['60000000-0000-4000-8000-000000000080'::uuid],
    jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) into v;
  return v;
end $$;
grant execute on function pg_temp.draft_an(text) to public;

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set other_project '6c100000-0000-0000-0000-0000000000ff'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set outsider '00000000-0000-0000-0000-0000000006c4'
\set channel '60000000-0000-4000-8000-000000000080'

reset role;

-- grants: member-only RPC, no anon
select pg_temp.check_an(not has_function_privilege('anon', 'public.get_sports_publication_analytics(uuid,uuid,integer)', 'execute')
  and has_function_privilege('authenticated', 'public.get_sports_publication_analytics(uuid,uuid,integer)', 'execute'), 'analytics RPC: authenticated only, never anon');

-- new measured counters pass the allow-list; free text and fractions are still dropped
select pg_temp.check_an(contentpilot_private.clean_run_counters('{"autoAttempted":4,"autoDelivered":1,"autoDeliveryFailed":1,"autoImageRejected":1,"autoClaimDenied":1,"autoErrored":0,"autoWhatever":3,"autoDelivered2":"x"}'::jsonb)
  = '{"autoAttempted":4,"autoDelivered":1,"autoDeliveryFailed":1,"autoImageRejected":1,"autoClaimDenied":1,"autoErrored":0}'::jsonb, 'allow-list gains the five exclusive fates + autoAttempted only');

-- fixtures: clean run history, drafts with requests, a closed persistent window and a legacy temporary window
delete from contentpilot_private.sports_automation_runs where project_id = :'project';
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select public.set_sports_automation_mode(:'ws', :'project', :'channel', 'auto', 120) as v \gset
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.draft_an('https://tuoitre.vn/an-1.htm') as d1 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-2.htm') as d2 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-3.htm') as d3 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-4.htm') as d4 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-5.htm') as d5 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-6.htm') as d6 \gset
select pg_temp.draft_an('https://tuoitre.vn/an-7.htm') as d7 \gset
select public.start_sports_run(:'ws', :'project', 'scan', false) as r1 \gset
select public.start_sports_run(:'ws', :'project', 'scan', true) as r2 \gset
select public.start_sports_run(:'ws', :'project', 'scan', false) as r3 \gset
select public.start_sports_run(:'ws', :'project', 'scan', false) as r4 \gset
select public.start_sports_run(:'ws', :'project', 'tick_delivery', false) as t1 \gset
select public.update_sports_run(:'ws', :'project', :'r1'::uuid, 'done', '{"drafted":2,"autoAttempted":2,"autoDelivered":1,"autoDeliveryFailed":1,"autoImageRejected":0,"autoClaimDenied":0,"autoErrored":0}', 'completed', null);
select public.update_sports_run(:'ws', :'project', :'r2'::uuid, null, '{}', 'failed', 'all_feeds_unavailable');
select public.update_sports_run(:'ws', :'project', :'r3'::uuid, 'done', '{"drafted":1}', 'completed', null);

reset role;
insert into contentpilot_private.sports_auto_publish_windows(id, workspace_id, project_id, destination_id, starts_at, ends_at, persistent, max_per_slot, max_per_window, max_per_day)
  values ('f0000000-0000-4000-8000-0000000000d1', :'ws', :'project', :'channel', clock_timestamp() - interval '10 days', clock_timestamp() - interval '1 minute', true, 10, 10, 10),
         ('f0000000-0000-4000-8000-0000000000d2', :'ws', :'project', :'channel', clock_timestamp() - interval '9 hours', clock_timestamp() - interval '2 hours', false, 3, 10, 10);
-- Chronology: r1 (scan_seq 9001) 3h ago, its retry r2 (same seq) 1h ago, r3 (9002) 30m ago, r4 (9003, still running, no deliveries) 5m ago.
update contentpilot_private.sports_automation_runs set scan_seq = 9001, started_at = clock_timestamp() - interval '3 hours' where id = :'r1';
update contentpilot_private.sports_automation_runs set scan_seq = 9001, started_at = clock_timestamp() - interval '1 hour' where id = :'r2';
update contentpilot_private.sports_automation_runs set scan_seq = 9002, started_at = clock_timestamp() - interval '30 minutes' where id = :'r3';
update contentpilot_private.sports_automation_runs set scan_seq = 9003, started_at = clock_timestamp() - interval '5 minutes' where id = :'r4';
update contentpilot_private.sports_automation_runs set started_at = clock_timestamp() - interval '1 minute' where id = :'t1';
insert into contentpilot_private.sports_auto_publish_deliveries(window_id, request_id, slot, state, started_at)
  select 'f0000000-0000-4000-8000-0000000000d1', r.id, v.slot, v.state, clock_timestamp() - v.age
  from (values (:'d1'::uuid, 9001, 'succeeded', interval '170 minutes'), (:'d2'::uuid, 9001, 'failed', interval '50 minutes'),
               (:'d3'::uuid, 9002, 'succeeded', interval '20 minutes'), (:'d4'::uuid, 9002, 'sending', interval '10 minutes'),
               (:'d5'::uuid, 9001, 'uncertain', interval '40 minutes'), (:'d6'::uuid, 9000, 'succeeded', interval '3 days')) v(post, slot, state, age)
  join public.content_publish_requests r on r.post_id = v.post and r.destination_id = :'channel';
-- A legacy temporary-window delivery whose numeric slot (9003) collides with r4's scan_seq (9003) must never be attributed to a scan.
insert into contentpilot_private.sports_auto_publish_deliveries(window_id, request_id, slot, state, started_at)
  select 'f0000000-0000-4000-8000-0000000000d2', r.id, 9003, 'succeeded', clock_timestamp() - interval '2 minutes'
  from public.content_publish_requests r where r.post_id = :'d7' and r.destination_id = :'channel';
create temp table fn12d_gate as select (to_jsonb(m) - 'updated_at') gate, (select count(*) from public.publish_deliveries) deliveries
  from contentpilot_private.sports_automation_modes m where m.project_id = :'project';

-- access control
set role authenticated;
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied_an(format('select public.get_sports_publication_analytics(%L,%L,7)', :'ws', :'project'), '42501', 'an outsider cannot read analytics (cross-tenant)');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_an(jsonb_array_length(public.get_sports_publication_analytics(:'ws', :'other_project', 7)->'scans') = 0
  and (select coalesce(sum((x->>'attempts')::int), 0) = 0 from jsonb_array_elements(public.get_sports_publication_analytics(:'ws', :'other_project', 7)->'days') x), 'another project in the same workspace sees none of this scope''s deliveries or scans');

select set_config('request.jwt.claim.sub', :'owner', false);
select public.get_sports_publication_analytics(:'ws', :'project', 7) as a \gset
select public.get_sports_publication_analytics(:'ws', :'project', 99) as a_big \gset

reset role;
-- bounded: days clamp to 14, scans to 30
select pg_temp.check_an(jsonb_array_length((:'a_big'::jsonb)->'days') = 14 and jsonb_array_length((:'a'::jsonb)->'days') = 7, 'days are bounded (default 7, max 14)');
select pg_temp.check_an(jsonb_array_length((:'a'::jsonb)->'scans') = 4 and (:'a'::jsonb)->>'time_zone' = 'Asia/Dubai', 'chart series is the stored scans only (the tick_delivery run is excluded)');

-- per-day numbers equal direct counts over the delivery table (Dubai day), confirmed and quota attempts kept separate
select pg_temp.check_an((select bool_and(
    (x->>'confirmed')::int = (select count(*) from contentpilot_private.sports_auto_publish_deliveries a join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
        where w.project_id = :'project' and a.state = 'succeeded' and (a.started_at at time zone 'Asia/Dubai')::date = (x->>'day')::date)
    and (x->>'attempts')::int = (select count(*) from contentpilot_private.sports_auto_publish_deliveries a join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
        where w.project_id = :'project' and (a.started_at at time zone 'Asia/Dubai')::date = (x->>'day')::date)
    and (x->>'confirmed')::int + (x->>'failed')::int + (x->>'uncertain')::int + (x->>'sending')::int = (x->>'attempts')::int)
  from jsonb_array_elements((:'a'::jsonb)->'days') x), 'daily confirmed/attempts match the delivery table; states are mutually exclusive and sum to attempts');
select pg_temp.check_an(((:'a'::jsonb)->'days'->0->>'day')::date = (clock_timestamp() at time zone 'Asia/Dubai')::date, 'days are Dubai calendar days, newest first');
select pg_temp.check_an((select sum((x->>'attempts')::int) from jsonb_array_elements((:'a'::jsonb)->'days') x) >= 7, 'the 3-day-old delivery is counted on its own Dubai day');

-- scan attribution: persistent windows only, by scan_seq, retries attributed to the latest earlier run
select pg_temp.check_an((select bool_and(case s->>'id'
      when :'r1' then (s->>'confirmed')::int = 1 and (s->>'failed')::int = 0
      when :'r2' then (s->>'confirmed')::int = 0 and (s->>'failed')::int = 1 and (s->>'uncertain')::int = 1
      when :'r3' then (s->>'confirmed')::int = 1 and (s->>'sending')::int = 1
      when :'r4' then (s->>'confirmed')::int = 0 and (s->>'failed')::int = 0 and (s->>'sending')::int = 0 else false end)
  from jsonb_array_elements((:'a'::jsonb)->'scans') s), 'posts are attributed to the right scan (retry shares scan_seq; legacy slot collision and unmatched seq are not attributed)');
select pg_temp.check_an((select (s->>'confirmed')::int + (s->>'failed')::int + (s->>'uncertain')::int + (s->>'sending')::int = 0 from jsonb_array_elements((:'a'::jsonb)->'scans') s where s->>'id' = :'r4'), 'a running scan with no deliveries shows 0 real deliveries, not borrowed ones');

-- measured counters: only FINISHED scans (r1, r2, r3; r4 is running); sum over the runs that measured the key; unmeasured keys absent
select pg_temp.check_an((select sum((x->'counters'->'drafted'->>'sum')::int) = 3 and sum((x->'counters'->'drafted'->>'runs')::int) = 2
    and sum((x->'counters'->'autoDelivered'->>'sum')::int) = 1 and sum((x->'counters'->'autoDelivered'->>'runs')::int) = 1
    and bool_and(not (x->'counters') ? 'imagesRejected' and not (x->'counters') ? 'feedsTotal')
    and sum((x->>'scans')::int) = 4 and sum((x->>'scans_finished')::int) = 3
  from jsonb_array_elements((:'a'::jsonb)->'days') x), 'counters sum only finished scans that measured the key (autoDelivered measured in 1 of 3, never padded with 0); unmeasured keys absent');
select pg_temp.check_an((select sum((x->'outcomes'->>'completed')::int) = 2 and sum((x->'outcomes'->>'failed')::int) = 1 from jsonb_array_elements((:'a'::jsonb)->'days') x), 'terminal outcomes are counted from stored runs');
-- coverage: telemetry exists only since the oldest retained scan (r1, 3h ago)
select pg_temp.check_an((select bool_and(x->>'coverage' = case
      when (x->>'day')::date < (((:'a'::jsonb)->>'telemetry_since')::timestamptz at time zone 'Asia/Dubai')::date then 'none'
      else 'partial' end)
  from jsonb_array_elements((:'a'::jsonb)->'days') x), 'coverage: none before the first retained scan, otherwise partial (full is never claimed from the oldest retained run alone)');
select pg_temp.check_an(not exists (select 1 from jsonb_array_elements((:'a'::jsonb)->'days') x where x->>'coverage' = 'full'), 'coverage is never full');
select pg_temp.check_an((select count(*) filter (where x->>'coverage' = 'none') >= 3 from jsonb_array_elements((:'a'::jsonb)->'days') x), 'days before telemetry started are labelled none (explicit, not zero)');

-- retention: delivery-only ticks cannot push the newest scans out of the monitor's bounded history
set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
do $$
declare i integer;
begin
  for i in 1..14 loop perform public.start_sports_run('6c000000-0000-0000-0000-000000000001', '6c100000-0000-0000-0000-000000000001', 'tick_delivery', false); end loop;
end $$;
select set_config('request.jwt.claim.sub', :'owner', false);
select public.get_sports_automation_monitor(:'ws', :'project') as m \gset
reset role;
select pg_temp.check_an((select count(*) filter (where x->>'kind' = 'scan') = 4 and count(*) filter (where x->>'kind' <> 'scan') = 5
  from jsonb_array_elements((:'m'::jsonb)->'runs') x), 'monitor history keeps the newest scans (up to 10) plus at most 5 non-scan runs, so ticks cannot hide scans');
select pg_temp.check_an((select (x->>'id') = :'r4' from jsonb_array_elements((:'m'::jsonb)->'runs') x where x->>'kind' = 'scan' limit 1) , 'the active/latest scan is still present after many delivery-only ticks');

-- analytics never touch gate, delivery or publish tables
select pg_temp.check_an((select (to_jsonb(m) - 'updated_at') is not distinct from g.gate from contentpilot_private.sports_automation_modes m, fn12d_gate g where m.project_id = :'project'), 'scan gate state is untouched by analytics and monitor reads');
select pg_temp.check_an((select g.deliveries = (select count(*) from public.publish_deliveries) from fn12d_gate g), 'no manual/approved delivery rows were created');
