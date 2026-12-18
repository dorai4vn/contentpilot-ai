-- CP08 phase 4 (design docs/architecture/CP08_DESIGN.md rev. 5 §6.1-6.3, §6.4 G1-G3, §8, §15-16 phase 4): the REAL private send-authorization hook. Default OFF.
-- Replaces ONLY contentpilot_private.pq_send_authorization (CREATE OR REPLACE: signature (uuid) returns text, owner, ACL = no API role, search_path='' preserved;
-- STABLE sql -> VOLATILE plpgsql). pq_release_authorization (G2) and public.pq_begin_send are NOT touched (begin_send already commits recoverable denials, phase 0).
-- Closed by default: cp08_hub_settings.send_enabled absent/false => 'deny:cp08_off' (HARD in begin_send: CP714 rollback, 0 writes, same as the CP07 stub). Nothing here
-- sets send_enabled, adds a positive cap, calls a provider/network, or touches workflow/settings. An unknown delivery id keeps the legacy hard 'deny:cp08_not_installed'.
-- Order (§6.2): advisory SHARED automation:<ws><project> (once, before every CP08 lock; same key as set_sports_automation_mode / set_sports_delivery_route, which take it
--   EXCLUSIVE) -> 1 gate -> 2 stops (SHARE, id order, group set read twice) -> 3 mode/window/schedule (SHARE) -> 4 eligibility -> 6 image gate (H1 re-assert)
--   -> 7 approval FOR UPDATE (read only) -> 8 dedup (read only) -> 9 ONE subtransaction: quota reserve (all scopes) + approval consume + audit. Steps 1-8 write nothing.
--   Any failure in step 9 rolls the whole block back (no counter/event/approval/audit change) and returns the deny code; exactly one `return 'allow'`, at the end.
-- Hard errors (SQL error, lock timeout, deadlock) inside step 9 => 'deny:internal' (hard: begin_send rolls back the outer tx). READ COMMITTED is required (else hard deny).
-- Step 5 (profile limits): the CP05 system technical limits (src/lib/content-profiles/system-rules.ts technicalLimit: telegram 4096 text / 1024 caption, discord 2000,
--   facebook 60000, UTF-16 code units) are recomputed on the EXACT revision/snapshot being sent => deny:profile_limit. Non-system (hub/platform/brand/channel) profile text
--   limits are not represented in SQL and are NOT recomputed here (documented gap). Semi also requires the approval content_sha256 to equal the revision's (exact hash).
-- Finite lock timeout: the function-level SET lock_timeout='3s' bounds every lock wait; a timeout in steps 1-8 propagates (hard, outer tx rolls back), in step 9 => deny:internal (hard).
-- G2: pq_release_authorization becomes a READ-ONLY preflight (same checks, FOR SHARE on the approval, no quota, no consume, no audit, no write).
--   Both hooks are thin wrappers over contentpilot_private.cp08_authorize(delivery, consume) which holds the single `return 'allow'`.
-- Route: must be dynamic with destination = mode row destination = window destination (both hooks); the route's single channel is NOT compared to the delivery channel (multi-channel snapshot).
-- CP05 system FORMAT rules: none is machine-readable in SQL (discord no-mass-mention is adapter-enforced) -> traced as unavailable, not invented.
-- Known gaps (design phase 5/other, NOT in this migration): cp08_precall_check / pq_abort_before_call / late evidence.
-- Audit: cp08_detail_ok gains the two Auto source enums (auto_timed, auto_persistent) so the allow audit can name the source (P-8). Down restores the exact previous bodies.
begin;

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
                   'quota_reserved', 'quota_released', 'quota_reinstated', 'late_success', 'denied', 'auto_timed', 'auto_persistent'))))
$$;

create or replace function contentpilot_private.cp08_authorize(p_delivery_id uuid, p_consume boolean) returns text
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare
  r public.cv_variant_revisions; v_plat text; v_len integer; v_lim integer;
  d public.pq_deliveries; v_proj uuid; v_hub_status text; c public.social_channels; ca public.cp08_channel_automation; a public.cp08_approvals;
  v_enabled boolean; v_grp1 uuid[]; v_grp2 uuid[]; s record; v_n integer := 0; v_stop text;
  v_pmode text; v_pdest uuid; v_route text; v_rdest uuid; v_cmode text; v_eff text; v_src text; v_win uuid; v_now timestamp; v_min integer; v_dow integer; v_img text; v_q jsonb; v_out text;
begin
  if p_delivery_id is null then return 'deny:cp08_not_installed'; end if;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  if d.id is null then return 'deny:cp08_not_installed'; end if; -- unknown delivery: legacy hard deny
  if current_setting('transaction_isolation') <> 'read committed' then return 'deny:isolation_level_invalid'; end if;
  select h.project_id, h.status into v_proj, v_hub_status from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id);
  if v_proj is null then return 'deny:internal'; end if;
  -- G3: the shared project serialization lock, once, BEFORE any CP08 lock (CP07 variant/delivery/lease locks are already held by begin_send).
  perform pg_advisory_xact_lock_shared(hashtextextended('automation:' || d.workspace_id::text || v_proj::text, 0));

  -- 1. gate: absent/false = DENY
  select s2.send_enabled into v_enabled from contentpilot_private.cp08_hub_settings s2 where (s2.workspace_id, s2.hub_id) = (d.workspace_id, d.hub_id) for share;
  if v_enabled is distinct from true then return 'deny:cp08_off'; end if;

  -- 2. stops: HUB, current groups, channel; SHARE locks by id; group set read again after the locks (statement 2 = fresh snapshot)
  select coalesce(array_agg(m.group_id order by m.group_id), '{}') into v_grp1 from public.channel_group_members m where m.channel_id = d.channel_id;
  v_stop := null;
  for s in select st.scope_kind, st.active from public.cp08_stops st
            where st.workspace_id = d.workspace_id and st.hub_id = d.hub_id
              and ((st.scope_kind = 'hub' and st.scope_id = d.hub_id) or (st.scope_kind = 'channel' and st.scope_id = d.channel_id) or (st.scope_kind = 'group' and st.scope_id = any (v_grp1)))
            order by st.scope_id for share loop
    v_n := v_n + 1;
    if s.active and v_stop is null then v_stop := 'deny:stopped_' || s.scope_kind; end if;
  end loop;
  select coalesce(array_agg(m.group_id order by m.group_id), '{}') into v_grp2 from public.channel_group_members m where m.channel_id = d.channel_id;
  if v_grp1 is distinct from v_grp2 then return 'deny:membership_changed'; end if;
  if v_n <> 2 + coalesce(array_length(v_grp1, 1), 0) then return 'deny:stop_state_missing'; end if;
  if v_stop is not null then return v_stop; end if;

  -- 3. effective mode = min(project mode, channel configured mode); absent row = Off; Auto needs a timed (<= 8 h) window or a persistent window + explicit opt-in
  select m.mode, m.destination_id into v_pmode, v_pdest from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (d.workspace_id, v_proj) for share;
  select * into ca from public.cp08_channel_automation x where x.channel_id = d.channel_id for share;
  v_cmode := case when ca.channel_id is not null and ca.participates then ca.configured_mode else 'off' end;
  v_eff := case when coalesce(v_pmode, 'off') = 'off' or v_cmode = 'off' then 'off' when v_pmode = 'semi' or v_cmode = 'semi' then 'semi' else 'auto' end;
  if v_eff = 'off' then return 'deny:mode_off'; end if;
  -- route (fail closed, both hooks): the project route must be DYNAMIC and its destination must be the mode row's destination (legacy route never releases).
  -- The route's single channel is deliberately NOT compared to the delivery channel (multi-channel snapshot contract, owner rev5 clarification).
  select r2.route, r2.destination_id into v_route, v_rdest from contentpilot_private.sports_delivery_routes r2 where (r2.workspace_id, r2.project_id) = (d.workspace_id, v_proj) for share;
  if v_route is distinct from 'dynamic' or v_rdest is distinct from v_pdest then return 'deny:channel_ineligible'; end if;
  if v_eff = 'auto' then
    select w.id into v_win from contentpilot_private.sports_auto_publish_windows w
     where (w.workspace_id, w.project_id) = (d.workspace_id, v_proj) and w.destination_id = v_pdest and not w.persistent and w.starts_at <= clock_timestamp() and w.ends_at > clock_timestamp()
       and w.ends_at <= w.starts_at + interval '8 hours' limit 1 for share;
    if v_win is not null then v_src := 'auto_timed';
    else
      select w.id into v_win from contentpilot_private.sports_auto_publish_windows w
       where (w.workspace_id, w.project_id) = (d.workspace_id, v_proj) and w.destination_id = v_pdest and w.persistent and w.ends_at = 'infinity' and w.starts_at <= clock_timestamp() limit 1 for share;
      if v_win is null then return 'deny:auto_window_expired'; end if;
      if not ca.auto_persistent_opt_in then return 'deny:auto_not_opted_in'; end if;
      v_src := 'auto_persistent';
    end if;
    -- schedule / minimum gap constrain BOTH Auto sources (design §4/§19; Asia/Dubai local time, days_mask bit 0 = Monday)
    v_now := clock_timestamp() at time zone 'Asia/Dubai';
    v_min := extract(hour from v_now)::integer * 60 + extract(minute from v_now)::integer;
    v_dow := extract(isodow from v_now)::integer - 1;
    if ca.window_start_min is null or v_min < ca.window_start_min or v_min >= ca.window_end_min or ((ca.days_mask >> v_dow) & 1) = 0
       or exists (select 1 from public.pq_deliveries o where o.channel_id = d.channel_id and o.id <> d.id and o.state in ('sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual')
                    and o.updated_at > clock_timestamp() - make_interval(mins => ca.min_gap_minutes)) then
      return 'deny:not_scheduled';
    end if;
  end if;

  -- 4. eligibility again: HUB, every current group, channel enabled/active/credential/version
  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (d.workspace_id, d.hub_id, d.channel_id);
  if v_hub_status is distinct from 'active' or c.id is null or c.status <> 'active' or not c.enabled or c.credential_status <> 'active' or c.credential_version <> d.credential_version
     or exists (select 1 from public.channel_groups g where g.id = any (v_grp1) and g.status <> 'active') then
    return 'deny:channel_ineligible';
  end if;

  -- 5. CP05 system limits recomputed on the exact revision against the exact snapshot platform (UTF-16 units: code points + astral characters)
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision);
  select sn.platform into v_plat from public.content_profile_snapshots sn where (sn.workspace_id, sn.hub_id, sn.id, sn.channel_id) = (d.workspace_id, d.hub_id, d.snapshot_id, d.channel_id);
  if r.variant_id is null or r.snapshot_id <> d.snapshot_id or v_plat is distinct from d.platform then return 'deny:internal'; end if;
  v_len := char_length(r.rendered_text) + char_length(regexp_replace(r.rendered_text, '[^\U00010000-\U0010FFFF]', '', 'g'));
  v_lim := case d.platform when 'telegram' then case when d.asset_id is not null then 1024 else 4096 end when 'discord' then 2000 when 'facebook' then 60000 end;
  if v_lim is null then return 'deny:internal'; end if;
  if v_len > v_lim then return 'deny:profile_limit'; end if;

  -- 6. image / rights gate re-asserted (H1 semantics, not relaxed)
  v_img := contentpilot_private.pq_h1_reason(d.workspace_id, d.hub_id, d.variant_id, d.revision, d.snapshot_id, d.asset_id, d.spec_key, d.credential_version);
  if v_img is not null then return case when v_img in ('no_valid_image', 'asset_rights') then 'deny:image_gate' when v_img = 'channel_ineligible' then 'deny:channel_ineligible' else 'deny:internal' end; end if;

  -- 7. Semi: lock + read the exact approved, unconsumed approval (no write yet)
  if v_eff = 'semi' then
    if p_consume then
      select * into a from public.cp08_approvals x
       where (x.workspace_id, x.hub_id, x.variant_id, x.revision, x.channel_id, x.snapshot_id, x.platform, x.content_sha256) = (d.workspace_id, d.hub_id, d.variant_id, d.revision, d.channel_id, d.snapshot_id, d.platform, r.content_sha256)
         and x.status = 'approved' and x.consumed_by_delivery is null for update;
    else -- G2 preflight: share lock only, nothing written
      select * into a from public.cp08_approvals x
       where (x.workspace_id, x.hub_id, x.variant_id, x.revision, x.channel_id, x.snapshot_id, x.platform, x.content_sha256) = (d.workspace_id, d.hub_id, d.variant_id, d.revision, d.channel_id, d.snapshot_id, d.platform, r.content_sha256)
         and x.status = 'approved' and x.consumed_by_delivery is null for share;
    end if;
    if a.id is null then return 'deny:approval_required'; end if;
  end if;

  -- 8. dedup (read only): another in-flight/successful delivery for the same logical key
  if exists (select 1 from public.pq_deliveries o where (o.workspace_id, o.hub_id, o.story_id, o.channel_id, o.repost_epoch) = (d.workspace_id, d.hub_id, d.story_id, d.channel_id, d.repost_epoch)
               and o.id <> d.id and o.state in ('sending', 'sent', 'outcome_unknown', 'reconciled_sent')) then
    return 'deny:duplicate';
  end if;

  -- G2 preflight (p_consume = false) skips the write block entirely: no quota, no consume, no audit
  if p_consume then
  -- 9. the ONLY write block: one subtransaction = quota (all scopes) + approval consume + audit; any failure rolls all of it back
  begin
    v_q := contentpilot_private.cp08_quota_reserve(d.id, d.attempt_count + 1);
    if v_q is null or v_q ->> 'result' is distinct from 'reserved' then raise exception 'cp08_quota' using errcode = 'CPQ91'; end if;
    if v_eff = 'semi' then
      update public.cp08_approvals set status = 'consumed', consumed_by_delivery = d.id, consumed_at = now() where id = a.id and status = 'approved' and consumed_by_delivery is null;
      get diagnostics v_n = row_count;
      if v_n <> 1 then raise exception 'cp08_approval' using errcode = 'CPQ92'; end if;
    end if;
    insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (d.workspace_id, d.hub_id, (select auth.uid()), case when v_eff = 'semi' then 'approval_consumed' else 'quota_reserved' end,
              jsonb_build_object('mode', v_eff, 'kind', case when v_eff = 'semi' then 'consumed' else v_src end));
  exception
    when sqlstate 'CPQ91' then v_out := 'deny:quota_exhausted';
    when sqlstate 'CPQ92' then v_out := 'deny:approval_required';
    when others then v_out := 'deny:internal';
  end;
  if v_out is not null then return v_out; end if;
  end if;
  return 'allow';
end $$;
revoke all on function contentpilot_private.cp08_authorize(uuid, boolean) from public, anon, authenticated, service_role;

create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text
language plpgsql volatile security definer set search_path = '' as $$ begin return contentpilot_private.cp08_authorize(p_delivery_id, true); end $$;
create or replace function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text
language plpgsql volatile security definer set search_path = '' as $$ begin return contentpilot_private.cp08_authorize(p_delivery_id, false); end $$;
revoke all on function contentpilot_private.pq_send_authorization(uuid), contentpilot_private.pq_release_authorization(uuid) from public, anon, authenticated, service_role;

-- C-12/FQ-8 lock-order fix: set_sports_automation_mode (effective def = 20261128150000) locked the destination row BEFORE the advisory X lock while set_sports_delivery_route takes the advisory lock first => 40P01 between the two setters.
-- Only the lock order changes (auth, validation, mode semantics, signature, owner, grants unchanged; CREATE OR REPLACE keeps ACL). Down restores the exact previous body.
create or replace function public.set_sports_automation_mode(
  p_workspace_id uuid, p_project_id uuid, p_destination_id uuid, p_mode text, p_daily_quota integer,
  p_scan_interval_hours integer default null, p_posts_per_scan integer default null
) returns integer language plpgsql security definer set search_path = '' as $$
declare v_now timestamptz; v_old text; v_version integer; v_interval integer; v_posts integer; v_updated integer;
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
    where (d.id,d.workspace_id)=(p_destination_id,p_workspace_id) and d.kind='telegram' and d.status='active' for update;
  if not found then raise exception 'Active Telegram destination required' using errcode = '22023'; end if;
  v_now := clock_timestamp();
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
