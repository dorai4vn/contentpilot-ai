-- CP08 phase 5, checkpoint A (design rev. 5 §6.4 G1/G3/G4.1, test C-13/C-14): worker-authenticated, READ-ONLY cp08_precall_check. INCOMPLETE phase:
-- pq_abort_before_call, late-success evidence and retention protection are LATER checkpoints (not in this migration). Purely additive: two new functions, no table/ACL/existing-function change.
-- cp08_precall_check(delivery, lease_token, fence) is called by the worker right before the provider call. It writes NOTHING (no quota, no approval, no audit):
--   authenticates the ORIGINAL sender (pq_attempt_fences.worker_id = auth.uid(), current fence, token hash, unexpired lease, state 'sending', current attempt open) -> CP710 otherwise,
--   then re-runs §6.2 steps 1-4 (gate, stops over the CURRENT group set read twice, mode/window/schedule/opt-in, eligibility) with the G3 lock order: advisory SHARED
--   automation:<ws><project> once, BEFORE every CP08 lock. VOLATILE + READ COMMITTED (else hard 'isolation_level_invalid') so each statement has a fresh snapshot.
-- Result classes (G1 table): 'allow' | 'deny:<recoverable precall code>' (incl. cp08_off, the deliberate precall exception) | hard => raise CP714 (worker must NOT call the provider, must NOT abort).
-- Step 4 is a deliberate copy of cp08_authorize steps 1-4 (phase 4 is left untouched); a shared extraction can come with the abort checkpoint.
-- Down: supabase/rollback/20261221090000_cp08_phase5_precall_check_down.sql (drops both functions).
begin;

create function contentpilot_private.cp08_precall_gate(p_delivery_id uuid) returns text
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare
  d public.pq_deliveries; v_proj uuid; v_hub_status text; c public.social_channels; ca public.cp08_channel_automation;
  v_enabled boolean; v_grp1 uuid[]; v_grp2 uuid[]; s record; v_n integer := 0; v_stop text;
  v_pmode text; v_pdest uuid; v_route text; v_rdest uuid; v_cmode text; v_eff text; v_win uuid; v_now timestamp; v_min integer; v_dow integer;
begin
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  if d.id is null then return 'deny:cp08_not_installed'; end if;
  if current_setting('transaction_isolation') <> 'read committed' then return 'deny:isolation_level_invalid'; end if;
  select h.project_id, h.status into v_proj, v_hub_status from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id);
  if v_proj is null then return 'deny:internal'; end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('automation:' || d.workspace_id::text || v_proj::text, 0)); -- G3: once, before every CP08 lock

  select s2.send_enabled into v_enabled from contentpilot_private.cp08_hub_settings s2 where (s2.workspace_id, s2.hub_id) = (d.workspace_id, d.hub_id) for share;
  if v_enabled is distinct from true then return 'deny:cp08_off'; end if;

  select coalesce(array_agg(m.group_id order by m.group_id), '{}') into v_grp1 from public.channel_group_members m where m.channel_id = d.channel_id;
  v_stop := null;
  for s in select st.scope_kind, st.active from public.cp08_stops st
            where st.workspace_id = d.workspace_id and st.hub_id = d.hub_id
              and ((st.scope_kind = 'hub' and st.scope_id = d.hub_id) or (st.scope_kind = 'channel' and st.scope_id = d.channel_id) or (st.scope_kind = 'group' and st.scope_id = any (v_grp1)))
            order by st.scope_id for share loop
    v_n := v_n + 1;
    if s.active and v_stop is null then v_stop := 'deny:stopped_' || s.scope_kind; end if;
  end loop;
  select coalesce(array_agg(m.group_id order by m.group_id), '{}') into v_grp2 from public.channel_group_members m where m.channel_id = d.channel_id; -- fresh snapshot re-read
  if v_grp1 is distinct from v_grp2 then return 'deny:membership_changed'; end if;
  if v_n <> 2 + coalesce(array_length(v_grp1, 1), 0) then return 'deny:stop_state_missing'; end if;
  if v_stop is not null then return v_stop; end if;

  select m.mode, m.destination_id into v_pmode, v_pdest from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (d.workspace_id, v_proj) for share;
  select * into ca from public.cp08_channel_automation x where x.channel_id = d.channel_id for share;
  v_cmode := case when ca.channel_id is not null and ca.participates then ca.configured_mode else 'off' end;
  v_eff := case when coalesce(v_pmode, 'off') = 'off' or v_cmode = 'off' then 'off' when v_pmode = 'semi' or v_cmode = 'semi' then 'semi' else 'auto' end;
  if v_eff = 'off' then return 'deny:mode_off'; end if;
  select r2.route, r2.destination_id into v_route, v_rdest from contentpilot_private.sports_delivery_routes r2 where (r2.workspace_id, r2.project_id) = (d.workspace_id, v_proj) for share;
  if v_route is distinct from 'dynamic' or v_rdest is distinct from v_pdest then return 'deny:channel_ineligible'; end if;
  if v_eff = 'auto' then
    select w.id into v_win from contentpilot_private.sports_auto_publish_windows w
     where (w.workspace_id, w.project_id) = (d.workspace_id, v_proj) and w.destination_id = v_pdest and not w.persistent and w.starts_at <= clock_timestamp() and w.ends_at > clock_timestamp()
       and w.ends_at <= w.starts_at + interval '8 hours' limit 1 for share;
    if v_win is null then
      select w.id into v_win from contentpilot_private.sports_auto_publish_windows w
       where (w.workspace_id, w.project_id) = (d.workspace_id, v_proj) and w.destination_id = v_pdest and w.persistent and w.ends_at = 'infinity' and w.starts_at <= clock_timestamp() limit 1 for share;
      if v_win is null then return 'deny:auto_window_expired'; end if;
      if not ca.auto_persistent_opt_in then return 'deny:auto_not_opted_in'; end if;
    end if;
    v_now := clock_timestamp() at time zone 'Asia/Dubai';
    v_min := extract(hour from v_now)::integer * 60 + extract(minute from v_now)::integer;
    v_dow := extract(isodow from v_now)::integer - 1;
    -- min-gap: the current attempt's own row (o.id = d.id) is excluded, as in cp08_authorize
    if ca.window_start_min is null or v_min < ca.window_start_min or v_min >= ca.window_end_min or ((ca.days_mask >> v_dow) & 1) = 0
       or exists (select 1 from public.pq_deliveries o where o.channel_id = d.channel_id and o.id <> d.id and o.state in ('sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual')
                    and o.updated_at > clock_timestamp() - make_interval(mins => ca.min_gap_minutes)) then
      return 'deny:not_scheduled';
    end if;
  end if;

  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (d.workspace_id, d.hub_id, d.channel_id);
  if v_hub_status is distinct from 'active' or c.id is null or c.status <> 'active' or not c.enabled or c.credential_status <> 'active' or c.credential_version <> d.credential_version
     or exists (select 1 from public.channel_groups g where g.id = any (v_grp1) and g.status <> 'active') then
    return 'deny:channel_ineligible';
  end if;
  return 'allow';
end $$;
revoke all on function contentpilot_private.cp08_precall_gate(uuid) from public, anon, authenticated, service_role;

create function public.cp08_precall_check(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns text
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare v_ws uuid; v_hub uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; f contentpilot_private.pq_attempt_fences; v_open boolean; v_res text;
begin
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  -- read-only: plain reads (no FOR UPDATE) so a concurrent abort/finish is never blocked by the check
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = p_delivery_id;
  select * into f from contentpilot_private.pq_attempt_fences x where x.delivery_id = p_delivery_id and x.attempt_no = d.attempt_count;
  select (a.ended_at is null) into v_open from public.pq_delivery_attempts a where a.delivery_id = p_delivery_id and a.attempt_no = d.attempt_count;
  if d.state <> 'sending' or p_lease_token is null or p_fence is null or l.delivery_id is null or f.delivery_id is null or v_open is distinct from true
     or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence or f.fence is distinct from p_fence
     or f.worker_id is distinct from (select auth.uid()) or l.worker_id is distinct from (select auth.uid())
     or f.lease_token_hash is distinct from encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex')
     or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  v_res := contentpilot_private.cp08_precall_gate(p_delivery_id);
  -- G1 allowlist (precall subset of the recoverable codes + cp08_off); anything else is HARD: no provider call, no abort
  if v_res = 'allow' then return 'allow'; end if;
  if v_res = any (array['deny:mode_off', 'deny:auto_window_expired', 'deny:not_scheduled', 'deny:auto_not_opted_in', 'deny:stopped_hub', 'deny:stopped_group', 'deny:stopped_channel',
                        'deny:stop_state_missing', 'deny:membership_changed', 'deny:channel_ineligible', 'deny:cp08_off']) then
    return v_res;
  end if;
  raise exception 'precall_hard_deny' using errcode = 'CP714';
end $$;
revoke all on function public.cp08_precall_check(uuid, uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function public.cp08_precall_check(uuid, uuid, bigint) to authenticated;

commit;
