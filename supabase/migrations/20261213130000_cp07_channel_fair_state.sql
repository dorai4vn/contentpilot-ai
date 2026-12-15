-- CP07 C.2b cp2: per-CHANNEL fairness clock (design 3 "Fairness": HUB round-robin, then channels by last_served_at, aging > 10 min).
-- One private table (RLS on, no grants, same pattern as pq_fair_state) + a new claim body. Shortlist per HUB: aged first, then channel round (each channel's
-- 1st row before any 2nd row), then the LEAST recently served channel, then age. So > 500 eligible channels of ONE HUB cannot hide a cold channel behind older hot ones.
-- Final order: aged, rank in channel, least recently served HUB, least recently served channel, age, id. The clock is written only for a really leased row.
create table contentpilot_private.pq_channel_fair_state (
  workspace_id   uuid not null,
  hub_id         uuid not null,
  channel_id     uuid not null,
  last_served_at timestamptz,
  primary key (workspace_id, channel_id),
  constraint pq_channel_fair_state_channel_fkey foreign key (workspace_id, hub_id, channel_id) references public.social_channels (workspace_id, hub_id, id) on delete restrict
);
alter table contentpilot_private.pq_channel_fair_state enable row level security;
revoke all on table contentpilot_private.pq_channel_fair_state from public, anon, authenticated, service_role;

create or replace function public.pq_claim_deliveries(p_workspace_id uuid, p_limit integer) returns jsonb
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
    (select d1.id, 0 g, row_number() over (order by (d1.next_attempt_at < clock_timestamp() - interval '10 minutes') desc, d1.rn, f.last_served_at nulls first, cf2.last_served_at nulls first, d1.next_attempt_at, d1.id) ord from (select d0.id, d0.hub_id, d0.channel_id, d0.next_attempt_at, row_number() over (partition by d0.hub_id, d0.channel_id order by d0.next_attempt_at, d0.id) rn
        from (select z.id, z.hub_id, z.channel_id, z.next_attempt_at from (select y.id, y.hub_id, y.channel_id, y.next_attempt_at, row_number() over (partition by y.hub_id order by (y.next_attempt_at < clock_timestamp() - interval '10 minutes') desc, y.cr, cf.last_served_at nulls first, y.next_attempt_at, y.id) hr from (select x.id, x.hub_id, x.channel_id, x.next_attempt_at, row_number() over (partition by x.channel_id order by x.next_attempt_at, x.id) cr from public.pq_deliveries x join contentpilot_private.pq_hub_settings s on (s.workspace_id, s.hub_id) = (x.workspace_id, x.hub_id) and s.enabled
          where x.workspace_id = p_workspace_id and x.state = 'queued' and x.next_attempt_at <= clock_timestamp() and x.attempt_count < x.max_attempts
            -- starvation guard: rows that cannot be leased right now (in-flight ceiling reached, rate bucket missing) must not occupy the bounded shortlist
            and (select count(*) from public.pq_deliveries y where y.channel_id = x.channel_id and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_channel', 1)
            and (select count(*) from public.pq_deliveries y where (y.workspace_id, y.hub_id) = (x.workspace_id, x.hub_id) and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_hub', 2)
            and (select count(*) from public.pq_deliveries y where (y.workspace_id, y.platform) = (x.workspace_id, x.platform) and y.state in ('leased', 'sending')) < contentpilot_private.pq_cfg(p_workspace_id, 'inflight_platform', 4)
            and (select count(*) from contentpilot_private.pq_rate_buckets b where b.workspace_id = x.workspace_id and ((b.scope_kind in ('channel', 'bot') and b.scope_key = x.channel_id::text) or (b.scope_kind = 'platform' and b.scope_key = x.platform))) = 3
            ) y left join contentpilot_private.pq_channel_fair_state cf on (cf.workspace_id, cf.channel_id) = (p_workspace_id, y.channel_id) where y.cr <= v_limit * 3) z order by z.hr, z.next_attempt_at, z.id limit 500) d0) d1
      left join contentpilot_private.pq_fair_state f on (f.workspace_id, f.hub_id) = (p_workspace_id, d1.hub_id)
      left join contentpilot_private.pq_channel_fair_state cf2 on (cf2.workspace_id, cf2.channel_id) = (p_workspace_id, d1.channel_id)
      order by (d1.next_attempt_at < clock_timestamp() - interval '10 minutes') desc, d1.rn, f.last_served_at nulls first, cf2.last_served_at nulls first, d1.next_attempt_at, d1.id limit v_limit * 3)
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
    -- per-channel clock: written only here, only for a row that is really leased, under the workspace claim lock (rolls back with the lease)
    insert into contentpilot_private.pq_channel_fair_state (workspace_id, hub_id, channel_id, last_served_at) values (d.workspace_id, d.hub_id, d.channel_id, clock_timestamp())
      on conflict (workspace_id, channel_id) do update set last_served_at = excluded.last_served_at;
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
