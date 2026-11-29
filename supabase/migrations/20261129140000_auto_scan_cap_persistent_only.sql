-- FN11 hotfix: the persistent Auto per-scan cap (posts_per_scan) counted deliveries of EVERY window of the destination
-- whose numeric slot equalled scan_seq. Legacy temporary windows number their 2h slots 0..3, so a young scan_seq
-- (0..3) collided with them and claim_sports_auto_publish silently returned nothing (posts stayed pending).
-- Fix: the per-scan count only considers PERSISTENT windows. The daily quota still counts every window of the day.
-- Everything else is unchanged from 20261128210000. ROLLBACK: restore the previous claim body from that migration.
begin;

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
    where (dest.id,dest.workspace_id) = (p_destination_id,p_workspace_id) and dest.kind='telegram' and dest.status='active';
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


revoke all on function public.claim_sports_auto_publish(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.claim_sports_auto_publish(uuid,uuid,uuid,uuid) to authenticated;

commit;
