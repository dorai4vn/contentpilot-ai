-- CP08 phase 0 / DR-5 (design CP08_DESIGN.md §6.4 G1, §16 phase 0): ONLY `CREATE OR REPLACE public.pq_begin_send`. A RECOVERABLE denial from the CP08 hook is now committed
-- (held + audit, lease dropped => pq_leases.fence +1 once) instead of rolled back by `raise send_denied`. Signature, grants, owner and search_path are unchanged (replace keeps the ACL).
-- The hook stays the CP07 DENY stub `deny:cp08_not_installed`, which is HARD (not in the allowlist) => observable behaviour on main is identical to CP07. No CP08 table, quota,
-- approval, abort, precall or new state edge. Hard = anything not an exact allowlisted `deny:<code>` (NULL, unknown, error from the hook): still `raise CP714`/rollback, 0 writes.
-- No new attempt row, no new pq_attempt_fences row, attempt_count unchanged. Down: supabase/rollback/20261216090000_cp08_phase0_dr5_begin_send_down.sql (restores the CP07 body).
begin;
create or replace function public.pq_begin_send(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; v_reason text; v_no integer; v_auth text; v_code text;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = d.id for update;
  if d.state <> 'leased' or p_lease_token is null or p_fence is null or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence
     or l.worker_id is distinct from (select auth.uid()) or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  v_reason := contentpilot_private.pq_h1_reason(d.workspace_id, d.hub_id, d.variant_id, d.revision, d.snapshot_id, d.asset_id, d.spec_key, d.credential_version);
  if v_reason is not null then
    update public.pq_deliveries set state = 'held', held_reason = 'h1_stale' where id = d.id;
    perform contentpilot_private.pq_drop_lease(d.id);
    return jsonb_build_object('result', 'held', 'reason', 'h1_stale');
  end if;
  v_auth := contentpilot_private.pq_send_authorization(d.id); -- an error inside the hook propagates: hard, rolled back
  if v_auth is distinct from 'allow' then
    -- dr5_recoverable_allowlist (exact match; must equal design §6.4 G1 "Phục hồi được", test DR-6)
    v_code := case when pg_catalog.left(v_auth, 5) = 'deny:' and pg_catalog.substr(v_auth, 6) = any (array['mode_off', 'approval_required', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'quota_exhausted', 'stopped_hub', 'stopped_group', 'stopped_channel', 'stop_state_missing', 'membership_changed', 'channel_ineligible', 'profile_limit', 'image_gate', 'duplicate']::text[])
                   then pg_catalog.substr(v_auth, 6) end;
    if v_code is null then raise exception 'send_denied' using errcode = 'CP714'; end if; -- hard: NULL / unknown / cp08_off / cp08_not_installed / anything else
    update public.pq_deliveries set state = 'held', held_reason = v_code where id = d.id;
    perform contentpilot_private.pq_drop_lease(d.id);
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (d.workspace_id, d.hub_id, (select auth.uid()), 'pq_send_denied', jsonb_build_object('delivery_id', d.id, 'code', v_code));
    return jsonb_build_object('result', 'held', 'reason', v_code);
  end if;
  v_no := d.attempt_count + 1;
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (d.workspace_id, d.hub_id, d.id, v_no, d.variant_id, d.revision);
  insert into contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash, worker_id)
    values (d.id, v_no, l.fence, encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex'), (select auth.uid()));
  update public.pq_deliveries set state = 'sending', attempt_count = v_no where id = d.id;
  update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() + make_interval(secs => contentpilot_private.pq_cfg(d.workspace_id, 'lease_sending_s', 90)) where delivery_id = d.id;
  return jsonb_build_object('result', 'sending', 'attempt_no', v_no, 'fence', l.fence);
end $$;
commit;
