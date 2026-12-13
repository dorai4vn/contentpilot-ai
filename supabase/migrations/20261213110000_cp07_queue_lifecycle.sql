-- CP07 phase 3d: needs_manual sweep, audited DLQ requeue, atomic retention with dedup tombstones (design §2.1, §6, N-ZB, N-TB, C-10).
-- No new table or column. Three public RPCs; none of them sends, retries or contacts a provider. Lock order everywhere (N-H1):
--   per-workspace advisory lock (as enqueue/claim) -> pq_hub_settings -> cv_variants -> pq_deliveries.
begin;

-- S (delivery worker): outcome_unknown older than the 24h reconcile deadline -> needs_manual. Records the need for a human; never queues, sends or cancels,
-- and never closes an attempt (the sender behind it is still unresolved). Time is not evidence: the row keeps every unknown/attempt fact it had.
create function public.pq_sweep_needs_manual(p_workspace_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r record; n integer := 0;
begin
  if p_workspace_id is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_delivery_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pq_claim:' || p_workspace_id::text, 0));
  for r in select x.id, x.hub_id, x.variant_id from public.pq_deliveries x
            where x.workspace_id = p_workspace_id and x.state = 'outcome_unknown' and x.updated_at < clock_timestamp() - interval '24 hours'
            order by x.variant_id, x.id limit 200 loop
    perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, r.hub_id) for share;
    perform 1 from public.cv_variants v where v.id = r.variant_id for share;
    perform 1 from public.pq_deliveries x where x.id = r.id and x.state = 'outcome_unknown' and x.updated_at < clock_timestamp() - interval '24 hours' for update skip locked;
    if not found then continue; end if;
    update public.pq_deliveries set state = 'needs_manual' where id = r.id;
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (p_workspace_id, r.hub_id, null, 'pq_sweep_needs_manual', jsonb_build_object('delivery_id', r.id,
        'open_attempts', (select pg_catalog.count(*) from public.pq_delivery_attempts a where a.delivery_id = r.id and a.ended_at is null)));
    n := n + 1;
  end loop;
  return jsonb_build_object('moved', n);
end $$;

-- O (workspace Owner + HUB manager): leave the DLQ. Same evidence rule as reconcile: queued only when E AND (S OR F); an exhausted delivery is never requeued;
-- otherwise the delivery goes to needs_manual (it was sending before it died, so a missing proof is "unknown", not "not sent"). Requeue starts work: class N.
create function public.pq_requeue_dead(p_delivery_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; v_on boolean; v_e boolean; v_s boolean; v_f boolean;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' or not public.has_workspace_role(v_ws, array['owner']::public.workspace_role[]) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  if d.state <> 'dead' then return jsonb_build_object('result', 'not_dead', 'state', d.state); end if;
  v_e := coalesce(contentpilot_private.pq_provider_absence_evidence(d.id), false);
  v_f := coalesce(contentpilot_private.pq_provider_idempotency_enforced(d.id), false);
  v_s := not exists (select 1 from public.pq_delivery_attempts a where a.delivery_id = d.id and a.ended_at is null);
  if d.attempt_count >= d.max_attempts then -- the claim would never pick it up, and retries were spent on a sender whose outcome we do not know
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (v_ws, v_hub, (select auth.uid()), 'pq_requeue_dead_refused', jsonb_build_object('delivery_id', d.id, 'reason', 'attempts_exhausted'));
    return jsonb_build_object('result', 'refused', 'reason', 'attempts_exhausted', 'state', d.state);
  end if;
  if v_e and (v_s or v_f) then
    select s.enabled into v_on from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub);
    if v_on is distinct from true then raise exception 'feature_disabled' using errcode = 'CP701'; end if;
    update public.pq_deliveries set state = 'queued', next_attempt_at = clock_timestamp() where id = d.id;
    update public.pq_dead_letters set resolved_by = (select auth.uid()), resolution = 'requeued' where delivery_id = d.id and resolution is null;
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (v_ws, v_hub, (select auth.uid()), 'pq_requeue_dead', jsonb_build_object('delivery_id', d.id, 'to', 'queued'));
    return jsonb_build_object('result', 'requeued', 'from', 'dead');
  end if;
  update public.pq_deliveries set state = 'needs_manual' where id = d.id;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (v_ws, v_hub, (select auth.uid()), 'pq_requeue_dead', jsonb_build_object('delivery_id', d.id, 'to', 'needs_manual', 'e', v_e, 's', v_s, 'f', v_f));
  return jsonb_build_object('result', 'needs_manual', 'from', 'dead');
end $$;

-- S (delivery worker): terminal rows older than 90 days. A sent/reconciled_sent row first writes its dedup tombstone (same tx, under the cv_variants lock that
-- enqueue shares) so the logical key keeps answering already_sent. Never removed: a row with an unfinished attempt (unresolved sender evidence) or a DLQ row
-- younger than 180 days. Tombstones are never deleted (immutable); a repost is a new epoch (CP08).
create function public.pq_retention_cleanup(p_workspace_id uuid, p_limit integer default 100) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r record; d public.pq_deliveries; v_del integer := 0; v_skip integer := 0; v_tomb integer := 0;
begin
  if p_workspace_id is null or p_limit is null or p_limit < 1 or p_limit > 500 then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_delivery_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pq_claim:' || p_workspace_id::text, 0));
  for r in select x.id, x.hub_id, x.variant_id from public.pq_deliveries x
            where x.workspace_id = p_workspace_id and x.state in ('sent', 'reconciled_sent', 'cancelled') and x.completed_at < clock_timestamp() - interval '90 days'
            order by x.variant_id, x.id limit p_limit loop
    perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, r.hub_id) for share;
    perform 1 from public.cv_variants v where v.id = r.variant_id for update;
    select * into d from public.pq_deliveries x where x.id = r.id for update skip locked;
    if not found or d.state not in ('sent', 'reconciled_sent', 'cancelled') or d.completed_at >= clock_timestamp() - interval '90 days' then continue; end if;
    if exists (select 1 from public.pq_delivery_attempts a where a.delivery_id = d.id and a.ended_at is null)
       or exists (select 1 from public.pq_dead_letters l where l.delivery_id = d.id and l.dead_at >= clock_timestamp() - interval '180 days') then
      v_skip := v_skip + 1; continue;
    end if;
    if d.state in ('sent', 'reconciled_sent') then
      insert into contentpilot_private.pq_dedup_tombstones (workspace_id, hub_id, story_id, channel_id, repost_epoch, idempotency_key, external_post_id_hash, sent_at)
        values (d.workspace_id, d.hub_id, d.story_id, d.channel_id, d.repost_epoch, d.idempotency_key,
                case when d.external_post_id is null then null else encode(sha256(convert_to(d.external_post_id, 'UTF8')), 'hex') end, d.completed_at)
        on conflict do nothing;
      v_tomb := v_tomb + 1;
    end if;
    delete from public.pq_delivery_attempts where delivery_id = d.id; -- fences cascade
    delete from public.pq_dead_letters where delivery_id = d.id;
    delete from public.pq_deliveries where id = d.id; -- lease row cascades
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (d.workspace_id, d.hub_id, null, 'pq_retention_delete', jsonb_build_object('delivery_id', d.id, 'state', d.state, 'epoch', d.repost_epoch));
    v_del := v_del + 1;
  end loop;
  return jsonb_build_object('deleted', v_del, 'tombstones', v_tomb, 'skipped', v_skip);
end $$;

revoke all on function public.pq_sweep_needs_manual(uuid), public.pq_requeue_dead(uuid), public.pq_retention_cleanup(uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.pq_sweep_needs_manual(uuid), public.pq_requeue_dead(uuid), public.pq_retention_cleanup(uuid, integer) to authenticated;
commit;
