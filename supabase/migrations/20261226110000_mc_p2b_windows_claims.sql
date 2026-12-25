-- Multi-channel P2b (MULTI_CHANNEL_ROUTE_DESIGN.md rev. 4 §2.1 T8–T11, S2, S4, S5, §3.4): the legacy Football News worker can create,
-- claim and auto-publish deliveries for every fan-out destination of a dynamic-route project (any platform).
--  * fanout_destinations(ws, project, primary): primary + active destinations of enabled active channels of the project's HUB(s)
--    (only while the route is dynamic). One persistent/temporary auto-publish window per fan-out destination (T8/T9), so slot and daily
--    counts stay per destination exactly as before; windows of a channel enabled later copy the primary's open window (never longer),
--    a disabled channel's windows close.
--  * T10/T11: non-internal destinations (any platform). S2 claim_social_deliveries: mode destination or a channel destination of the
--    mode's project (the claim trigger re-runs route_send_state). S4 record_sports_news: destination count <= fanout_cap(ws) (was 12).
--  * S5 lock_destination_projects_shared also serialises fan-out destinations with their project's setters (emergency stop).
-- Not changed: destination_has_outstanding (route switch) still checks the primary only; secondary deliveries left over after a switch
-- to legacy cannot be claimed (route_send_state requires the dynamic route). Claim fairness across destinations (S3) unchanged.
begin;

create function contentpilot_private.fanout_destinations(p_workspace_id uuid, p_project_id uuid, p_primary uuid) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select array(
    select p_primary
    union
    select d.id from contentpilot_private.sports_delivery_routes r
      join public.hubs h on (h.workspace_id, h.project_id) = (r.workspace_id, r.project_id) and h.status = 'active'
      join public.social_channels c on (c.workspace_id, c.hub_id) = (h.workspace_id, h.id) and c.enabled and c.status = 'active'
                                   and c.credential_status = 'active' and c.health_status <> 'failing'
      join public.publishing_destinations d on d.channel_id = c.id and d.workspace_id = c.workspace_id and d.status = 'active' and d.kind = c.platform
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.route = 'dynamic')
$$;
-- Relies on: a route switch requires mode Off, and Off closes every fan-out window while the route is still dynamic.
revoke all on function contentpilot_private.fanout_destinations(uuid, uuid, uuid) from public, anon, authenticated, service_role;

-- Called under the project automation lock (set_route_channel_enabled takes it first).
create function contentpilot_private.sync_channel_windows(p_workspace_id uuid, p_channel_id uuid, p_enabled boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_dest uuid; v_proj uuid; v_primary uuid; v_now timestamptz := clock_timestamp();
begin
  select d.id, h.project_id into v_dest, v_proj
    from public.social_channels c
    join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)
    left join public.publishing_destinations d on d.channel_id = c.id
   where (c.workspace_id, c.id) = (p_workspace_id, p_channel_id);
  if v_dest is null then return; end if;
  if not p_enabled then
    update contentpilot_private.sports_auto_publish_windows w set ends_at = v_now, stopped_by = (select auth.uid())
     where (w.workspace_id, w.project_id, w.destination_id) = (p_workspace_id, v_proj, v_dest) and w.starts_at < v_now and w.ends_at > v_now;
    return;
  end if;
  select m.destination_id into v_primary from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, v_proj);
  if v_primary is null or v_primary = v_dest then return; end if;
  insert into contentpilot_private.sports_auto_publish_windows
    (workspace_id, project_id, destination_id, starts_at, ends_at, persistent, max_per_slot, max_per_window, max_per_day)
  select p_workspace_id, v_proj, v_dest, v_now, w.ends_at, w.persistent, w.max_per_slot, w.max_per_window, w.max_per_day
    from contentpilot_private.sports_auto_publish_windows w
   where (w.workspace_id, w.project_id, w.destination_id) = (p_workspace_id, v_proj, v_primary) and w.starts_at <= v_now and w.ends_at > v_now
     and not exists (select 1 from contentpilot_private.sports_auto_publish_windows x
                      where (x.workspace_id, x.project_id, x.destination_id) = (p_workspace_id, v_proj, v_dest)
                        and x.persistent = w.persistent and x.starts_at <= v_now and x.ends_at > v_now);
end $$;
revoke all on function contentpilot_private.sync_channel_windows(uuid, uuid, boolean) from public, anon, authenticated, service_role;

create or replace function public.set_sports_automation_mode(
  p_workspace_id uuid, p_project_id uuid, p_destination_id uuid, p_mode text, p_daily_quota integer,
  p_scan_interval_hours integer default null, p_posts_per_scan integer default null
) returns integer language plpgsql security definer set search_path = '' as $$
declare v_now timestamptz; v_old text; v_version integer; v_interval integer; v_posts integer; v_updated integer; v_dests uuid[];
begin
  if not public.has_workspace_role(p_workspace_id, array['owner','admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can change automation' using errcode = '42501';
  end if;
  -- Phase 4 (C-12/FQ-8): the project advisory X lock is taken FIRST (same order as set_sports_delivery_route), BEFORE any destination row lock; the stored-mode read below and every validation then run under it.
  perform pg_advisory_xact_lock(hashtextextended('automation:' || p_workspace_id || p_project_id, 0));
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
    where (d.id,d.workspace_id)=(p_destination_id,p_workspace_id) and d.kind<>'internal' and d.status='active' for update;
  if not found then raise exception 'Active destination required' using errcode = '22023'; end if;
  v_dests := contentpilot_private.fanout_destinations(p_workspace_id, p_project_id, p_destination_id); -- multi-channel P2b: one window per fan-out destination
  v_now := clock_timestamp();
  v_old := contentpilot_private.automation_mode(p_workspace_id, p_project_id);
  v_updated := 0;
  if p_mode = 'auto' and v_old = 'auto' then
    update contentpilot_private.sports_auto_publish_windows w
       set max_per_slot = v_posts, max_per_day = p_daily_quota
     where (w.workspace_id,w.project_id)=(p_workspace_id,p_project_id) and w.destination_id = any(v_dests)
       and w.persistent and w.starts_at <= v_now and w.ends_at > v_now;
    get diagnostics v_updated = row_count;
    if v_updated > 0 then -- channels enabled since the last change get their persistent window too
      insert into contentpilot_private.sports_auto_publish_windows
        (workspace_id,project_id,destination_id,starts_at,ends_at,persistent,max_per_slot,max_per_window,max_per_day)
      select p_workspace_id,p_project_id,x.dest,v_now,'infinity',true,v_posts,40,p_daily_quota from unnest(v_dests) x(dest)
       where not exists (select 1 from contentpilot_private.sports_auto_publish_windows w where (w.workspace_id,w.project_id,w.destination_id)=(p_workspace_id,p_project_id,x.dest)
                          and w.persistent and w.starts_at <= v_now and w.ends_at > v_now);
    end if;
  end if;
  if v_updated = 0 then
    update contentpilot_private.sports_auto_publish_windows w
       set ends_at = v_now, stopped_by = (select auth.uid())
     where (w.workspace_id,w.project_id)=(p_workspace_id,p_project_id) and w.destination_id = any(v_dests)
       and w.starts_at < v_now and w.ends_at > v_now;
    if p_mode = 'auto' then
      insert into contentpilot_private.sports_auto_publish_windows
        (workspace_id,project_id,destination_id,starts_at,ends_at,persistent,max_per_slot,max_per_window,max_per_day)
      select p_workspace_id,p_project_id,x.dest,v_now,'infinity',true,v_posts,40,p_daily_quota from unnest(v_dests) x(dest);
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

create or replace function public.set_sports_auto_publish_control(
  p_workspace_id uuid,p_project_id uuid,p_destination_id uuid,p_enabled boolean,
  p_hours integer,p_slot_limit integer,p_window_limit integer
) returns boolean language plpgsql security definer set search_path = '' as $$
declare v_now timestamptz; v_dests uuid[];
begin
  if not public.has_workspace_role(p_workspace_id,array['owner','admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can change automation' using errcode = '42501';
  end if;
  if contentpilot_private.automation_mode(p_workspace_id,p_project_id) <> 'semi' then
    raise exception 'Use the automation mode control' using errcode = '22023';
  end if;
  if p_enabled is null or p_hours not between 1 and 8 or p_slot_limit not between 1 and 10
      or p_window_limit not between p_slot_limit and 40 then
    raise exception 'Invalid automation limits' using errcode = '22023';
  end if;
  perform 1 from public.content_projects p where (p.id,p.workspace_id)=(p_project_id,p_workspace_id)
    and p.archived_at is null;
  if not found then raise exception 'Project unavailable' using errcode = '22023'; end if;
  perform 1 from public.publishing_destinations d
    where (d.id,d.workspace_id)=(p_destination_id,p_workspace_id)
      and d.kind<>'internal' and d.status='active' for update;
  if not found then raise exception 'Active destination required' using errcode = '22023'; end if;
  v_dests := contentpilot_private.fanout_destinations(p_workspace_id, p_project_id, p_destination_id); -- multi-channel P2b
  v_now := clock_timestamp();
  update contentpilot_private.sports_auto_publish_windows w
    set ends_at=v_now, stopped_by=(select auth.uid())
    where (w.workspace_id,w.project_id)=(p_workspace_id,p_project_id) and w.destination_id = any(v_dests)
      and w.starts_at < v_now and w.ends_at > v_now;
  if p_enabled then
    insert into contentpilot_private.sports_auto_publish_windows
      (workspace_id,project_id,destination_id,starts_at,ends_at,max_per_slot,max_per_window)
    select p_workspace_id,p_project_id,x.dest,v_now, v_now + make_interval(hours => p_hours),p_slot_limit,p_window_limit from unnest(v_dests) x(dest);
  end if;
  return true;
end
$$;

create or replace function public.get_sports_auto_publish_window(p_workspace_id uuid, p_project_id uuid, p_destination_id uuid)
returns table(id uuid, starts_at timestamptz, ends_at timestamptz, persistent boolean)
language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if contentpilot_private.automation_mode(p_workspace_id,p_project_id) = 'off' then return; end if;
  return query
    select w.id, w.starts_at, nullif(w.ends_at,'infinity'::timestamptz), w.persistent
      from contentpilot_private.sports_auto_publish_windows w
      join public.publishing_destinations d on d.id = w.destination_id
     where (w.workspace_id,w.project_id,w.destination_id) = (p_workspace_id,p_project_id,p_destination_id)
       and w.starts_at <= clock_timestamp() and w.ends_at > clock_timestamp()
       and d.kind <> 'internal' and d.status = 'active'
       and w.destination_id = any(contentpilot_private.fanout_destinations(p_workspace_id, p_project_id,
             (select m.destination_id from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id))))
       and (not w.persistent or contentpilot_private.automation_mode(p_workspace_id,p_project_id) = 'auto')
     order by w.starts_at desc limit 1;
end
$$;

create or replace function public.claim_sports_auto_publish(p_workspace_id uuid,p_project_id uuid,p_destination_id uuid,p_post_id uuid)
returns table(id uuid, starts_at timestamptz, ends_at timestamptz, target_ref text, created_at timestamptz, persistent boolean)
language plpgsql security definer set search_path = '' as $$
declare
  w contentpilot_private.sports_auto_publish_windows;
  n public.sports_news_items;
  r public.content_publish_requests;
  p public.content_posts;
  d public.publishing_destinations;
  t timestamptz;
  published timestamptz;
  current_slot integer;
  delivery_id uuid;
  v_mode text;
  cfg contentpilot_private.sports_automation_modes;
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  -- multi-channel P2b: only the primary or a current fan-out destination (a stale window of a disabled channel never claims)
  if p_destination_id is null or not (p_destination_id = any(contentpilot_private.fanout_destinations(p_workspace_id, p_project_id,
       (select m.destination_id from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id))))) then
    return;
  end if;
  select * into p from public.content_posts cp
    where (cp.id,cp.workspace_id,cp.project_id) = (p_post_id,p_workspace_id,p_project_id) for update;
  if not found or p.version <> 1 or p.status <> 'draft' or p.archived_at is not null then return; end if;
  select * into r from public.content_publish_requests req
    where (req.post_id,req.destination_id,req.workspace_id) = (p_post_id,p_destination_id,p_workspace_id)
      and req.status = 'pending' and req.request_source = 'agent' and req.requested_by = (select auth.uid())
      and req.post_version = 1 for update;
  if not found then return; end if;
  select * into w from contentpilot_private.sports_auto_publish_windows aw
    where (aw.workspace_id,aw.project_id,aw.destination_id) = (p_workspace_id,p_project_id,p_destination_id)
      and aw.starts_at <= clock_timestamp() and aw.ends_at > clock_timestamp()
    order by aw.starts_at desc limit 1 for update;
  if not found then return; end if;
  -- Mode is read after the window lock: a concurrent switch either committed first (no window) or waits for us.
  v_mode := contentpilot_private.automation_mode(p_workspace_id,p_project_id);
  if v_mode = 'off' or (w.persistent and v_mode <> 'auto') then return; end if;
  t := clock_timestamp();
  if t + interval '15 seconds' >= w.ends_at or p.created_at < w.starts_at or r.requested_at < w.starts_at
      or r.expires_at <= t then return; end if;
  select * into d from public.publishing_destinations dest
    where (dest.id,dest.workspace_id) = (p_destination_id,p_workspace_id) and dest.kind<>'internal' and dest.status='active';
  if not found then return; end if;
  select * into n from public.sports_news_items item
    where (item.post_id,item.workspace_id,item.project_id) = (p_post_id,p_workspace_id,p_project_id);
  if not found or n.created_at < w.starts_at or n.assessment ? 'testPublishUntil'
      or n.assessment->>'rubricVersion' not in ('sports-v1','sports-v2')
      or coalesce(n.assessment->>'decision','') not in ('threshold_met','highest_below_threshold')
      -- Temporary windows keep FN05 manual review; persistent Auto (owner-approved FN08) permits
      -- unresolved_identity / uncertain_facts / follow_up / reconsidered. Confirmed duplicates never become posts.
      or (n.manual_review_reason is not null and not w.persistent) then return; end if;
  -- FN11-B2: an RSS post is claimable only with trusted accepted-image evidence bound to the exact stored bytes of v1.
  if not contentpilot_private.rss_image_ok(p_post_id, 1) then
    perform contentpilot_private.log_image_skip(p_workspace_id, p_project_id, p_post_id, 1, p_destination_id, 'auto_claim', 'image_evidence_missing');
    return;
  end if;
  published := (n.assessment->>'publishedAt')::timestamptz;
  if published is null or published > t or (published at time zone 'Asia/Dubai')::date <> (t at time zone 'Asia/Dubai')::date then return; end if;
  if exists (select 1 from public.publish_deliveries x where x.post_id=p_post_id and x.destination_id=p_destination_id) then return; end if;

  if exists (select 1 from contentpilot_private.sports_auto_publish_deliveries a
    join public.content_publish_requests p_req on p_req.id=a.request_id
    where p_req.post_id=p_post_id and p_req.destination_id=p_destination_id) then return; end if;

  if w.persistent then
    -- Slot = scan identity (scan_seq); the quota is per Dubai day across every persistent window of the destination.
    -- FN09: posts per scan, scan identity and daily cap come from the persisted mode row (hard caps, not labels).
    select * into cfg from contentpilot_private.sports_automation_modes mm
      where (mm.workspace_id,mm.project_id)=(p_workspace_id,p_project_id);
    if not found then return; end if;
    current_slot := cfg.scan_seq; -- stable scan identity, independent of the interval
    if (select count(*) from contentpilot_private.sports_auto_publish_deliveries a
          join contentpilot_private.sports_auto_publish_windows aw on aw.id=a.window_id
         where (aw.workspace_id,aw.project_id,aw.destination_id)=(p_workspace_id,p_project_id,p_destination_id)
           and aw.persistent and a.slot=current_slot) >= cfg.posts_per_scan
       or (select count(*) from contentpilot_private.sports_auto_publish_deliveries a
          join contentpilot_private.sports_auto_publish_windows aw on aw.id=a.window_id
         where (aw.workspace_id,aw.project_id,aw.destination_id)=(p_workspace_id,p_project_id,p_destination_id)
           and (a.started_at at time zone 'Asia/Dubai')::date=(t at time zone 'Asia/Dubai')::date) >= cfg.daily_quota then return; end if;
  else
    current_slot := floor(extract(epoch from t - w.starts_at) / 7200)::integer;
    if (select count(*) from contentpilot_private.sports_auto_publish_deliveries a where a.window_id=w.id and a.slot=current_slot) >= w.max_per_slot
       or (select count(*) from contentpilot_private.sports_auto_publish_deliveries a where a.window_id=w.id) >= w.max_per_window then return; end if;
  end if;
  insert into contentpilot_private.sports_auto_publish_deliveries(window_id,request_id,slot,state)
    values(w.id,r.id,current_slot,'sending') on conflict(request_id) do nothing returning sports_auto_publish_deliveries.id into delivery_id;
  if delivery_id is not null then
    return query select delivery_id,w.starts_at,nullif(w.ends_at,'infinity'::timestamptz),d.target_ref,p.created_at,w.persistent;
  end if;
end
$$;

create or replace function public.claim_social_deliveries(p_workspace_id uuid, p_destinations uuid[])
returns table (
  id uuid, destination_id uuid, kind text, target_ref text,
  idempotency_key text, post_id uuid, post_version integer, title text, body text
) language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;

  update public.publish_deliveries q
     set status = 'failed', completed_at = now(), next_attempt_at = null,
         last_error_code = 'delivery_unconfirmed'
   where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
     and q.status = 'sending' and q.updated_at < now() - interval '5 minutes';

  perform contentpilot_private.log_image_skip(u.workspace_id, null, u.post_id, u.post_version, u.destination_id, 'queue_claim', 'image_evidence_missing')
    from (
      select q.workspace_id, q.post_id, q.post_version, q.destination_id
      from public.publish_deliveries q
      join public.publishing_destinations d on d.id = q.destination_id
      where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
        and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
        and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
        and not contentpilot_private.rss_image_ok(q.post_id, q.post_version)
        and not exists (select 1 from contentpilot_private.sports_image_skips s
          where (s.post_id, s.post_version, s.destination_id, s.reason_code) = (q.post_id, q.post_version, q.destination_id, 'image_evidence_missing'))
      order by q.next_attempt_at, q.id
      limit 20) u;
  perform contentpilot_private.prune_image_skips(p_workspace_id);

  return query
  with candidates as (
    select q.id
    from public.publish_deliveries q
    join public.publishing_destinations d on d.id = q.destination_id
    where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
      and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
      and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
      and contentpilot_private.rss_image_ok(q.post_id, q.post_version)
      and exists (select 1 from contentpilot_private.sports_automation_modes m
        where m.workspace_id = p_workspace_id and m.mode in ('semi','auto')
          -- the mode's own destination, or (multi-channel P2b) a channel destination of the mode's project; the claim trigger re-runs route_send_state
          and (m.destination_id = q.destination_id
               or (d.channel_id is not null and m.project_id = (select cp.project_id from public.content_posts cp where cp.id = q.post_id))))
      -- skip (never raise on) rows the claim trigger would refuse, so one stale row cannot poison the whole batch
      and contentpilot_private.route_send_state(q.workspace_id, q.destination_id) = 'ok'
    order by q.next_attempt_at, q.id
    limit 6 for update of q skip locked
  ), claimed as (
    update public.publish_deliveries q
       set status = 'sending', attempt_count = q.attempt_count + 1, completed_at = null,
           next_attempt_at = null, last_error_code = null
    from candidates c where q.id = c.id
    returning q.*
  )
  select q.id, d.id, d.kind, d.target_ref, q.idempotency_key, q.post_id, q.post_version, v.title, v.body
  from claimed q
  join public.publishing_destinations d on d.id = q.destination_id
  join public.content_post_versions v on (v.post_id, v.version) = (q.post_id, q.post_version);
end
$$;

create or replace function public.record_sports_news(
  p_workspace_id uuid, p_project_id uuid, p_source_url text, p_headline_key text,
  p_score numeric, p_title text, p_body text, p_image text, p_reason text, p_destinations uuid[]
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_post uuid;
  v_channel uuid;
  v_turn uuid := gen_random_uuid();
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if cardinality(p_destinations) > contentpilot_private.fanout_cap(p_workspace_id) or not exists (
    select 1 from public.content_projects p
    where (p.workspace_id, p.id) = (p_workspace_id, p_project_id) and p.archived_at is null
  ) then
    raise exception 'Invalid sports news configuration' using errcode = '22023';
  end if;

  -- A project-scoped advisory lock covers URL AND normalized headline races.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_project_id::text, 0));
  if exists (
    select 1 from public.sports_news_items n where n.project_id = p_project_id
      and (n.source_url = p_source_url or n.headline_key = p_headline_key)
  ) then return null; end if;

  if p_title is not null then
    insert into public.content_posts (workspace_id, project_id, title, body, last_change_source)
      values (p_workspace_id, p_project_id, p_title, p_body, 'agent') returning id into v_post;
    for v_channel in
      select d.id from public.publishing_destinations d
      where d.workspace_id = p_workspace_id and d.id = any(p_destinations)
        and d.kind <> 'internal' and d.status = 'active'
    loop
      perform public.request_post_publish(v_post, 1, 'agent', v_turn, p_reason, v_channel);
    end loop;
  end if;

  insert into public.sports_news_items
    (workspace_id, project_id, source_url, headline_key, score, post_id, image_base64)
    values (p_workspace_id, p_project_id, p_source_url, p_headline_key, p_score, v_post, p_image);
  return v_post;
end
$$;

create or replace function contentpilot_private.lock_destination_projects_shared(p_workspace_id uuid, p_destination_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_project uuid;
begin
  for v_project in
    select x.project_id from (
      select m.project_id from contentpilot_private.sports_automation_modes m where m.workspace_id = p_workspace_id and m.destination_id = p_destination_id
      union
      select r.project_id from contentpilot_private.sports_delivery_routes r
       where r.workspace_id = p_workspace_id and (r.destination_id = p_destination_id or r.legacy_destination_id = p_destination_id)
      union -- multi-channel P2b: a fan-out channel destination serialises with its HUB project's setters too
      select h.project_id from public.publishing_destinations d join public.social_channels c on c.id = d.channel_id
        join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)
       where (d.workspace_id, d.id) = (p_workspace_id, p_destination_id)
    ) x order by x.project_id
  loop
    perform pg_advisory_xact_lock_shared(hashtextextended('automation:' || p_workspace_id::text || v_project::text, 0));
  end loop;
end $$;

create or replace function public.set_route_channel_enabled(p_workspace_id uuid, p_channel_id uuid, p_enabled boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.social_channels;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can enable or disable a channel' using errcode = '42501';
  end if;
  if p_channel_id is null or p_enabled is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into c from public.social_channels x where (x.workspace_id, x.id) = (p_workspace_id, p_channel_id);
  if not found then return jsonb_build_object('ok', false, 'code', 'channel_ineligible'); end if;
  -- P2b lock order = the setters' (automation:<project> first, then fanout:<hub> in the guard): no lock-order cycle
  perform pg_advisory_xact_lock(hashtextextended('automation:' || c.workspace_id
    || (select h.project_id from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)), 0));
  if p_enabled then
    -- lock first, then re-read: a concurrent enable of the same channel must see it enabled (idempotent), not count it against the cap
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || c.workspace_id || c.hub_id, 0));
    select * into c from public.social_channels x where x.id = c.id for update;
  end if;
  if c.enabled = p_enabled then return jsonb_build_object('ok', true); end if;
  if p_enabled then
    if c.health_status = 'failing' then return jsonb_build_object('ok', false, 'code', 'channel_failing'); end if;
    if c.status <> 'active' or c.credential_status <> 'active'
       or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active') then
      return jsonb_build_object('ok', false, 'code', 'channel_ineligible');
    end if;
    if not exists (select 1 from public.hubs h join contentpilot_private.sports_delivery_routes r
                     on (r.workspace_id, r.project_id) = (h.workspace_id, h.project_id) and r.route = 'dynamic'
                   where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)) then
      return jsonb_build_object('ok', false, 'code', 'route_not_dynamic');
    end if;
    if (select count(*) from public.social_channels x where (x.workspace_id, x.hub_id) = (c.workspace_id, c.hub_id) and x.enabled)
       >= contentpilot_private.fanout_cap(c.workspace_id) then
      return jsonb_build_object('ok', false, 'code', 'fanout_cap_reached');
    end if;
  end if;
  update public.social_channels set enabled = p_enabled where id = c.id;
  if p_enabled then -- P2a: every enabled channel gets its stable destination (kind = platform) so the worker can fan out to it
    insert into public.publishing_destinations (workspace_id, kind, name, target_ref, channel_id)
    values (c.workspace_id, c.platform, left('Kênh: ' || c.name, 100), c.target_ref, c.id)
    on conflict (channel_id) where channel_id is not null do update set status = 'active';
  end if;
  -- P2b: the channel joins (or leaves) the project's open auto-publish windows, never longer than the primary's window
  perform contentpilot_private.sync_channel_windows(c.workspace_id, c.id, p_enabled);
  perform contentpilot_private.audit_hub(c.workspace_id, c.hub_id,
    case when p_enabled then 'channel_enabled' else 'channel_disabled' end, c.id, c.platform);
  return jsonb_build_object('ok', true);
end $$;

create or replace function contentpilot_private.guard_delivery_claim()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text;
begin
  if new.status = 'sending' and old.status is distinct from 'sending' then
    perform contentpilot_private.lock_destination_projects_shared(new.workspace_id, new.destination_id);
    -- Emergency stop is a hard barrier: the claim query read mode on a statement snapshot, so re-check it after the lock. Same
    -- predicate as the claim candidates (a Semi/Auto mode row for this destination); once "Off" commits no claim can start.
    -- multi-channel P2b: or the Semi/Auto mode of the project whose HUB owns this destination's channel (route_send_state decides below)
    if not exists (select 1 from contentpilot_private.sports_automation_modes m
                   where m.workspace_id = new.workspace_id and m.mode in ('semi', 'auto')
                     and (m.destination_id = new.destination_id
                          or m.project_id = (select h.project_id from public.publishing_destinations d
                                               join public.social_channels c on c.id = d.channel_id
                                               join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)
                                              where (d.workspace_id, d.id) = (new.workspace_id, new.destination_id)))) then
      raise exception 'route_revalidation_failed:automation_off' using errcode = 'CP409';
    end if;
    v_state := contentpilot_private.route_send_state(new.workspace_id, new.destination_id);
    if v_state <> 'ok' then raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409'; end if;
  end if;
  return new;
end $$;

commit;
