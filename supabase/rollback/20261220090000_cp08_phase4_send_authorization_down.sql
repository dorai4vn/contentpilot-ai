-- CP08 phase 4 down: restores the exact CP07 DENY stubs of pq_send_authorization and pq_release_authorization, drops cp08_authorize, (STABLE sql, 'deny:cp08_not_installed') and the exact phase-1 cp08_detail_ok body.
-- No data is created by the up migration besides rows written by calling the hook (quota/approval/audit = retained business data, still valid for the phase 1-3 schema).
-- Refuses nothing: with the stub restored real send is DENY again. Run BEFORE the phase-3 down.
begin;
create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
create or replace function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
drop function contentpilot_private.cp08_authorize(uuid, boolean);
create or replace function contentpilot_private.cp08_detail_ok(p_detail jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select jsonb_typeof(p_detail) = 'object' and pg_column_size(p_detail) <= 512 and not exists (
    select 1 from jsonb_each(p_detail) e
     where e.key not in ('code', 'scope', 'kind', 'mode', 'platform', 'from_state', 'to_state', 'count', 'version', 'ok')
        or not ((e.key in ('count', 'version') and jsonb_typeof(e.value) = 'number' and (e.value #>> '{}') ~ '^[0-9]{1,6}$')
             or (e.key = 'ok' and jsonb_typeof(e.value) = 'boolean')
             or (e.key not in ('count', 'version', 'ok') and jsonb_typeof(e.value) = 'string'
                 and (e.value #>> '{}') in ('hub', 'group', 'channel', 'project_day', 'telegram', 'discord', 'facebook', 'off', 'semi', 'auto',
                   'held', 'queued', 'leased', 'sending', 'sent', 'dead', 'cancelled', 'outcome_unknown', 'needs_manual',
                   'stop_set', 'stop_cleared', 'send_enabled', 'send_disabled', 'approved', 'rejected', 'revoked', 'consumed',
                   'quota_reserved', 'quota_released', 'quota_reinstated', 'late_success', 'denied'))))
$$;
-- exact pre-phase-4 set_sports_automation_mode (20261128150000)
create or replace function public.set_sports_automation_mode(
  p_workspace_id uuid, p_project_id uuid, p_destination_id uuid, p_mode text, p_daily_quota integer,
  p_scan_interval_hours integer default null, p_posts_per_scan integer default null
) returns integer language plpgsql security definer set search_path = '' as $$
declare v_now timestamptz; v_old text; v_version integer; v_interval integer; v_posts integer; v_updated integer;
begin
  if not public.has_workspace_role(p_workspace_id, array['owner','admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can change automation' using errcode = '42501';
  end if;
  select coalesce(p_scan_interval_hours, m.scan_interval_hours, 2), coalesce(p_posts_per_scan, m.posts_per_scan, 2)
    into v_interval, v_posts
    from (select 1) x left join contentpilot_private.sports_automation_modes m
      on (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id);
  if p_mode is null or p_mode not in ('off','semi','auto') or p_daily_quota is null or p_daily_quota not between 1 and 120
     or v_interval not between 2 and 24 or v_interval % 2 <> 0 or v_posts not between 1 and 10 then
    raise exception 'Invalid automation mode' using errcode = '22023';
  end if;
  perform 1 from public.content_projects p where (p.id,p.workspace_id)=(p_project_id,p_workspace_id) and p.archived_at is null;
  if not found then raise exception 'Project unavailable' using errcode = '22023'; end if;
  perform 1 from public.publishing_destinations d
    where (d.id,d.workspace_id)=(p_destination_id,p_workspace_id) and d.kind='telegram' and d.status='active' for update;
  if not found then raise exception 'Active Telegram destination required' using errcode = '22023'; end if;
  v_now := clock_timestamp();
  perform pg_advisory_xact_lock(hashtextextended('automation:' || p_workspace_id || p_project_id, 0));
  v_old := contentpilot_private.automation_mode(p_workspace_id, p_project_id);
  v_updated := 0;
  if p_mode = 'auto' and v_old = 'auto' then
    update contentpilot_private.sports_auto_publish_windows w
       set max_per_slot = v_posts, max_per_day = p_daily_quota
     where (w.workspace_id,w.project_id,w.destination_id)=(p_workspace_id,p_project_id,p_destination_id)
       and w.persistent and w.starts_at <= v_now and w.ends_at > v_now;
    get diagnostics v_updated = row_count;
  end if;
  if v_updated = 0 then
    update contentpilot_private.sports_auto_publish_windows w
       set ends_at = v_now, stopped_by = (select auth.uid())
     where (w.workspace_id,w.project_id,w.destination_id)=(p_workspace_id,p_project_id,p_destination_id)
       and w.starts_at < v_now and w.ends_at > v_now;
    if p_mode = 'auto' then
      insert into contentpilot_private.sports_auto_publish_windows
        (workspace_id,project_id,destination_id,starts_at,ends_at,persistent,max_per_slot,max_per_window,max_per_day)
      values (p_workspace_id,p_project_id,p_destination_id,v_now,'infinity',true,v_posts,40,p_daily_quota);
    end if;
  end if;
  insert into contentpilot_private.sports_automation_modes as m
    (workspace_id,project_id,destination_id,mode,daily_quota,scan_interval_hours,posts_per_scan,updated_by,updated_at)
  values (p_workspace_id,p_project_id,p_destination_id,p_mode,p_daily_quota,v_interval,v_posts,(select auth.uid()),v_now)
  on conflict (workspace_id,project_id) do update
    set destination_id=excluded.destination_id, mode=excluded.mode, daily_quota=excluded.daily_quota,
        scan_interval_hours=excluded.scan_interval_hours, posts_per_scan=excluded.posts_per_scan,
        scan_status=case when excluded.mode='off' then 'done' else m.scan_status end,
        scan_retries=case when excluded.mode='off' then 0 else m.scan_retries end,
        version=m.version+1, updated_by=excluded.updated_by, updated_at=excluded.updated_at
  returning m.version into v_version;
  insert into contentpilot_private.sports_automation_events
    (workspace_id,project_id,from_mode,to_mode,daily_quota,scan_interval_hours,posts_per_scan,actor,created_at)
  values (p_workspace_id,p_project_id,v_old,p_mode,p_daily_quota,v_interval,v_posts,(select auth.uid()),v_now);
  return v_version;
end
$$;
commit;
