-- FN12-D: Publication Analytics (read-only) + a few measured auto-publish outcome counters. Additive; no gate, quota or
-- delivery semantics change. Reads the durable auto-publish delivery table (quota source of truth) and the bounded FN12 run
-- telemetry; never infers a number that was not measured.
--  * clean_run_counters: allow-list gains five MUTUALLY EXCLUSIVE per-draft auto-publish outcomes (each attempted draft ends in
--    exactly one): autoDelivered | autoDeliveryFailed (claimed, send not ok) | autoImageRejected (no claim) | autoClaimDenied
--    (claim returned no lease) | autoErrored (threw: outcome unknown/pending), plus autoAttempted (their sum).
--  * get_sports_automation_monitor: now returns newest 10 scans + newest 5 non-scan runs, so frequent delivery-only ticks can
--    never push the latest scan out of the bounded history.
--  * get_sports_publication_analytics: Dubai-day confirmed vs quota attempts (delivery states are mutually exclusive by CHECK),
--    per-day measured counter sums WITH the number of runs that measured each key, telemetry coverage per day, and a
--    per-scan chart series. Member-only, scope-checked, bounded (<= 14 days, <= 30 scans).
begin;

create or replace function contentpilot_private.clean_run_counters(p jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(p) = 'object' then p else '{}'::jsonb end) e
  where e.key in ('feedsTotal','feedsOk','feedsFailed','collected','today','football','candidates','assessed','selected',
                  'drafted','imagesAccepted','imagesRejected','autoPublished','autoPublishFailures','itemFailures',
                  'semanticDuplicates','followUps','belowThreshold','claimed','delivered','deliveryFailures','staleSkipped',
                  'autoAttempted','autoDelivered','autoDeliveryFailed','autoImageRejected','autoClaimDenied','autoErrored')
    and jsonb_typeof(e.value) = 'number' and e.value::text ~ '^[0-9]{1,6}$'
$$;

create or replace function public.get_sports_automation_monitor(p_workspace_id uuid, p_project_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_now timestamptz := clock_timestamp(); v_day date := (clock_timestamp() at time zone 'Asia/Dubai')::date; v_result jsonb;
begin
  if not public.is_workspace_member(p_workspace_id) then
    raise exception 'Workspace access denied' using errcode = '42501';
  end if;
  select jsonb_build_object(
    'server_now', v_now,
    'confirmed_today', (select count(*) from contentpilot_private.sports_auto_publish_deliveries a
        join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
       where (w.workspace_id, w.project_id) = (p_workspace_id, p_project_id) and a.state = 'succeeded'
         and (a.started_at at time zone 'Asia/Dubai')::date = v_day),
    'attempts_today', (select count(*) from contentpilot_private.sports_auto_publish_deliveries a
        join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
       where (w.workspace_id, w.project_id) = (p_workspace_id, p_project_id)
         and (a.started_at at time zone 'Asia/Dubai')::date = v_day),
    'scan_status', (select m.scan_status from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id)),
    'scan_retries', (select m.scan_retries from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id)),
    'runs', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'kind', r.kind, 'configured_mode', r.configured_mode, 'scan_seq', r.scan_seq, 'is_retry', r.is_retry,
        'stage', r.stage, 'started_at', r.started_at, 'heartbeat_at', r.heartbeat_at, 'finished_at', r.finished_at,
        'outcome', r.outcome, 'reason', r.reason, 'counters', r.counters,
        'feeds', coalesce((select jsonb_agg(jsonb_build_object('feed_index', f.feed_index, 'state', f.state,
            'duration_ms', f.duration_ms, 'accepted_count', f.accepted_count, 'feed_key', f.feed_key, 'failure_code', f.failure_code) order by f.feed_index)
          from contentpilot_private.sports_automation_run_feeds f where f.run_id = r.id), '[]'::jsonb),
        'events', coalesce((select jsonb_agg(jsonb_build_object('at', e.at, 'stage', e.stage, 'code', e.code, 'data', e.data) order by e.id)
          from contentpilot_private.sports_automation_run_events e where e.run_id = r.id), '[]'::jsonb)
      ) order by r.started_at desc, r.id desc)
      from (
        (select * from contentpilot_private.sports_automation_runs x
          where (x.workspace_id, x.project_id) = (p_workspace_id, p_project_id) and x.kind = 'scan'
          order by x.started_at desc, x.id desc limit 10)
        union all
        (select * from contentpilot_private.sports_automation_runs x
          where (x.workspace_id, x.project_id) = (p_workspace_id, p_project_id) and x.kind <> 'scan'
          order by x.started_at desc, x.id desc limit 5)
      ) r), '[]'::jsonb)
  ) into v_result;
  return v_result;
end $$;

create function public.get_sports_publication_analytics(p_workspace_id uuid, p_project_id uuid, p_days integer default 7)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_now timestamptz := clock_timestamp();
  v_today date := (clock_timestamp() at time zone 'Asia/Dubai')::date;
  v_days integer := least(greatest(coalesce(p_days, 7), 1), 14);
  v_oldest timestamptz;
  v_result jsonb;
begin
  if not public.is_workspace_member(p_workspace_id) then
    raise exception 'Workspace access denied' using errcode = '42501';
  end if;
  select min(r.started_at) into v_oldest from contentpilot_private.sports_automation_runs r
   where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.kind = 'scan';

  with d as (
    select (v_today - g.n)::date as day from generate_series(0, v_days - 1) g(n)
  ), dl as (
    select (a.started_at at time zone 'Asia/Dubai')::date as day, a.state
      from contentpilot_private.sports_auto_publish_deliveries a
      join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
     where (w.workspace_id, w.project_id) = (p_workspace_id, p_project_id)
       and (a.started_at at time zone 'Asia/Dubai')::date >= v_today - (v_days - 1)
  ), sc as (
    select r.*, (r.started_at at time zone 'Asia/Dubai')::date as day
      from contentpilot_private.sports_automation_runs r
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.kind = 'scan'
       and (r.started_at at time zone 'Asia/Dubai')::date >= v_today - (v_days - 1)
  ), keyed as (
    -- Only FINISHED scans contribute counters; sum is over the runs that measured the key (runs = how many measured it).
    select s.day, e.key, sum((e.value #>> '{}')::integer) as total, count(*) as runs
      from sc s cross join lateral jsonb_each(s.counters) e
     where s.finished_at is not null group by s.day, e.key
  ), chart as (
    select r.* from contentpilot_private.sports_automation_runs r
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.kind = 'scan'
     order by r.started_at desc, r.id desc limit 30
  ), attributed as (
    -- A persistent-window delivery belongs to the latest scan run of the same scan_seq that started before it (retries share
    -- scan_seq). Legacy temporary windows use time slots that collide numerically with scan_seq, so they are excluded.
    select (select c.id from chart c where c.scan_seq = a.slot and c.started_at <= a.started_at
             order by c.started_at desc, c.id desc limit 1) as run_id, a.state
      from contentpilot_private.sports_auto_publish_deliveries a
      join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
     where (w.workspace_id, w.project_id) = (p_workspace_id, p_project_id) and w.persistent
  )
  select jsonb_build_object(
    'server_now', v_now,
    'time_zone', 'Asia/Dubai',
    'telemetry_since', v_oldest,
    'days', (select jsonb_agg(jsonb_build_object(
        'day', d.day,
        'confirmed', (select count(*) from dl where dl.day = d.day and dl.state = 'succeeded'),
        'attempts', (select count(*) from dl where dl.day = d.day),
        'failed', (select count(*) from dl where dl.day = d.day and dl.state = 'failed'),
        'uncertain', (select count(*) from dl where dl.day = d.day and dl.state = 'uncertain'),
        'sending', (select count(*) from dl where dl.day = d.day and dl.state = 'sending'),
        'scans', (select count(*) from sc where sc.day = d.day),
        'scans_finished', (select count(*) from sc where sc.day = d.day and sc.finished_at is not null),
        'outcomes', (select coalesce(jsonb_object_agg(o.outcome, o.n), '{}'::jsonb) from
            (select sc.outcome, count(*) n from sc where sc.day = d.day and sc.outcome is not null group by sc.outcome) o),
        -- none: no retained scan on or after this day. partial: some telemetry exists, but completeness can NOT be proven
        -- (retention prunes old scans, the worker may have been off, telemetry writes are best-effort), so 'full' is never claimed.
        'coverage', case when v_oldest is null or ((d.day + 1)::timestamp at time zone 'Asia/Dubai') <= v_oldest then 'none' else 'partial' end,
        'counters', (select coalesce(jsonb_object_agg(k.key, jsonb_build_object('sum', k.total, 'runs', k.runs)), '{}'::jsonb)
                       from keyed k where k.day = d.day)
      ) order by d.day desc) from d),
    'scans', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'scan_seq', c.scan_seq, 'is_retry', c.is_retry, 'started_at', c.started_at, 'finished_at', c.finished_at,
        'outcome', c.outcome, 'counters', c.counters,
        'confirmed', (select count(*) from attributed x where x.run_id = c.id and x.state = 'succeeded'),
        'failed', (select count(*) from attributed x where x.run_id = c.id and x.state = 'failed'),
        'uncertain', (select count(*) from attributed x where x.run_id = c.id and x.state = 'uncertain'),
        'sending', (select count(*) from attributed x where x.run_id = c.id and x.state = 'sending')
      ) order by c.started_at desc, c.id desc) from chart c), '[]'::jsonb)
  ) into v_result;
  return v_result;
end $$;
revoke all on function public.get_sports_publication_analytics(uuid,uuid,integer) from public, anon, authenticated, service_role;
grant execute on function public.get_sports_publication_analytics(uuid,uuid,integer) to authenticated;

commit;
