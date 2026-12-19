-- CP08 phase 5 (checkpoints A+B+C) down: drops the additive functions and restores the EXACT CP07 pq_delivery_edge_ok body (no table, no data changed). Run BEFORE the phase-4 down.
-- Deliveries that moved sending->held / held->reconciled_sent keep their rows (retained business data); the guard simply refuses any further such transition.
begin;
do $$ begin
  if exists (select 1 from public.cp08_abort_late_evidence) or exists (select 1 from contentpilot_private.cp08_quota_events where kind = 'reinstated_late_success') then
    raise exception 'cp08 phase5 down refused: late-success evidence exists (immutable, retained)' using errcode = 'CP714';
  end if;
end $$;
drop function public.pq_abort_before_call(uuid, uuid, bigint, text);
drop function public.cp08_precall_check(uuid, uuid, bigint);
drop function contentpilot_private.cp08_precall_gate(uuid);
drop function contentpilot_private.cp08_precall_identity(uuid, uuid, bigint);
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
    ('queued', 'reconciled_sent'), ('leased', 'reconciled_sent'), ('sending', 'reconciled_sent'), ('dead', 'reconciled_sent'))
$$;
-- exact pre-phase5 bodies (CP07 pq_finish_delivery / pq_retention_due, CP08 phase0 pq_begin_send); ACL unchanged by CREATE OR REPLACE
create or replace function public.pq_finish_delivery(p_delivery_id uuid, p_lease_token uuid, p_fence bigint, p_outcome text, p_external_id text default null, p_error_code text default null, p_retry_after_s integer default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; f contentpilot_private.pq_attempt_fences; a public.pq_delivery_attempts;
  v_live boolean; v_code text; v_retry boolean; v_delay numeric; v_cap integer;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_lease_token is null or p_fence is null or p_outcome is null or p_outcome not in ('sent', 'rejected', 'credential_invalid', 'connect_failed', 'rate_limited', 'unknown')
     or (p_retry_after_s is not null and (p_outcome <> 'rate_limited' or p_retry_after_s < 0 or p_retry_after_s > 86400))
     or (p_outcome = 'sent') <> (p_external_id is not null and char_length(p_external_id) between 1 and 512)
     or (p_outcome = 'sent' and p_error_code is not null) or (p_outcome <> 'sent' and p_external_id is not null)
     or (p_error_code is not null and p_error_code !~ '^[a-z][a-z0-9_]{0,39}$') then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = d.id for update;
  v_live := d.state = 'sending' and l.lease_token is not distinct from p_lease_token and l.fence is not distinct from p_fence
            and l.worker_id is not distinct from (select auth.uid()) and l.lease_expires_at > clock_timestamp();
  v_code := case when p_outcome = 'credential_invalid' then 'credential_invalid' else coalesce(p_error_code, p_outcome) end;
  if v_live and p_outcome = 'rate_limited' then -- unverified 429 is NOT a "nothing happened" proof: it is unknown unless the platform flag says otherwise
    select coalesce(pg_catalog.max(c.value), 0) = 1 into v_retry from contentpilot_private.pq_config c
     where c.workspace_id = d.workspace_id and c.key = 'provider_429_rejects_' || d.platform;
    p_outcome := case when v_retry then 'rate_limited' else 'unknown' end;
  end if;
  if v_live then
    if p_outcome = 'sent' then
      update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = 'sent', external_post_id = p_external_id where (delivery_id, attempt_no) = (d.id, d.attempt_count);
      update public.pq_deliveries set state = 'sent', external_post_id = p_external_id, completed_at = now(), last_error_code = null where id = d.id;
      insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail) -- an older unknown attempt stays open: its sender is unresolved
        select d.workspace_id, d.hub_id, (select auth.uid()), 'pq_unresolved_sender', jsonb_build_object('delivery_id', d.id, 'settled_attempt', d.attempt_count, 'via', 'live', 'open_attempts', pg_catalog.count(*))
          from public.pq_delivery_attempts x where x.delivery_id = d.id and x.attempt_no <> d.attempt_count and x.ended_at is null having pg_catalog.count(*) > 0;
    elsif p_outcome in ('rejected', 'credential_invalid') or (p_outcome in ('connect_failed', 'rate_limited') and d.attempt_count >= d.max_attempts) then
      update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = case when p_outcome in ('rejected', 'credential_invalid') then 'rejected' else 'transient_prelive' end, error_code = v_code where (delivery_id, attempt_no) = (d.id, d.attempt_count);
      update public.pq_deliveries set state = 'dead', last_error_code = v_code where id = d.id;
      insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state)
        values (d.workspace_id, d.hub_id, d.id, case when p_outcome in ('rejected', 'credential_invalid') then v_code else 'attempts_exhausted' end, jsonb_build_object('state', 'dead', 'attempts', d.attempt_count));
    elsif p_outcome in ('connect_failed', 'rate_limited') then
      v_cap := contentpilot_private.pq_cfg(d.workspace_id, 'backoff_cap_s', 900);
      v_delay := greatest(coalesce(p_retry_after_s, 0), -- never earlier than the provider's window, even above the backoff hard cap (input bounded to 86400 s)
                          5 + random() * (greatest(least(v_cap::numeric, 30 * power(2, d.attempt_count - 1)), 5) - 5));
      update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = case p_outcome when 'rate_limited' then 'rate_limited' else 'transient_prelive' end, error_code = v_code where (delivery_id, attempt_no) = (d.id, d.attempt_count);
      update public.pq_deliveries set state = 'queued', last_error_code = v_code, next_attempt_at = clock_timestamp() + make_interval(secs => v_delay) where id = d.id;
    else -- unknown: the attempt stays open so a late_report can still settle it
      update public.pq_delivery_attempts set error_code = v_code where (delivery_id, attempt_no) = (d.id, d.attempt_count);
      update public.pq_deliveries set state = 'outcome_unknown', last_error_code = v_code where id = d.id;
    end if;
    perform contentpilot_private.pq_drop_lease(d.id);
    return jsonb_build_object('result', 'settled', 'state', (select x.state from public.pq_deliveries x where x.id = d.id));
  end if;
  select * into f from contentpilot_private.pq_attempt_fences x
   where x.delivery_id = d.id and x.fence = p_fence and x.lease_token_hash = encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex')
     and x.worker_id is not distinct from (select auth.uid()); -- only the principal that ran begin_send may report late
  if not found or d.state not in ('queued', 'leased', 'sending', 'outcome_unknown', 'needs_manual', 'dead') then raise exception 'stale_lease' using errcode = 'CP710'; end if;
  select * into a from public.pq_delivery_attempts x where (x.delivery_id, x.attempt_no) = (f.delivery_id, f.attempt_no) for update;
  if a.ended_at is not null then raise exception 'stale_lease' using errcode = 'CP710'; end if;
  if p_outcome <> 'sent' then -- a stale failure proves nothing and must not touch a newer attempt: no write at all (the sweeper settles lapsed leases)
    return jsonb_build_object('result', 'late_failure_ignored', 'state', d.state);
  end if;
  update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = 'late_report', external_post_id = p_external_id where (delivery_id, attempt_no) = (a.delivery_id, a.attempt_no);
  -- fencing is not stopping: another attempt's sender may still be live, so its row is NOT closed (evidence kept); the audit row says so
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    select d.workspace_id, d.hub_id, (select auth.uid()), 'pq_unresolved_sender', jsonb_build_object('delivery_id', d.id, 'settled_attempt', a.attempt_no, 'via', 'late_report', 'open_attempts', pg_catalog.count(*))
      from public.pq_delivery_attempts x where x.delivery_id = d.id and x.attempt_no <> a.attempt_no and x.ended_at is null having pg_catalog.count(*) > 0;
  update public.pq_deliveries set state = 'reconciled_sent', external_post_id = p_external_id, completed_at = now(), last_error_code = null where id = d.id;
  perform contentpilot_private.pq_drop_lease(d.id);
  return jsonb_build_object('result', 'late_report', 'state', 'reconciled_sent');
end $$;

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

create or replace function contentpilot_private.pq_retention_due(p_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pq_deliveries d where d.id = p_id
    and not exists (select 1 from public.pq_delivery_attempts a where a.delivery_id = d.id and (a.ended_at is null or (d.state = 'dead' and a.outcome in ('unknown', 'late_report'))))
    and ((d.state in ('sent', 'reconciled_sent', 'cancelled') and d.completed_at < clock_timestamp() - interval '90 days'
          and not exists (select 1 from public.pq_dead_letters l where l.delivery_id = d.id and l.dead_at >= clock_timestamp() - interval '180 days'))
      or (d.state = 'dead' and coalesce((select max(l.dead_at) from public.pq_dead_letters l where l.delivery_id = d.id), d.updated_at) < clock_timestamp() - interval '180 days')));
$$;
commit;
