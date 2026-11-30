-- FN12: Automation Live Monitor (observability only). Purely additive and SEPARATE from the scan gate:
-- begin_sports_scan / finish_sports_scan / claim_sports_auto_publish and their cadence, quota and retry semantics are untouched.
-- finish_sports_scan stays "RSS collection outcome recorded before AI/delivery"; the run outcome here is a different concept.
--  * runs     : one row per real worker execution (kind scan | tick_delivery | delivery_only), actual stage + heartbeat + terminal outcome.
--  * feeds    : per feed fetch state / duration / ACCEPTED item count (items surviving the parser filters, never the raw RSS total).
--  * events   : bounded structured timeline (code + small integer data only; no raw errors, payloads, URLs or image bytes).
--  * counters : allow-listed integer keys only. A key that was never measured is simply absent (unknown), never 0.
-- Writes: worker-only RPCs (can_run_news). Reads: member-only RPC scoped to workspace+project. Tables are private (RLS, no grants).
-- Retention: newest 30 scan runs + newest 10 non-scan runs per scope (pruned on run start); <= 20 feeds and <= 60 events per run.
begin;

create table contentpilot_private.sports_automation_runs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  project_id uuid not null,
  kind text not null check (kind in ('scan','tick_delivery','delivery_only')),
  configured_mode text not null check (configured_mode in ('off','semi','auto')),
  scan_seq integer,
  is_retry boolean not null default false,
  stage text not null check (stage in ('started','collect','filter','assess','draft','publish','deliver','done')),
  started_at timestamptz not null default clock_timestamp(),
  heartbeat_at timestamptz not null default clock_timestamp(),
  finished_at timestamptz,
  outcome text check (outcome in ('completed','partial','failed','stopped')),
  reason text check (reason is null or char_length(reason) <= 60),
  counters jsonb not null default '{}'::jsonb check (jsonb_typeof(counters) = 'object' and pg_column_size(counters) <= 2048),
  check ((finished_at is null) = (outcome is null))
);
create index sports_automation_runs_scope on contentpilot_private.sports_automation_runs(workspace_id, project_id, started_at desc);

create table contentpilot_private.sports_automation_run_feeds (
  run_id uuid not null references contentpilot_private.sports_automation_runs(id) on delete cascade,
  feed_index integer not null check (feed_index between 0 and 19),
  state text not null check (state in ('ok','failed')),
  duration_ms integer not null check (duration_ms between 0 and 600000),
  accepted_count integer check (accepted_count is null or accepted_count between 0 and 1000),
  -- Stable source identity (hash of the configured URL; survives re-ordering of the source list) and a fixed failure code.
  feed_key text check (feed_key is null or feed_key ~ '^[a-f0-9]{8}$'),
  failure_code text check (failure_code is null or failure_code in ('timeout','http','too_large','network','parse','other')),
  finished_at timestamptz not null default clock_timestamp(),
  primary key (run_id, feed_index)
);

create table contentpilot_private.sports_automation_run_events (
  id bigint generated always as identity primary key,
  run_id uuid not null references contentpilot_private.sports_automation_runs(id) on delete cascade,
  at timestamptz not null default clock_timestamp(),
  stage text not null,
  code text not null check (code ~ '^[a-z][a-z0-9_]{0,39}$'),
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and pg_column_size(data) <= 512)
);
create index sports_automation_run_events_run on contentpilot_private.sports_automation_run_events(run_id, id);

alter table contentpilot_private.sports_automation_runs enable row level security;
alter table contentpilot_private.sports_automation_run_feeds enable row level security;
alter table contentpilot_private.sports_automation_run_events enable row level security;
revoke all on contentpilot_private.sports_automation_runs, contentpilot_private.sports_automation_run_feeds,
  contentpilot_private.sports_automation_run_events from public, anon, authenticated, service_role;

-- Keeps only integer values under allow-listed keys (anything else is dropped, so no free text can be stored).
create function contentpilot_private.clean_run_counters(p jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(p) = 'object' then p else '{}'::jsonb end) e
  where e.key in ('feedsTotal','feedsOk','feedsFailed','collected','today','football','candidates','assessed','selected',
                  'drafted','imagesAccepted','imagesRejected','autoPublished','autoPublishFailures','itemFailures',
                  'semanticDuplicates','followUps','belowThreshold','claimed','delivered','deliveryFailures','staleSkipped')
    and jsonb_typeof(e.value) = 'number' and e.value::text ~ '^[0-9]{1,6}$'
$$;
revoke all on function contentpilot_private.clean_run_counters(jsonb) from public, anon, authenticated, service_role;

create function public.start_sports_run(p_workspace_id uuid, p_project_id uuid, p_kind text, p_is_retry boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if p_kind not in ('scan','tick_delivery','delivery_only') then raise exception 'Invalid run' using errcode = '22023'; end if;
  insert into contentpilot_private.sports_automation_runs(workspace_id, project_id, kind, configured_mode, scan_seq, is_retry, stage)
  values (p_workspace_id, p_project_id, p_kind, contentpilot_private.automation_mode(p_workspace_id, p_project_id),
    case when p_kind = 'scan' then (select m.scan_seq from contentpilot_private.sports_automation_modes m
      where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id)) end,
    coalesce(p_is_retry, false) and p_kind = 'scan', 'started')
  returning id into v_id;
  -- Bounded retention (per scope): scans keep 30, other runs keep 10. Children cascade.
  delete from contentpilot_private.sports_automation_runs r
   where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id)
     and r.id in (select x.id from (select y.id, row_number() over (partition by (y.kind = 'scan') order by y.started_at desc, y.id desc) rn,
                                           (y.kind = 'scan') is_scan
                                      from contentpilot_private.sports_automation_runs y
                                     where (y.workspace_id, y.project_id) = (p_workspace_id, p_project_id)) x
                   where (x.is_scan and x.rn > 30) or (not x.is_scan and x.rn > 10));
  return v_id;
end $$;

-- Stage / counters / heartbeat / terminal outcome. A finished run is immutable. Counters are merged (never replaced).
create function public.update_sports_run(p_workspace_id uuid, p_project_id uuid, p_run_id uuid,
  p_stage text, p_counters jsonb, p_outcome text, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if p_outcome is not null and p_outcome not in ('completed','partial','failed','stopped') then
    raise exception 'Invalid run' using errcode = '22023';
  end if;
  update contentpilot_private.sports_automation_runs r
     set stage = coalesce(p_stage, r.stage), heartbeat_at = clock_timestamp(),
         counters = r.counters || contentpilot_private.clean_run_counters(p_counters),
         finished_at = case when p_outcome is not null then clock_timestamp() end,
         outcome = p_outcome,
         reason = case when p_outcome is not null and p_reason ~ '^[a-z][a-z0-9_]{0,39}$' then p_reason end
   where r.id = p_run_id and (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.finished_at is null;
end $$;

create function public.record_sports_run_feed(p_workspace_id uuid, p_project_id uuid, p_run_id uuid,
  p_feed_index integer, p_state text, p_duration_ms integer, p_accepted integer,
  p_feed_key text default null, p_failure text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if not exists (select 1 from contentpilot_private.sports_automation_runs r
      where r.id = p_run_id and (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.finished_at is null) then return; end if;
  insert into contentpilot_private.sports_automation_run_feeds(run_id, feed_index, state, duration_ms, accepted_count, feed_key, failure_code)
  values (p_run_id, p_feed_index, p_state, least(greatest(p_duration_ms, 0), 600000), case when p_state = 'ok' then p_accepted end,
    case when p_feed_key ~ '^[a-f0-9]{8}$' then p_feed_key end,
    case when p_state = 'failed' and p_failure in ('timeout','http','too_large','network','parse','other') then p_failure end)
  on conflict do nothing;
  update contentpilot_private.sports_automation_runs set heartbeat_at = clock_timestamp() where id = p_run_id;
end $$;

create function public.record_sports_run_event(p_workspace_id uuid, p_project_id uuid, p_run_id uuid,
  p_stage text, p_code text, p_data jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if not exists (select 1 from contentpilot_private.sports_automation_runs r
      where r.id = p_run_id and (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.finished_at is null) then return; end if;
  if (select count(*) from contentpilot_private.sports_automation_run_events e where e.run_id = p_run_id) >= 60 then return; end if;
  insert into contentpilot_private.sports_automation_run_events(run_id, stage, code, data)
  values (p_run_id, p_stage, p_code, contentpilot_private.clean_run_counters(p_data));
  update contentpilot_private.sports_automation_runs set heartbeat_at = clock_timestamp() where id = p_run_id;
end $$;

revoke all on function public.start_sports_run(uuid,uuid,text,boolean), public.update_sports_run(uuid,uuid,uuid,text,jsonb,text,text),
  public.record_sports_run_feed(uuid,uuid,uuid,integer,text,integer,integer,text,text),
  public.record_sports_run_event(uuid,uuid,uuid,text,text,jsonb) from public, anon, authenticated, service_role;
grant execute on function public.start_sports_run(uuid,uuid,text,boolean), public.update_sports_run(uuid,uuid,uuid,text,jsonb,text,text),
  public.record_sports_run_feed(uuid,uuid,uuid,integer,text,integer,integer,text,text),
  public.record_sports_run_event(uuid,uuid,uuid,text,text,jsonb) to authenticated;

-- Read-only monitor. Any workspace member. Returns the server clock so staleness is judged without browser clock skew.
-- confirmed_today counts SUCCEEDED automatic deliveries on the Asia/Dubai day; attempts_today is what the existing quota
-- gate counts (every started automatic delivery, whatever its outcome). They are reported separately.
create function public.get_sports_automation_monitor(p_workspace_id uuid, p_project_id uuid)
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
      ) order by r.started_at desc)
      from (select * from contentpilot_private.sports_automation_runs x
             where (x.workspace_id, x.project_id) = (p_workspace_id, p_project_id)
             order by x.started_at desc, x.id desc limit 10) r), '[]'::jsonb)
  ) into v_result;
  return v_result;
end $$;
revoke all on function public.get_sports_automation_monitor(uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_sports_automation_monitor(uuid,uuid) to authenticated;

commit;
