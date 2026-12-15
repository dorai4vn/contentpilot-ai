-- CP07 phase 2: delivery queue RPCs (design docs/architecture/CP07_PUBLISHING_QUEUE_AND_DELIVERY_WORKERS.md §2.1, §3, §3.3, §5.1).
-- enqueue / claim / heartbeat / expire / begin_send / finish. Dedicated delivery-worker principal only (D-3). No network call, no actual send,
-- no entrypoint, worker, cron, credential. begin_send asks the CP08 hook (DENY stub => nothing can reach `sending` until CP08 installs it).
-- Lock order (N-H1), every RPC: pq_hub_settings (SHARE) -> cv_variants (SHARE) -> pq_deliveries (UPDATE) -> pq_leases / attempts / fences.
-- Rate buckets are phase 3 (their slot sits between variants and deliveries); until then the claim serialises per workspace with an advisory
-- transaction lock taken FIRST (no other RPC takes it), which keeps the in-flight ceilings exact under concurrency.
-- Class N (feature_disabled when Off): enqueue, claim, begin_send (+ generation enqueue/claim/begin). Class S (always run): finish, heartbeat, expire, pq_cancel (O).
-- SQLSTATEs: CP701 feature_disabled, CP703 bad transition (phase 1), CP710 stale_lease, CP711 not eligible (message = reason code),
--   CP712 queue_full, CP714 send_denied (CP08 hook), CP715 no_handoff (no valid image), 42501 wrong principal, CP404 unknown variant.
-- Rollback: supabase/rollback/20261213100000_cp07_queue_rpcs_down.sql (before the phase-1 down script).
begin;

-- late_report binds the ORIGINAL sender: the principal that ran begin_send is stored with the attempt's fence (nullable: none exist before phase 2).
alter table contentpilot_private.pq_attempt_fences add column worker_id uuid;

create function contentpilot_private.pq_cfg(p_workspace_id uuid, p_key text, p_default integer) returns integer
language sql stable security definer set search_path = '' as $$
  select least(coalesce((select c.value from contentpilot_private.pq_config c where (c.workspace_id, c.key) = (p_workspace_id, p_key)), p_default),
               contentpilot_private.pq_config_cap(p_key))
$$;

-- N-RL: conservative DEFAULT buckets, never raised by config. Every number is unverified against official platform limits ([U], activation gate §10).
-- channel 1 msg/3 s burst 2; bot 5 msg/s; platform total (4/s) below the bots' sum. A bot is one channel_credentials row, which is keyed by channel_id
-- (1:1), so its internal id is the channel id (never a token value). Insert-only: an existing (possibly drained or tuned) bucket is never reset.
create function contentpilot_private.pq_bucket_provision(p_workspace_id uuid, p_channel_id uuid, p_platform text) returns void
language sql security definer set search_path = '' as $$
  insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) values
    (p_workspace_id, 'channel', p_channel_id::text, 2, 2, 1.0 / 3), (p_workspace_id, 'bot', p_channel_id::text, 5, 5, 5), (p_workspace_id, 'platform', p_platform, 8, 8, 4)
  on conflict (workspace_id, scope_kind, scope_key) do nothing
$$;

-- N-H1: why a delivery's revision may no longer be sent (null = still eligible). Reads only; the caller already holds the variant lock.
create function contentpilot_private.pq_h1_reason(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer, p_snapshot_id uuid,
  p_asset_id uuid, p_spec_key text, p_credential_version integer) returns text
language plpgsql security definer set search_path = '' as $$
declare v public.cv_variants; r public.cv_variant_revisions; o public.cv_channel_outcomes; c public.social_channels;
begin
  select * into v from public.cv_variants x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_variant_id);
  if not found or v.active_revision is distinct from p_revision then return 'variant_not_active'; end if;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found or r.snapshot_id <> p_snapshot_id then return 'snapshot_mismatch'; end if;
  select * into o from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (r.selection_id, r.channel_id) order by x.seq desc limit 1;
  if o.outcome is distinct from 'qc_pass' or (o.variant_id, o.revision) is distinct from (p_variant_id, p_revision) then return 'not_qc_pass'; end if;
  if not exists (select 1 from public.cv_variant_asset_bindings b where (b.variant_id, b.revision, b.asset_id, b.spec_key) = (p_variant_id, p_revision, p_asset_id, p_spec_key)) then
    return 'no_valid_image';
  end if;
  begin
    perform contentpilot_private.cp06_assert_binding_rights(p_workspace_id, p_hub_id, p_variant_id, p_revision);
  exception when others then return 'asset_rights';
  end;
  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, v.channel_id);
  if not found or c.status <> 'active' or not c.enabled or c.credential_status <> 'active' or c.credential_version <> p_credential_version then return 'channel_ineligible'; end if;
  return null;
end $$;

-- Caller holds the delivery row lock. A lapsed `leased` goes back to queued (not sent, no attempt counted); a lapsed `sending` becomes
-- outcome_unknown and stays there (N-ZB: elapsed time never proves "not sent"). The fence moves on so the old token is dead. Returns the new state or null.
create function contentpilot_private.pq_expire_one(p_delivery_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare d public.pq_deliveries; l contentpilot_private.pq_leases; v_to text;
begin
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  if not found or d.state not in ('leased', 'sending') then return null; end if;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = d.id for update;
  if found and l.lease_expires_at is not null and l.lease_expires_at >= clock_timestamp() then return null; end if;
  v_to := case d.state when 'leased' then 'queued' else 'outcome_unknown' end;
  update public.pq_deliveries set state = v_to where id = d.id;
  update contentpilot_private.pq_leases set lease_token = null, worker_id = null, lease_expires_at = null, fence = fence + 1 where delivery_id = d.id;
  return v_to;
end $$;

-- Caller holds the delivery lock; clears the lease and moves the fence on (a stale token can never match again).
create function contentpilot_private.pq_drop_lease(p_delivery_id uuid) returns void
language sql security definer set search_path = '' as $$
  update contentpilot_private.pq_leases set lease_token = null, worker_id = null, lease_expires_at = null, fence = fence + 1 where delivery_id = p_delivery_id
$$;

-- P: enqueue an active qc_pass variant revision as a held delivery. Idempotent per logical key (epoch 0; repost = CP08).
create function public.pq_enqueue_delivery(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v public.cv_variants; r public.cv_variant_revisions; b public.cv_variant_asset_bindings; c public.social_channels; d public.pq_deliveries; v_reason text; v_id uuid;
begin
  if p_workspace_id is null or p_hub_id is null or p_variant_id is null or p_revision is null or p_revision < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_delivery_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  -- exact back-pressure: the same per-workspace advisory lock as the claim, taken FIRST (before settings/variants) by exactly these two RPCs,
  -- so the pending counts below cannot be overshot by concurrent enqueues and no wait cycle with the claim can form.
  perform pg_advisory_xact_lock(hashtextextended('pq_claim:' || p_workspace_id::text, 0));
  perform contentpilot_private.pq_assert_enabled(p_workspace_id, p_hub_id);
  select * into v from public.cv_variants x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_variant_id) for share;
  if not found then raise exception 'Not found' using errcode = 'CP404'; end if;
  if exists (select 1 from contentpilot_private.pq_dedup_tombstones t where (t.workspace_id, t.hub_id, t.story_id, t.channel_id, t.repost_epoch) = (p_workspace_id, p_hub_id, v.story_id, v.channel_id, 0)) then
    return jsonb_build_object('result', 'already_sent');
  end if;
  select * into d from public.pq_deliveries x where (x.workspace_id, x.hub_id, x.story_id, x.channel_id, x.repost_epoch) = (p_workspace_id, p_hub_id, v.story_id, v.channel_id, 0);
  if found then return jsonb_build_object('result', 'existing', 'delivery_id', d.id, 'state', d.state, 'revision', d.revision); end if;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then raise exception 'variant_not_active' using errcode = 'CP711'; end if;
  select * into b from public.cv_variant_asset_bindings x where (x.variant_id, x.revision) = (p_variant_id, p_revision);
  if not found then raise exception 'no_handoff' using errcode = 'CP715'; end if;
  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, v.channel_id);
  if not found then raise exception 'channel_ineligible' using errcode = 'CP711'; end if;
  v_reason := contentpilot_private.pq_h1_reason(p_workspace_id, p_hub_id, p_variant_id, p_revision, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version);
  if v_reason is not null then raise exception '%', v_reason using errcode = 'CP711'; end if;
  if (select count(*) from public.pq_deliveries x where (x.workspace_id, x.hub_id, x.channel_id) = (p_workspace_id, p_hub_id, v.channel_id)
        and x.state in ('held', 'queued', 'leased', 'sending', 'outcome_unknown', 'needs_manual')) >= 200
     or (select count(*) from public.pq_deliveries x where (x.workspace_id, x.hub_id) = (p_workspace_id, p_hub_id)
        and x.state in ('held', 'queued', 'leased', 'sending', 'outcome_unknown', 'needs_manual')) >= 2000 then
    raise exception 'queue_full' using errcode = 'CP712';
  end if;
  perform contentpilot_private.pq_bucket_provision(p_workspace_id, v.channel_id, v.platform); -- N-H1 order: buckets before deliveries
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, max_attempts, idempotency_key)
  values (p_workspace_id, p_hub_id, v.story_id, v.channel_id, v.platform, p_variant_id, 0, p_revision, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
    contentpilot_private.pq_cfg(p_workspace_id, 'retry_max_delivery', 5),
    encode(sha256(convert_to(p_workspace_id::text || '|' || p_hub_id::text || '|' || v.story_id::text || '|' || v.channel_id::text || '|0', 'UTF8')), 'hex'))
  on conflict (workspace_id, hub_id, story_id, channel_id, repost_epoch) do nothing
  returning id into v_id;
  if v_id is null then
    select * into d from public.pq_deliveries x where (x.workspace_id, x.hub_id, x.story_id, x.channel_id, x.repost_epoch) = (p_workspace_id, p_hub_id, v.story_id, v.channel_id, 0);
    return jsonb_build_object('result', 'existing', 'delivery_id', d.id, 'state', d.state, 'revision', d.revision);
  end if;
  return jsonb_build_object('result', 'created', 'delivery_id', v_id, 'state', 'held', 'revision', p_revision);
end $$;

-- N: lease up to p_limit queued deliveries. Sweeps lapsed leases of the same candidate set first (S behaviour inside the same lock pass).
create function public.pq_claim_deliveries(p_workspace_id uuid, p_limit integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_limit integer; v_ids uuid[]; v_hubs uuid[]; v_vars uuid[]; d public.pq_deliveries; l contentpilot_private.pq_leases; v_reason text; v_on boolean;
  v_out jsonb := '[]'::jsonb; v_n integer := 0; v_token uuid; v_fence bigint; v_exp timestamptz; v_lease_s integer;
  v_tok numeric[]; v_missing boolean; v_wait numeric; v_locked uuid[];
begin
  if p_workspace_id is null or p_limit is null or p_limit < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_delivery_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_limit := least(p_limit, contentpilot_private.pq_cfg(p_workspace_id, 'claim_batch', 6));
  v_lease_s := contentpilot_private.pq_cfg(p_workspace_id, 'lease_leased_s', 30);
  if not exists (select 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.enabled) then raise exception 'feature_disabled' using errcode = 'CP701'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pq_claim:' || p_workspace_id::text, 0));
  -- (1) candidate hint, no row locks
  select coalesce(array_agg(x.id order by x.g, x.ord), '{}'::uuid[]) into v_ids from (
    -- fair order: aged (>10 min) first, then round-robin over (HUB, channel) by rank, then the least recently served HUB, then oldest. The shortlist keeps at most 3x the batch OLDEST due rows PER CHANNEL (a 1000-row channel must not fill it and starve a small HUB, P-7), then at most 500 of those taken in per-HUB age rank (every HUB's oldest rows first, so >500 eligible channels of one HUB cannot push a small HUB out of the shortlist, P-7).
    (select d1.id, 0 g, row_number() over (order by (d1.next_attempt_at < clock_timestamp() - interval '10 minutes') desc, d1.rn, f.last_served_at nulls first, d1.next_attempt_at, d1.id) ord from (select d0.id, d0.hub_id, d0.next_attempt_at, row_number() over (partition by d0.hub_id, d0.channel_id order by d0.next_attempt_at, d0.id) rn
        from (select z.id, z.hub_id, z.channel_id, z.next_attempt_at from (select y.id, y.hub_id, y.channel_id, y.next_attempt_at, row_number() over (partition by y.hub_id order by y.next_attempt_at, y.id) hr from (select x.id, x.hub_id, x.channel_id, x.next_attempt_at, row_number() over (partition by x.channel_id order by x.next_attempt_at, x.id) cr from public.pq_deliveries x join contentpilot_private.pq_hub_settings s on (s.workspace_id, s.hub_id) = (x.workspace_id, x.hub_id) and s.enabled
          where x.workspace_id = p_workspace_id and x.state = 'queued' and x.next_attempt_at <= clock_timestamp() and x.attempt_count < x.max_attempts
            -- starvation guard: rows that cannot be leased right now (in-flight ceiling reached, rate bucket missing) must not occupy the bounded shortlist
            and (select count(*) from public.pq_deliveries y where y.channel_id = x.channel_id and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_channel', 1)
            and (select count(*) from public.pq_deliveries y where (y.workspace_id, y.hub_id) = (x.workspace_id, x.hub_id) and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_hub', 2)
            and (select count(*) from public.pq_deliveries y where (y.workspace_id, y.platform) = (x.workspace_id, x.platform) and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_platform', 4)
            and (select count(*) from contentpilot_private.pq_rate_buckets b where b.workspace_id = x.workspace_id and ((b.scope_kind in ('channel', 'bot') and b.scope_key = x.channel_id::text) or (b.scope_kind = 'platform' and b.scope_key = x.platform))) = 3
            ) y where y.cr <= v_limit * 3) z order by z.hr, z.next_attempt_at, z.id limit 500) d0) d1
      left join contentpilot_private.pq_fair_state f on (f.workspace_id, f.hub_id) = (p_workspace_id, d1.hub_id)
      order by (d1.next_attempt_at < clock_timestamp() - interval '10 minutes') desc, d1.rn, f.last_served_at nulls first, d1.next_attempt_at, d1.id limit v_limit * 3)
    union all
    (select d2.id, 1 g, 0 ord from public.pq_deliveries d2 join contentpilot_private.pq_leases ls on ls.delivery_id = d2.id
      where d2.workspace_id = p_workspace_id and d2.state in ('leased', 'sending') and ls.lease_expires_at < clock_timestamp() order by d2.id limit 100)) x;
  if cardinality(v_ids) = 0 then return v_out; end if;
  select array_agg(distinct x.hub_id), array_agg(distinct x.variant_id) into v_hubs, v_vars from public.pq_deliveries x where x.id = any (v_ids);
  -- (2) fixed lock order: settings -> variants -> rate buckets ((kind,key) order) -> deliveries(id order, SKIP LOCKED)
  perform 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.hub_id = any (v_hubs) order by s.hub_id for share;
  perform 1 from public.cv_variants x where x.id = any (v_vars) order by x.id for share;
  perform 1 from contentpilot_private.pq_rate_buckets b where b.workspace_id = p_workspace_id and exists (
    select 1 from public.pq_deliveries x where x.id = any (v_ids) and ((b.scope_kind in ('channel', 'bot') and b.scope_key = x.channel_id::text) or (b.scope_kind = 'platform' and b.scope_key = x.platform)))
    order by b.scope_kind, b.scope_key for update;
  -- lock in id order (deadlock-free), remember which rows we won, then process ONLY those in the fair rank order of v_ids (id order must not decide who is served)
  select coalesce(array_agg(y.id), '{}'::uuid[]) into v_locked from (select x.id from public.pq_deliveries x where x.id = any (v_ids) and x.workspace_id = p_workspace_id order by x.id for update skip locked) y;
  for d in select x.* from unnest(v_ids) with ordinality u (id, ord) join public.pq_deliveries x on x.id = u.id where u.id = any (v_locked) order by u.ord loop
    if d.state in ('leased', 'sending') then
      perform contentpilot_private.pq_expire_one(d.id);
      continue;
    end if;
    if d.state <> 'queued' or d.next_attempt_at > clock_timestamp() or d.attempt_count >= d.max_attempts or v_n >= v_limit then continue; end if;
    select s.enabled into v_on from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (d.workspace_id, d.hub_id);
    if v_on is distinct from true then continue; end if; -- Off won the race (settings read under the SHARE lock)
    v_reason := contentpilot_private.pq_h1_reason(d.workspace_id, d.hub_id, d.variant_id, d.revision, d.snapshot_id, d.asset_id, d.spec_key, d.credential_version);
    if v_reason is not null then
      update public.pq_deliveries set state = 'held', held_reason = 'h1_stale' where id = d.id;
      insert into contentpilot_private.pq_leases (delivery_id, fence) values (d.id, 1)
        on conflict (delivery_id) where delivery_id is not null do update set lease_token = null, worker_id = null, lease_expires_at = null, fence = contentpilot_private.pq_leases.fence + 1;
      continue;
    end if;
    -- in-flight ceilings (leased + sending): per channel 1, per HUB 2, per platform 4; exact because every claim of a workspace is serialised above
    if (select count(*) from public.pq_deliveries x where x.channel_id = d.channel_id and x.state in ('leased', 'sending')) >= contentpilot_private.pq_cfg(d.workspace_id, 'inflight_channel', 1)
       or (select count(*) from public.pq_deliveries x where (x.workspace_id, x.hub_id) = (d.workspace_id, d.hub_id) and x.state in ('leased', 'sending')) >= contentpilot_private.pq_cfg(d.workspace_id, 'inflight_hub', 2)
       or (select count(*) from public.pq_deliveries x where (x.workspace_id, x.platform) = (d.workspace_id, d.platform) and x.state in ('leased', 'sending')) >= contentpilot_private.pq_cfg(d.workspace_id, 'inflight_platform', 4) then
      continue;
    end if;
    -- N-RL: refill, then debit 1 token from channel/bot/platform ONLY for a row that is about to be leased. A missing bucket refuses (fail-closed, no attempt consumed);
    -- a shortage moves next_attempt_at to when every bucket has a token and consumes no attempt. Any later error rolls the whole tx (debit included) back.
    select array_agg(least(b.capacity, b.tokens + b.refill_per_sec * extract(epoch from clock_timestamp() - b.updated_at)) order by k.o), bool_or(b.scope_key is null)
      into v_tok, v_missing
      from (values (1, 'channel', d.channel_id::text), (2, 'bot', d.channel_id::text), (3, 'platform', d.platform)) k (o, kind, key)
      left join contentpilot_private.pq_rate_buckets b on (b.workspace_id, b.scope_kind, b.scope_key) = (d.workspace_id, k.kind, k.key);
    if v_missing or cardinality(v_tok) <> 3 then continue; end if;
    if least(v_tok[1], v_tok[2], v_tok[3]) < 1 then
      select max(case when t.tok >= 1 then 0 when b.refill_per_sec > 0 then (1 - t.tok) / b.refill_per_sec else 3600 end) into v_wait
        from (values (1, 'channel', d.channel_id::text, v_tok[1]), (2, 'bot', d.channel_id::text, v_tok[2]), (3, 'platform', d.platform, v_tok[3])) t (o, kind, key, tok)
        join contentpilot_private.pq_rate_buckets b on (b.workspace_id, b.scope_kind, b.scope_key) = (d.workspace_id, t.kind, t.key);
      update public.pq_deliveries set next_attempt_at = clock_timestamp() + make_interval(secs => least(ceil(v_wait), 3600)) where id = d.id;
      continue;
    end if;
    update contentpilot_private.pq_rate_buckets b set tokens = t.tok - 1, updated_at = clock_timestamp()
      from (values ('channel', d.channel_id::text, v_tok[1]), ('bot', d.channel_id::text, v_tok[2]), ('platform', d.platform, v_tok[3])) t (kind, key, tok)
      where (b.workspace_id, b.scope_kind, b.scope_key) = (d.workspace_id, t.kind, t.key);
    insert into contentpilot_private.pq_fair_state (workspace_id, hub_id, last_served_at, served_count) values (d.workspace_id, d.hub_id, clock_timestamp(), 1)
      on conflict (workspace_id, hub_id) do update set last_served_at = excluded.last_served_at, served_count = contentpilot_private.pq_fair_state.served_count + 1;
    v_token := gen_random_uuid();
    v_exp := clock_timestamp() + make_interval(secs => v_lease_s);
    insert into contentpilot_private.pq_leases (delivery_id, lease_token, fence, worker_id, lease_expires_at) values (d.id, v_token, 1, (select auth.uid()), v_exp)
      on conflict (delivery_id) where delivery_id is not null
      do update set lease_token = excluded.lease_token, worker_id = excluded.worker_id, lease_expires_at = excluded.lease_expires_at, fence = contentpilot_private.pq_leases.fence + 1
      returning fence into v_fence;
    update public.pq_deliveries set state = 'leased', held_reason = null where id = d.id;
    v_n := v_n + 1;
    v_out := v_out || jsonb_build_object('delivery_id', d.id, 'lease_token', v_token, 'fence', v_fence, 'lease_expires_at', v_exp, 'hub_id', d.hub_id, 'channel_id', d.channel_id, 'platform', d.platform, 'revision', d.revision);
  end loop;
  return v_out;
end $$;

-- S: lapsed leases of one workspace. Runs while Off too (it only settles; it never starts anything).
create function public.pq_expire_leases(p_workspace_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ids uuid[]; v_hubs uuid[]; v_vars uuid[]; d public.pq_deliveries; v_to text; v_requeued integer := 0; v_unknown integer := 0;
begin
  if p_workspace_id is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_delivery_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  select coalesce(array_agg(x.id), '{}'::uuid[]) into v_ids from (
    select d2.id from public.pq_deliveries d2 join contentpilot_private.pq_leases ls on ls.delivery_id = d2.id
     where d2.workspace_id = p_workspace_id and d2.state in ('leased', 'sending') and ls.lease_expires_at < clock_timestamp() order by d2.id limit 200) x;
  if cardinality(v_ids) = 0 then return jsonb_build_object('requeued', 0, 'outcome_unknown', 0); end if;
  select array_agg(distinct x.hub_id), array_agg(distinct x.variant_id) into v_hubs, v_vars from public.pq_deliveries x where x.id = any (v_ids);
  perform 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.hub_id = any (v_hubs) order by s.hub_id for share;
  perform 1 from public.cv_variants x where x.id = any (v_vars) order by x.id for share;
  for d in select x.* from public.pq_deliveries x where x.id = any (v_ids) and x.workspace_id = p_workspace_id order by x.id for update skip locked loop
    v_to := contentpilot_private.pq_expire_one(d.id); -- re-checks the expiry under the lock
    if v_to = 'queued' then v_requeued := v_requeued + 1; elsif v_to = 'outcome_unknown' then v_unknown := v_unknown + 1; end if;
  end loop;
  return jsonb_build_object('requeued', v_requeued, 'outcome_unknown', v_unknown);
end $$;

-- S: extend a `leased` lease (never `sending`), capped at the hard total lease measured from the claim.
create function public.pq_heartbeat(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; v_exp timestamptz;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share; -- N-H1 order: settings -> variants -> delivery -> lease
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  select * into l from contentpilot_private.pq_leases x where x.delivery_id = d.id for update;
  if d.state <> 'leased' or p_lease_token is null or p_fence is null or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence
     or l.worker_id is distinct from (select auth.uid()) or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  v_exp := least(clock_timestamp() + make_interval(secs => contentpilot_private.pq_cfg(d.workspace_id, 'lease_leased_s', 30)),
                 d.updated_at + make_interval(secs => contentpilot_private.pq_config_cap('lease_leased_s')));
  update contentpilot_private.pq_leases set lease_expires_at = greatest(lease_expires_at, v_exp) where delivery_id = d.id returning lease_expires_at into v_exp;
  return v_exp;
end $$;

-- N: the commit that precedes any external call. leased -> sending only with a live (token, fence), Off observed, H1 re-checked and CP08 ALLOW.
create function public.pq_begin_send(p_delivery_id uuid, p_lease_token uuid, p_fence bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; l contentpilot_private.pq_leases; v_reason text; v_no integer;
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
  if contentpilot_private.pq_send_authorization(d.id) is distinct from 'allow' then raise exception 'send_denied' using errcode = 'CP714'; end if;
  v_no := d.attempt_count + 1;
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (d.workspace_id, d.hub_id, d.id, v_no, d.variant_id, d.revision);
  insert into contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash, worker_id)
    values (d.id, v_no, l.fence, encode(sha256(convert_to(p_lease_token::text, 'UTF8')), 'hex'), (select auth.uid()));
  update public.pq_deliveries set state = 'sending', attempt_count = v_no where id = d.id;
  update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() + make_interval(secs => contentpilot_private.pq_cfg(d.workspace_id, 'lease_sending_s', 90)) where delivery_id = d.id;
  return jsonb_build_object('result', 'sending', 'attempt_no', v_no, 'fence', l.fence);
end $$;

-- S: settle a send. Live (token + fence + unexpired + sending) => normal settlement. Otherwise a report that matches the stored fence AND the
-- hash of the lease token of a still-open attempt is a late_report: only a success is believed (=> reconciled_sent, any pending re-send is
-- cancelled); a late failure changes nothing (it proves nothing about other senders). Anything else => stale_lease, no change.
-- Classifier (design §4.5, conservative): the worker reports what it OBSERVED, never a generic "transient". Only a connect-phase failure (DNS/TCP, nothing was
-- written) retries; HTTP 429 retries only when the per-platform flag provider_429_rejects_<platform> is 1 (default off => unknown); 400/403/404 and
-- invalid credentials are dead; everything else (TLS, reset, timeout after write, 5xx) is `unknown` => outcome_unknown. Retry delay: full jitter
-- uniform [floor, min(cap, base*2^(n-1))], never earlier than retry-after (itself capped at backoff_cap_s hard cap).
create function public.pq_finish_delivery(p_delivery_id uuid, p_lease_token uuid, p_fence bigint, p_outcome text, p_external_id text default null, p_error_code text default null, p_retry_after_s integer default null) returns jsonb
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

-- ---------------------------------------------------------------------------
-- Phase 2b: cancel (N-16) and the generation-job envelope (design §1.2, N-18). Same N-H1 order; no network, no LLM call.
-- ---------------------------------------------------------------------------
-- O: HUB manager+ cancels a not-yet-sending delivery. Takes the SAME locks as begin_send (settings -> variant -> delivery -> lease): exactly one wins.
-- cancel first => begin_send sees state cancelled and gets stale_lease (0 calls); begin_send first => state is `sending` and cancel answers too_late (nothing changes).
create function public.pq_cancel(p_delivery_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_reason is not null and p_reason !~ '^[a-z][a-z0-9_]{0,39}$' then raise exception 'Invalid request' using errcode = '22023'; end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  if d.state not in ('held', 'queued', 'leased') then
    return jsonb_build_object('result', 'too_late', 'state', d.state); -- sending / unknown / sent are never cancelled by a click (design §2.1)
  end if;
  update public.pq_deliveries set state = 'cancelled', completed_at = now(), held_reason = null where id = d.id;
  perform contentpilot_private.pq_drop_lease(d.id);
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (d.workspace_id, d.hub_id, (select auth.uid()), 'pq_cancel', jsonb_build_object('delivery_id', d.id, 'from', d.state, 'reason', coalesce(p_reason, 'manual')));
  return jsonb_build_object('result', 'cancelled', 'from', d.state);
end $$;

-- N: wrap a CP06 batch in a queue job (scheduling envelope only). Idempotent per (workspace, hub, batch).
create function public.pq_enqueue_generation(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b public.cv_generation_batches; j public.pq_generation_jobs; v_id uuid;
begin
  if p_workspace_id is null or p_hub_id is null or p_batch_id is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_generation_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(p_workspace_id, p_hub_id);
  select * into b from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id);
  if not found then raise exception 'Not found' using errcode = 'CP404'; end if;
  if (select st.status from public.cv_batch_state st where (st.workspace_id, st.hub_id, st.batch_id) = (p_workspace_id, p_hub_id, p_batch_id)) is distinct from 'planned' then raise exception 'batch_not_planned' using errcode = 'CP711'; end if; -- CP06 (cv_batch_state) owns the batch lifecycle; only a planned batch can be scheduled
  insert into public.pq_generation_jobs (workspace_id, hub_id, selection_id, batch_id, max_attempts)
    values (p_workspace_id, p_hub_id, b.selection_id, p_batch_id, contentpilot_private.pq_cfg(p_workspace_id, 'retry_max_generation', 3))
    on conflict (workspace_id, hub_id, batch_id) do nothing returning id into v_id;
  if v_id is null then
    select * into j from public.pq_generation_jobs x where (x.workspace_id, x.hub_id, x.batch_id) = (p_workspace_id, p_hub_id, p_batch_id);
    return jsonb_build_object('result', 'existing', 'job_id', j.id, 'state', j.state);
  end if;
  return jsonb_build_object('result', 'created', 'job_id', v_id, 'state', 'queued');
end $$;

-- N: lease queued (or retry-due) jobs. Lock order: settings (SHARE) -> jobs (id order, SKIP LOCKED) -> lease. Never touches delivery tables.
create function public.pq_claim_generation(p_workspace_id uuid, p_limit integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_limit integer; v_hubs uuid[]; j public.pq_generation_jobs; v_out jsonb := '[]'::jsonb; v_n integer := 0; v_token uuid; v_fence bigint; v_exp timestamptz;
begin
  if p_workspace_id is null or p_limit is null or p_limit < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_generation_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_limit := least(p_limit, contentpilot_private.pq_cfg(p_workspace_id, 'claim_batch', 6));
  if not exists (select 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.enabled) then raise exception 'feature_disabled' using errcode = 'CP701'; end if;
  select coalesce(array_agg(distinct x.hub_id), '{}'::uuid[]) into v_hubs from public.pq_generation_jobs x
   where x.workspace_id = p_workspace_id and x.state in ('queued', 'failed_retryable') and x.next_attempt_at <= clock_timestamp();
  perform 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.hub_id = any (v_hubs) order by s.hub_id for share;
  for j in select x.* from public.pq_generation_jobs x
            where x.workspace_id = p_workspace_id and x.hub_id = any (v_hubs) and x.state in ('queued', 'failed_retryable') and x.next_attempt_at <= clock_timestamp()
            order by x.next_attempt_at, x.id for update skip locked loop
    exit when v_n >= v_limit;
    if not exists (select 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (j.workspace_id, j.hub_id) and s.enabled) then continue; end if; -- Off won the race
    if j.attempt_count >= j.max_attempts then continue; end if;
    if j.state = 'failed_retryable' then update public.pq_generation_jobs set state = 'queued' where id = j.id; end if;
    v_token := gen_random_uuid();
    v_exp := clock_timestamp() + make_interval(secs => contentpilot_private.pq_cfg(j.workspace_id, 'lease_leased_s', 30));
    insert into contentpilot_private.pq_leases (generation_job_id, lease_token, fence, worker_id, lease_expires_at) values (j.id, v_token, 1, (select auth.uid()), v_exp)
      on conflict (generation_job_id) where generation_job_id is not null
      do update set lease_token = excluded.lease_token, worker_id = excluded.worker_id, lease_expires_at = excluded.lease_expires_at, fence = contentpilot_private.pq_leases.fence + 1
      returning fence into v_fence;
    update public.pq_generation_jobs set state = 'leased' where id = j.id;
    v_n := v_n + 1;
    v_out := v_out || jsonb_build_object('job_id', j.id, 'batch_id', j.batch_id, 'lease_token', v_token, 'fence', v_fence, 'lease_expires_at', v_exp);
  end loop;
  return v_out;
end $$;

-- N: leased -> running, the commit that precedes the (CP06-owned) model call. After this a lapse is outcome_unknown, never a re-queue.
create function public.pq_begin_generation(p_job_id uuid, p_lease_token uuid, p_fence bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; j public.pq_generation_jobs; l contentpilot_private.pq_leases;
begin
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.pq_generation_jobs x where x.id = p_job_id;
  if v_ws is null or not contentpilot_private.can_run_generation_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  select * into j from public.pq_generation_jobs x where x.id = p_job_id for update;
  select * into l from contentpilot_private.pq_leases x where x.generation_job_id = j.id for update;
  if j.state <> 'leased' or p_lease_token is null or p_fence is null or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence
     or l.worker_id is distinct from (select auth.uid()) or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  update public.pq_generation_jobs set state = 'running', attempt_count = j.attempt_count + 1 where id = j.id;
  update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() + make_interval(secs => contentpilot_private.pq_cfg(j.workspace_id, 'lease_sending_s', 90)) where generation_job_id = j.id;
  return jsonb_build_object('result', 'running', 'attempt_no', j.attempt_count + 1, 'fence', l.fence);
end $$;

-- S: settle a job. The outcome is DERIVED from the CP06 batch (the caller supplies no outcome): settled => succeeded; sent/ambiguous/reconciled_consumed|actual => outcome_unknown
-- (a model call may exist: no re-send); planned (or reserved / failed_definitive / reconciled_released: CP06 says no call is outstanding) + p_error_code => failed_retryable (or dead at max_attempts);
-- planned without an error => refused. Live lease required; a stale token changes nothing.
create function public.pq_finish_generation(p_job_id uuid, p_lease_token uuid, p_fence bigint, p_error_code text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; j public.pq_generation_jobs; l contentpilot_private.pq_leases; v_status text; v_to text;
begin
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.pq_generation_jobs x where x.id = p_job_id;
  if v_ws is null or not contentpilot_private.can_run_generation_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_lease_token is null or p_fence is null or (p_error_code is not null and p_error_code !~ '^[a-z][a-z0-9_]{0,39}$') then raise exception 'Invalid request' using errcode = '22023'; end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  select * into j from public.pq_generation_jobs x where x.id = p_job_id for update;
  select * into l from contentpilot_private.pq_leases x where x.generation_job_id = j.id for update;
  if j.state not in ('leased', 'running') or l.lease_token is distinct from p_lease_token or l.fence is distinct from p_fence
     or l.worker_id is distinct from (select auth.uid()) or l.lease_expires_at <= clock_timestamp() then
    raise exception 'stale_lease' using errcode = 'CP710';
  end if;
  select st.status into v_status from public.cv_batch_state st where (st.workspace_id, st.hub_id, st.batch_id) = (j.workspace_id, j.hub_id, j.batch_id);
  if j.state = 'running' and v_status = 'settled' then v_to := 'succeeded';
  elsif j.state = 'running' and v_status in ('sent', 'ambiguous', 'reconciled_consumed', 'reconciled_actual') then v_to := 'outcome_unknown';
  elsif j.state = 'running' and v_status in ('planned', 'reserved', 'failed_definitive', 'reconciled_released') and p_error_code is not null then v_to := case when j.attempt_count >= j.max_attempts then 'dead' else 'failed_retryable' end;
  elsif j.state = 'leased' and v_status in ('planned', 'reserved') and p_error_code is not null then v_to := 'queued'; -- gave the lease back before running: no attempt consumed
  else raise exception 'not_settled' using errcode = 'CP711';
  end if;
  update public.pq_generation_jobs set state = v_to, last_error_code = case when v_to in ('failed_retryable', 'dead') then p_error_code else last_error_code end,
    completed_at = case when v_to = 'succeeded' then now() end,
    next_attempt_at = case when v_to = 'failed_retryable' then clock_timestamp() + interval '60 seconds' else next_attempt_at end where id = j.id;
  if v_to = 'dead' then
    insert into public.pq_dead_letters (workspace_id, hub_id, generation_job_id, reason_code, final_state)
      values (j.workspace_id, j.hub_id, j.id, 'attempts_exhausted', jsonb_build_object('state', 'dead', 'attempts', j.attempt_count));
  end if;
  update contentpilot_private.pq_leases set lease_token = null, worker_id = null, lease_expires_at = null, fence = fence + 1 where generation_job_id = j.id;
  return jsonb_build_object('result', 'settled', 'state', v_to);
end $$;

-- S: lapsed generation leases. leased => queued (nothing ran); running => outcome_unknown (a model call may exist; the job never goes back to queued).
-- Also: an outcome_unknown job whose CP06 batch is now `settled` (CP06 settled it later) becomes succeeded. State is read from CP06; the caller supplies nothing.
create function public.pq_expire_generation(p_workspace_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_hubs uuid[]; j public.pq_generation_jobs; l contentpilot_private.pq_leases; v_requeued integer := 0; v_unknown integer := 0; v_healed integer := 0;
begin
  if p_workspace_id is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not contentpilot_private.can_run_generation_worker(p_workspace_id) then raise exception 'Not allowed' using errcode = '42501'; end if;
  select coalesce(array_agg(distinct x.hub_id), '{}'::uuid[]) into v_hubs from public.pq_generation_jobs x where x.workspace_id = p_workspace_id and x.state in ('leased', 'running', 'outcome_unknown');
  perform 1 from contentpilot_private.pq_hub_settings s where s.workspace_id = p_workspace_id and s.hub_id = any (v_hubs) order by s.hub_id for share;
  for j in select x.* from public.pq_generation_jobs x where x.workspace_id = p_workspace_id and x.hub_id = any (v_hubs) and x.state in ('leased', 'running', 'outcome_unknown')
            order by x.id for update skip locked loop
    if j.state = 'outcome_unknown' then
      if exists (select 1 from public.cv_batch_state st where (st.workspace_id, st.hub_id, st.batch_id) = (j.workspace_id, j.hub_id, j.batch_id) and st.status = 'settled') then
        update public.pq_generation_jobs set state = 'succeeded', completed_at = now() where id = j.id;
        v_healed := v_healed + 1;
      end if;
      continue;
    end if;
    select * into l from contentpilot_private.pq_leases x where x.generation_job_id = j.id for update;
    if not found or l.lease_expires_at is null or l.lease_expires_at >= clock_timestamp() then continue; end if;
    update public.pq_generation_jobs set state = case j.state when 'leased' then 'queued' else 'outcome_unknown' end where id = j.id;
    update contentpilot_private.pq_leases set lease_token = null, worker_id = null, lease_expires_at = null, fence = fence + 1 where generation_job_id = j.id;
    if j.state = 'leased' then v_requeued := v_requeued + 1; else v_unknown := v_unknown + 1; end if;
  end loop;
  return jsonb_build_object('requeued', v_requeued, 'outcome_unknown', v_unknown, 'succeeded', v_healed);
end $$;

-- ---------------------------------------------------------------------------
-- Phase 3: reconcile (design §4.4, N-ZB(c)). No network. Provider evidence is a fail-closed stub: E (read-only provider lookup authoritatively
-- confirms no matching post) and F (provider enforces idempotency/fencing) are [U] => false until a verified provider integration replaces them.
-- ---------------------------------------------------------------------------
create function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select false $$;
create function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select false $$;

-- O: HUB manager+ (requeue: workspace Owner). confirm_sent (needs external_id; closes the open attempts, keeps their evidence rows) | needs_manual | requeue.
-- requeue only when E AND (S OR F): S = no unfinished sender attempt remains. A manager statement alone is never E; elapsed time is never evidence.
-- A refusal is audited and changes nothing. The attempt rows and attempt_count are never rewritten; the next begin_send still passes the CP08 hook.
create function public.pq_reconcile_delivery(p_delivery_id uuid, p_action text, p_external_id text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; v_on boolean; v_e boolean; v_s boolean; v_f boolean;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_action is null or p_action not in ('confirm_sent', 'needs_manual', 'requeue')
     or (p_action = 'confirm_sent') <> (p_external_id is not null and char_length(p_external_id) between 1 and 512)
     or (p_action <> 'confirm_sent' and p_external_id is not null) then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  if p_action = 'requeue' and not public.has_workspace_role(v_ws, array['owner']::public.workspace_role[]) then raise exception 'Not allowed' using errcode = '42501'; end if;
  -- requeue re-enters the claimable set: serialise with enqueue/claim/requeue_dead on the workspace lock FIRST (same N-H1 order). outcome_unknown/needs_manual -> queued stays inside the
  -- counted pending set (held..needs_manual), so the 200/2000 caps cannot be exceeded by this transition.
  if p_action = 'requeue' then perform pg_advisory_xact_lock(hashtextextended('pq_claim:' || v_ws::text, 0)); end if;
  perform 1 from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub) for share;
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  if d.state not in ('outcome_unknown', 'needs_manual') then return jsonb_build_object('result', 'not_reconcilable', 'state', d.state); end if;
  if p_action = 'confirm_sent' then
    insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail) -- a statement does not say which attempt posted or that no sender is live: rows stay open
      select v_ws, v_hub, (select auth.uid()), 'pq_unresolved_sender', jsonb_build_object('delivery_id', d.id, 'via', 'manager_confirm', 'open_attempts', pg_catalog.count(*))
        from public.pq_delivery_attempts x where x.delivery_id = d.id and x.ended_at is null having pg_catalog.count(*) > 0;
    update public.pq_deliveries set state = 'reconciled_sent', external_post_id = p_external_id, completed_at = now(), last_error_code = null where id = d.id;
    perform contentpilot_private.pq_drop_lease(d.id);
  elsif p_action = 'needs_manual' then
    update public.pq_deliveries set state = 'needs_manual' where id = d.id;
  else
    select s.enabled into v_on from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (v_ws, v_hub);
    if v_on is distinct from true then raise exception 'feature_disabled' using errcode = 'CP701'; end if; -- requeue starts work: class N
    v_e := contentpilot_private.pq_provider_absence_evidence(d.id);
    v_f := contentpilot_private.pq_provider_idempotency_enforced(d.id);
    v_s := not exists (select 1 from public.pq_delivery_attempts a where a.delivery_id = d.id and a.ended_at is null);
    if d.attempt_count >= d.max_attempts or not (coalesce(v_e, false) and (coalesce(v_s, false) or coalesce(v_f, false))) then -- exhausted: claim would never pick it up
      insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
        values (v_ws, v_hub, (select auth.uid()), 'pq_reconcile_refused', jsonb_build_object('delivery_id', d.id, 'e', coalesce(v_e, false), 's', coalesce(v_s, false), 'f', coalesce(v_f, false), 'exhausted', d.attempt_count >= d.max_attempts));
      return jsonb_build_object('result', 'refused', 'reason', case when d.attempt_count >= d.max_attempts then 'attempts_exhausted' else 'evidence_insufficient' end, 'state', d.state);
    end if;
    update public.pq_deliveries set state = 'queued', next_attempt_at = clock_timestamp() where id = d.id;
  end if;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (v_ws, v_hub, (select auth.uid()), 'pq_reconcile_' || p_action, jsonb_build_object('delivery_id', d.id, 'from', d.state));
  return jsonb_build_object('result', p_action, 'from', d.state);
end $$;

revoke all on function contentpilot_private.pq_provider_absence_evidence(uuid), contentpilot_private.pq_provider_idempotency_enforced(uuid) from public, anon, authenticated, service_role;
revoke all on function public.pq_reconcile_delivery(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.pq_reconcile_delivery(uuid, text, text) to authenticated;

revoke all on function contentpilot_private.pq_cfg(uuid, text, integer), contentpilot_private.pq_expire_one(uuid), contentpilot_private.pq_drop_lease(uuid),
  contentpilot_private.pq_h1_reason(uuid, uuid, uuid, integer, uuid, uuid, text, integer), contentpilot_private.pq_bucket_provision(uuid, uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.pq_enqueue_delivery(uuid, uuid, uuid, integer), public.pq_claim_deliveries(uuid, integer), public.pq_expire_leases(uuid),
  public.pq_heartbeat(uuid, uuid, bigint), public.pq_begin_send(uuid, uuid, bigint), public.pq_finish_delivery(uuid, uuid, bigint, text, text, text, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.pq_cancel(uuid, text), public.pq_enqueue_generation(uuid, uuid, uuid), public.pq_claim_generation(uuid, integer), public.pq_begin_generation(uuid, uuid, bigint),
  public.pq_finish_generation(uuid, uuid, bigint, text), public.pq_expire_generation(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.pq_enqueue_delivery(uuid, uuid, uuid, integer), public.pq_claim_deliveries(uuid, integer), public.pq_expire_leases(uuid),
  public.pq_heartbeat(uuid, uuid, bigint), public.pq_begin_send(uuid, uuid, bigint), public.pq_finish_delivery(uuid, uuid, bigint, text, text, text, integer) to authenticated;
grant execute on function public.pq_cancel(uuid, text), public.pq_enqueue_generation(uuid, uuid, uuid), public.pq_claim_generation(uuid, integer), public.pq_begin_generation(uuid, uuid, bigint),
  public.pq_finish_generation(uuid, uuid, bigint, text), public.pq_expire_generation(uuid)
  to authenticated;
commit;
