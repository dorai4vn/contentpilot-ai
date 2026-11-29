-- FN11-B2: database guard for the RSS No Image No Publish rule + bounded structured skip log.
-- Additive and transactional. ROLLBACK: restore claim_sports_auto_publish (20261128150000) and claim_social_deliveries
-- (20261128120000) bodies, then drop the objects created here (the evidence/skip tables hold only hashes/codes).
-- No backfill: existing rows get NO evidence, so legacy queued RSS rows are blocked (kept queued, not deleted) until re-attested.
begin;

-- Trusted evidence: written only by attest_sports_image (worker role), hash computed by the database from the stored bytes.
create table contentpilot_private.sports_image_evidence (
  post_id uuid not null,
  post_version integer not null check (post_version >= 1),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  image_sha256 bytea not null check (octet_length(image_sha256) = 32),
  decision text not null default 'accept' check (decision = 'accept'),
  policy_version text not null check (char_length(policy_version) between 1 and 40),
  recorded_by uuid references auth.users(id),
  recorded_at timestamptz not null default clock_timestamp(),
  primary key (post_id, post_version)
);
alter table contentpilot_private.sports_image_evidence enable row level security;
revoke all on contentpilot_private.sports_image_evidence from public, anon, authenticated, service_role;

-- Bounded skip log: one row per (post, version, destination, reason); codes only, no image bytes or secrets.
create table contentpilot_private.sports_image_skips (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  project_id uuid,
  post_id uuid not null,
  post_version integer not null check (post_version >= 1),
  destination_id uuid,
  stage text not null check (stage in ('auto_claim','queue_claim','app_gate','record')),
  reason_code text not null check (reason_code in ('no_image','image_invalid','image_qc_rejected','image_evidence_missing',
    'image_model_unavailable','image_timeout','image_policy_stale')),
  created_at timestamptz not null default clock_timestamp()
);
create unique index sports_image_skips_once on contentpilot_private.sports_image_skips
  (post_id, post_version, coalesce(destination_id, '00000000-0000-0000-0000-000000000000'::uuid), reason_code);
create index sports_image_skips_recent on contentpilot_private.sports_image_skips (workspace_id, created_at desc);
alter table contentpilot_private.sports_image_skips enable row level security;
revoke all on contentpilot_private.sports_image_skips from public, anon, authenticated, service_role;

-- The sha256 of the bytes currently stored for (post, version); null when absent/empty/undecodable.
create function contentpilot_private.rss_image_hash(p_post_id uuid, p_version integer)
returns bytea language plpgsql stable security definer set search_path = '' as $$
declare v text;
begin
  if p_version = 1 then
    select i.image_base64 into v from public.sports_news_items i where i.post_id = p_post_id;
  else
    select r.image_base64 into v from public.sports_news_revision_photos r where (r.post_id, r.post_version) = (p_post_id, p_version);
  end if;
  if v is null or v = '' then return null; end if;
  begin
    return case when octet_length(decode(v, 'base64')) > 0 then sha256(decode(v, 'base64')) end;
  exception when others then return null; end;
end $$;
revoke all on function contentpilot_private.rss_image_hash(uuid,integer) from public, anon, authenticated, service_role;

-- True for manual (non-RSS) posts, and for RSS posts whose stored bytes match accepted evidence for this exact version.
create function contentpilot_private.rss_image_ok(p_post_id uuid, p_version integer)
returns boolean language sql stable security definer set search_path = '' as $$
  select case
    when not exists (select 1 from public.sports_news_items i where i.post_id = p_post_id) then true
    else coalesce((select e.decision = 'accept' and e.image_sha256 = contentpilot_private.rss_image_hash(p_post_id, p_version)
                   from contentpilot_private.sports_image_evidence e
                   where (e.post_id, e.post_version) = (p_post_id, p_version)), false)
  end
$$;
revoke all on function contentpilot_private.rss_image_ok(uuid,integer) from public, anon, authenticated, service_role;

create function contentpilot_private.log_image_skip(
  p_workspace_id uuid, p_project_id uuid, p_post_id uuid, p_version integer, p_destination_id uuid, p_stage text, p_reason text
) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into contentpilot_private.sports_image_skips(workspace_id, project_id, post_id, post_version, destination_id, stage, reason_code)
  values (p_workspace_id, p_project_id, p_post_id, p_version, p_destination_id, p_stage, p_reason)
  on conflict do nothing;
  -- Retention: keep the log small (30 days), a few rows per call.
  delete from contentpilot_private.sports_image_skips s where s.id in (
    select x.id from contentpilot_private.sports_image_skips x
    where x.workspace_id = p_workspace_id and x.created_at < clock_timestamp() - interval '30 days' limit 20);
end $$;
revoke all on function contentpilot_private.log_image_skip(uuid,uuid,uuid,integer,uuid,text,text) from public, anon, authenticated, service_role;

-- Worker records ACCEPT evidence for the bytes it just stored. The hash is computed here, never supplied by the caller.
create function public.attest_sports_image(p_workspace_id uuid, p_post_id uuid, p_post_version integer, p_policy_version text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare h bytea;
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if p_policy_version is null or char_length(p_policy_version) not between 1 and 40 then
    raise exception 'Invalid policy version' using errcode = '22023';
  end if;
  if not exists (select 1 from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id)) then
    return false;
  end if;
  h := contentpilot_private.rss_image_hash(p_post_id, p_post_version);
  if h is null then return false; end if;
  insert into contentpilot_private.sports_image_evidence(post_id, post_version, workspace_id, image_sha256, policy_version, recorded_by)
  values (p_post_id, p_post_version, p_workspace_id, h, p_policy_version, (select auth.uid()))
  on conflict (post_id, post_version) do update
    set image_sha256 = excluded.image_sha256, policy_version = excluded.policy_version,
        recorded_by = excluded.recorded_by, recorded_at = clock_timestamp()
    where contentpilot_private.sports_image_evidence.workspace_id = p_workspace_id;
  return true;
end $$;
revoke all on function public.attest_sports_image(uuid,uuid,integer,text) from public, anon, authenticated, service_role;
grant execute on function public.attest_sports_image(uuid,uuid,integer,text) to authenticated;

-- App-level skip (no_image / image_invalid / QC reject codes) for the worker; bounded and deduplicated.
create function public.record_sports_image_skip(
  p_workspace_id uuid, p_project_id uuid, p_post_id uuid, p_post_version integer, p_destination_id uuid, p_stage text, p_reason text
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if not exists (select 1 from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id)) then
    return;
  end if;
  perform contentpilot_private.log_image_skip(p_workspace_id, p_project_id, p_post_id, p_post_version, p_destination_id, p_stage, p_reason);
end $$;
revoke all on function public.record_sports_image_skip(uuid,uuid,uuid,integer,uuid,text,text) from public, anon, authenticated, service_role;
grant execute on function public.record_sports_image_skip(uuid,uuid,uuid,integer,uuid,text,text) to authenticated;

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
           and a.slot=current_slot) >= cfg.posts_per_scan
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

  -- Unsafe RSS rows stay queued (never deleted or failed); each is logged once per (post, version, destination, reason).
  perform contentpilot_private.log_image_skip(q.workspace_id, null, q.post_id, q.post_version, q.destination_id, 'queue_claim', 'image_evidence_missing')
    from public.publish_deliveries q
    join public.publishing_destinations d on d.id = q.destination_id
   where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
     and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
     and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
     and not contentpilot_private.rss_image_ok(q.post_id, q.post_version)
   limit 20;

  return query
  with candidates as (
    select q.id
    from public.publish_deliveries q
    join public.publishing_destinations d on d.id = q.destination_id
    where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
      and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
      and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
      -- FN11-B2: RSS posts need trusted accepted-image evidence for exactly this version (manual non-RSS posts are exempt).
      and contentpilot_private.rss_image_ok(q.post_id, q.post_version)
      -- Fail safe: a destination without an explicit Semi/Auto configuration never delivers (missing = Off).
      and exists (select 1 from contentpilot_private.sports_automation_modes m
        where m.workspace_id = p_workspace_id and m.destination_id = q.destination_id and m.mode in ('semi','auto'))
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

revoke all on function public.claim_sports_auto_publish(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.claim_sports_auto_publish(uuid,uuid,uuid,uuid) to authenticated;
revoke all on function public.claim_social_deliveries(uuid, uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.claim_social_deliveries(uuid, uuid[]) to authenticated;

commit;
