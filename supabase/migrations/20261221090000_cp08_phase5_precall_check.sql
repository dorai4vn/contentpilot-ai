-- CP08 phase 5, checkpoints A+B (design rev. 5 §6.4 G1/G3/G4.1-6, test C-13/C-14, AO/AB): worker-authenticated, READ-ONLY cp08_precall_check + pq_abort_before_call. INCOMPLETE phase:
-- late-success evidence (G4.7) and retention protection are LATER checkpoints (not in this migration). B adds: pq_abort_before_call, two narrow state edges (sending->held, held->reconciled_sent) via create-or-replace of pq_delivery_edge_ok.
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

  select h.status into v_hub_status from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id); -- READ COMMITTED: fresh at the eligibility stage, not the pre-advisory value
  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (d.workspace_id, d.hub_id, d.channel_id);
  if v_hub_status is distinct from 'active' or c.id is null or c.status <> 'active' or not c.enabled or c.credential_status <> 'active' or c.credential_version <> d.credential_version
     or exists (select 1 from public.channel_groups g where g.id = any (v_grp1) and g.status <> 'active') then
    return 'deny:channel_ineligible';
  end if;
  return 'allow';
end $$;
revoke all on function contentpilot_private.cp08_precall_gate(uuid) from public, anon, authenticated, service_role;

-- Exact sender identity (plain reads, no locks, no writes): original worker + current fence + token hash + live lease + state 'sending' + current attempt still open.
create function contentpilot_private.cp08_precall_identity(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns boolean
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare d public.pq_deliveries; l contentpilot_private.pq_leases; f contentpilot_private.pq_attempt_fences; v_open boolean;
begin
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = p_delivery_id;
  select * into f from contentpilot_private.pq_attempt_fences x where x.delivery_id = p_delivery_id and x.attempt_no = d.attempt_count;
  select (a.ended_at is null) into v_open from public.pq_delivery_attempts a where a.delivery_id = p_delivery_id and a.attempt_no = d.attempt_count;
  return not (d.state is distinct from 'sending' or p_lease_token is null or p_fence is null or l.delivery_id is null or f.delivery_id is null or v_open is distinct from true
     or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence or f.fence is distinct from p_fence
     or f.worker_id is distinct from (select auth.uid()) or l.worker_id is distinct from (select auth.uid())
     or f.lease_token_hash is distinct from encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex')
     or l.lease_expires_at <= clock_timestamp());
end $$;
revoke all on function contentpilot_private.cp08_precall_identity(uuid, uuid, bigint) from public, anon, authenticated, service_role;

create function public.cp08_precall_check(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns text
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare v_ws uuid; v_hub uuid; v_res text;
begin
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  -- read-only: plain reads (no FOR UPDATE) so a concurrent abort/finish is never blocked by the check
  if not contentpilot_private.cp08_precall_identity(p_delivery_id, p_lease_token, p_fence) then raise exception 'stale_lease' using errcode = 'CP710'; end if;
  v_res := contentpilot_private.cp08_precall_gate(p_delivery_id);
  -- the gate may have waited (advisory / stop locks): abort, finish or lease expiry can have happened meanwhile => re-verify the SAME identity before any allow (fail closed)
  if not contentpilot_private.cp08_precall_identity(p_delivery_id, p_lease_token, p_fence) then raise exception 'stale_lease' using errcode = 'CP710'; end if;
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

-- ---------------------------------------------------------------------------
-- Checkpoint B: two narrow edges (G4.2 ii / G4.7). Only the sending->held edge is used by pq_abort_before_call; held->reconciled_sent is reserved for the late-success checkpoint.
-- Everything else of the CP07 edge table is unchanged (the down restores the exact previous body).
-- ---------------------------------------------------------------------------
create or replace function contentpilot_private.pq_delivery_edge_ok(p_from text, p_to text) returns boolean
language sql immutable set search_path = '' as $$
  select p_from = p_to or (p_from, p_to) in (
    ('held', 'queued'), ('held', 'cancelled'),
    ('queued', 'leased'), ('queued', 'held'), ('queued', 'cancelled'),
    ('leased', 'queued'), ('leased', 'held'), ('leased', 'sending'), ('leased', 'cancelled'),
    ('sending', 'sent'), ('sending', 'queued'), ('sending', 'dead'), ('sending', 'outcome_unknown'),
    ('outcome_unknown', 'reconciled_sent'), ('outcome_unknown', 'queued'), ('outcome_unknown', 'needs_manual'),
    ('needs_manual', 'reconciled_sent'), ('needs_manual', 'queued'), ('needs_manual', 'cancelled'),
    ('dead', 'queued'), ('dead', 'needs_manual'),
    -- late_report: any non-terminal state except held
    ('queued', 'reconciled_sent'), ('leased', 'reconciled_sent'), ('sending', 'reconciled_sent'), ('dead', 'reconciled_sent'),
    -- CP08 phase 5: pq_abort_before_call (sending -> held, never -> queued) and late success on a held (aborted) delivery
    ('sending', 'held'), ('held', 'reconciled_sent'))
$$;

-- G4.2: the ORIGINAL sender (exact worker/token/fence, live lease, state sending, current attempt open) reports it did NOT call the provider for a precall-deny.
-- Lock order = begin_send (pq settings -> variant -> delivery -> lease), then G3 automation advisory SHARED, then the project-day quota advisory (as cp08_quota_reserve).
-- Not proof of "not sent" (worker observation only): attempt still counts, approval NOT refunded, no auto-requeue (held; only pq_release + full begin_send, which G2 refuses when attempts are exhausted).
create function public.pq_abort_before_call(p_delivery_id uuid, p_lease_token uuid, p_fence bigint, p_code text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '3s' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; v_proj uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; f contentpilot_private.pq_attempt_fences; a public.pq_delivery_attempts;
  e record; v_day date; v_n integer := 0; v_ins integer; v_upd integer;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  -- hard code rejection: exactly the precall subset of the G1 recoverable codes (+ cp08_off); anything else (hard, NULL, unknown, 'allow') is refused with no write
  if p_code is null or p_code <> all (array['mode_off', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'stopped_hub', 'stopped_group', 'stopped_channel',
                                            'stop_state_missing', 'membership_changed', 'channel_ineligible', 'cp08_off']) then
    raise exception 'send_denied' using errcode = 'CP714';
  end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = d.id for update;
  select * into f from contentpilot_private.pq_attempt_fences x where x.delivery_id = d.id and x.attempt_no = d.attempt_count;
  select * into a from public.pq_delivery_attempts x where (x.delivery_id, x.attempt_no) = (d.id, d.attempt_count) for update;
  if d.state <> 'sending' or p_lease_token is null or p_fence is null or l.delivery_id is null or f.delivery_id is null or a.ended_at is not null or a.delivery_id is null
     or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence or f.fence is distinct from p_fence
     or f.worker_id is distinct from (select auth.uid()) or l.worker_id is distinct from (select auth.uid())
     or f.lease_token_hash is distinct from encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex')
     or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  select h.project_id into v_proj from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id);
  perform pg_advisory_xact_lock_shared(hashtextextended('automation:' || d.workspace_id::text || v_proj::text, 0)); -- G3: once, before every CP08 lock
  -- quota: release exactly the units reserved for THIS attempt, on the ORIGINAL scope/day of each 'reserved' event (not "today", not the current config)
  for v_day in select distinct q.dubai_day from contentpilot_private.cp08_quota_events q
                where q.delivery_id = d.id and q.attempt_no = d.attempt_count and q.kind = 'reserved' order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended('cp08_quota:' || d.workspace_id::text || ':' || v_proj::text || ':' || v_day::text, 0));
  end loop;
  -- no subtransaction: an underflow raises and rolls back the WHOLE abort (attempt stays open; the sweeper settles outcome_unknown)
  for e in select q.scope_kind, q.scope_ref, q.dubai_day from contentpilot_private.cp08_quota_events q
            where q.delivery_id = d.id and q.attempt_no = d.attempt_count and q.kind = 'reserved' order by q.scope_kind, q.scope_ref loop
    insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind)
      values (d.workspace_id, d.hub_id, v_proj, d.id, d.attempt_count, e.scope_kind, e.scope_ref, e.dubai_day, 'released_precall') on conflict do nothing; -- UNIQUE: never released twice
    get diagnostics v_ins = row_count;
    if v_ins = 1 then
      update contentpilot_private.cp08_quota_ledger g set used = g.used - 1, updated_at = now()
       where (g.workspace_id, g.scope_kind, g.scope_ref, g.dubai_day) = (d.workspace_id, e.scope_kind, e.scope_ref, e.dubai_day) and g.used >= 1;
      get diagnostics v_upd = row_count;
      if v_upd = 0 then raise exception 'abort_quota_underflow' using errcode = 'CP714'; end if;
      v_n := v_n + 1;
    end if;
  end loop;
  update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = 'transient_prelive', error_code = 'aborted_precall' where (delivery_id, attempt_no) = (d.id, d.attempt_count);
  update public.pq_deliveries set state = 'held', held_reason = p_code where id = d.id;
  perform contentpilot_private.pq_drop_lease(d.id);
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (d.workspace_id, d.hub_id, (select auth.uid()), 'pq_aborted_precall', jsonb_build_object('delivery_id', d.id, 'attempt_no', d.attempt_count, 'code', p_code));
  if v_n > 0 then
    insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (d.workspace_id, d.hub_id, (select auth.uid()), 'quota_released', jsonb_build_object('kind', 'quota_released', 'count', v_n));
  end if;
  return jsonb_build_object('result', 'aborted', 'state', 'held', 'reason', p_code, 'attempt_no', d.attempt_count, 'released', v_n, 'attempts_exhausted', d.attempt_count >= d.max_attempts);
end $$;
revoke all on function public.pq_abort_before_call(uuid, uuid, bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.pq_abort_before_call(uuid, uuid, bigint, text) to authenticated;

commit;
