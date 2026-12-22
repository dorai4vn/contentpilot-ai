-- CP09 checkpoint B (issue #183): ONE additive, SELECT-only aggregate RPC for the Analytics Dashboard (CP07 queue source only). Design: docs/architecture/CP09_DESIGN.md.
-- SECURITY DEFINER is REQUIRED: authenticated has no table grant on public.pq_deliveries (CP07 grants only jobs/attempts/dead_letters). The function therefore
--   re-implements the HUB check itself and fails closed: no login, unknown/archived HUB, no HUB role, or a channel that is not in exactly (ws, hub) => uniform 42501.
--   Shape errors (window not 1..31 days, unknown platform, page outside 1..500) => 22023, after the auth check.
-- search_path = '' with schema-qualified names; revoke from public/anon/authenticated/service_role, then grant EXECUTE to authenticated only. No write, lock, table, index, role or policy change.
-- Metric contract (all counts, no rates, no cost, no per-delivery mode):
--   snapshot  = present state of pq_deliveries (as of now), every CHECK state zero-filled; NOT date-windowed.
--   window    = Dubai-day events [p_from 00:00, p_to+1 00:00): confirmed = state sent|reconciled_sent by completed_at; cancelled by completed_at; attempts by started_at (own metric,
--               never added to confirmed); dead letters by dead_at (delivery-linked rows only). needs_manual / outcome_unknown / dead exist only in the snapshot (no completed_at).
--   mode      = MANAGER only (cp08_approvals is manager-read): confirmed deliveries holding a CONSUMED approval = semi_authorized; the rest is `unprovable` (NOT Auto). Viewer => null.
--   coverage  = evidence only, NEVER a completeness claim: observed_from/observed_to = earliest/latest delivery created_at IN THE FILTERED SCOPE (platform/channel), plus the scope itself.
--               `no_data` = no delivery in scope; `partial` = window starts before observed_from OR ends in the future; otherwise `unverified` (rows exist across the window, but continuous
--               telemetry and real vs mock runtime are NOT provable => continuity 'unproven', real_runtime 'unknown'). There is no `ok`. All counts are OBSERVED ROWS (basis 'observed_rows'): a 0 is a count of rows seen, not a measured zero.
--   by_brand  = HISTORICAL brand: content_profile_snapshots.brand_key of the snapshot each delivery was created with (pq_deliveries_snapshot_fkey), null = no brand at snapshot time. The CURRENT
--               channel_brand_assignments row is deliberately NOT used (it can change after delivery). Capped at 50 rows (+has_more).
-- Down: supabase/rollback/20261224090000_cp09_delivery_analytics_down.sql (drops only this function).
begin;

create function public.cp09_delivery_analytics(
  p_workspace_id uuid, p_hub_id uuid, p_from date, p_to date, p_platform text default null, p_channel_id uuid default null, p_page integer default 1)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text; v_start timestamptz; v_end timestamptz; v_observed timestamptz; v_observed_to timestamptz; v_status text; v_mgr boolean; v_result jsonb;
begin
  if (select auth.uid()) is null or p_workspace_id is null or p_hub_id is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_role := public.hub_access_role(p_workspace_id, p_hub_id);
  if v_role is null or v_role not in ('manager', 'viewer') then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_channel_id is not null and not exists (
       select 1 from public.social_channels c where c.workspace_id = p_workspace_id and c.hub_id = p_hub_id and c.id = p_channel_id) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to) then raise exception 'Invalid request' using errcode = '22023'; end if;
  if p_to < p_from or p_to - p_from > 30
     or p_platform is not null and p_platform not in ('telegram', 'discord', 'facebook')
     or p_page is null or p_page not between 1 and 500 then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  v_mgr := v_role = 'manager';
  v_start := p_from::timestamp at time zone 'Asia/Dubai';
  v_end := (p_to + 1)::timestamp at time zone 'Asia/Dubai';
  select min(x.created_at), max(x.created_at) into v_observed, v_observed_to from public.pq_deliveries x where x.workspace_id = p_workspace_id and x.hub_id = p_hub_id
     and (p_platform is null or x.platform = p_platform) and (p_channel_id is null or x.channel_id = p_channel_id);
  v_status := case when v_observed is null then 'no_data' when v_observed > v_start or v_end > clock_timestamp() then 'partial' else 'unverified' end;

  with cp09_d as materialized (
    select x.id, x.platform, x.channel_id, x.state, x.completed_at, s.brand_key from public.pq_deliveries x
      left join public.content_profile_snapshots s on s.workspace_id = x.workspace_id and s.hub_id = x.hub_id and s.id = x.snapshot_id
     where x.workspace_id = p_workspace_id and x.hub_id = p_hub_id
       and (p_platform is null or x.platform = p_platform) and (p_channel_id is null or x.channel_id = p_channel_id)
  ), cp09_a as materialized (
    select a.delivery_id, a.attempt_no, a.outcome, d.platform, d.channel_id, d.brand_key from public.pq_delivery_attempts a join cp09_d d on d.id = a.delivery_id
     where a.workspace_id = p_workspace_id and a.hub_id = p_hub_id and a.started_at >= v_start and a.started_at < v_end
  ), cp09_c as materialized (
    select d.id, d.platform, d.channel_id, d.state, d.brand_key from cp09_d d
     where d.state in ('sent', 'reconciled_sent') and d.completed_at >= v_start and d.completed_at < v_end
  ), cp09_semi as (
    select count(*) as n from cp09_c c join public.cp08_approvals ap
      on ap.workspace_id = p_workspace_id and ap.hub_id = p_hub_id and ap.consumed_by_delivery = c.id and ap.status = 'consumed' where v_mgr
  ), cp09_ch as (
    select row_number() over (order by ch.name, ch.id) as rn, ch.id as channel_id, ch.name, ch.platform,
           (select count(*) from cp09_c c where c.channel_id = ch.id and c.state = 'sent') as sent,
           (select count(*) from cp09_c c where c.channel_id = ch.id and c.state = 'reconciled_sent') as reconciled_sent,
           (select count(*) from cp09_a a where a.channel_id = ch.id) as attempts
      from public.social_channels ch
     where ch.workspace_id = p_workspace_id and ch.hub_id = p_hub_id and (p_platform is null or ch.platform = p_platform) and (p_channel_id is null or ch.id = p_channel_id)
     order by ch.name, ch.id offset (p_page - 1) * 50 limit 51
  ), cp09_br as (
    select b.brand_key, count(*) filter (where b.k = 'c') as confirmed, count(*) filter (where b.k = 'a') as attempts
      from (select brand_key, 'c' as k from cp09_c union all select brand_key, 'a' from cp09_a) b group by b.brand_key order by b.brand_key nulls first limit 51
  ), cp09_dl as (
    select l.reason_code, count(*) n from public.pq_dead_letters l join cp09_d d on d.id = l.delivery_id
     where l.workspace_id = p_workspace_id and l.hub_id = p_hub_id and l.dead_at >= v_start and l.dead_at < v_end group by l.reason_code
  )
  select jsonb_build_object(
    'schema', 'cp09.delivery.v1', 'source', 'cp07_queue', 'timezone', 'Asia/Dubai', 'from', p_from, 'to', p_to,
    'basis', 'observed_rows',
    'coverage', jsonb_build_object('status', v_status, 'observed_from', v_observed, 'observed_to', v_observed_to, 'continuity', 'unproven', 'real_runtime', 'unknown',
      'scope', jsonb_build_object('hub_id', p_hub_id, 'platform', p_platform, 'channel_id', p_channel_id)),
    'snapshot', jsonb_build_object('as_of', clock_timestamp(), 'by_state', (
      select jsonb_object_agg(s.state, coalesce(n.n, 0)) from unnest(array['held', 'queued', 'leased', 'sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual', 'dead', 'cancelled']) s(state)
        left join (select d.state, count(*) n from cp09_d d group by d.state) n on n.state = s.state)),
    'window', jsonb_build_object(
      'confirmed', jsonb_build_object('total', (select count(*) from cp09_c), 'sent', (select count(*) from cp09_c where state = 'sent'), 'reconciled_sent', (select count(*) from cp09_c where state = 'reconciled_sent')),
      'cancelled', (select count(*) from cp09_d d where d.state = 'cancelled' and d.completed_at >= v_start and d.completed_at < v_end),
      'attempts', jsonb_build_object('total', (select count(*) from cp09_a), 'retries', (select count(*) from cp09_a where attempt_no > 1),
        'deliveries_attempted', (select count(distinct delivery_id) from cp09_a),
        'by_outcome', (select jsonb_object_agg(o.k, coalesce(n.n, 0)) from unnest(array['sent', 'rejected', 'rate_limited', 'transient_prelive', 'unknown', 'late_report']) o(k)
                         left join (select outcome, count(*) n from cp09_a group by outcome) n on n.outcome = o.k)),
      'dead_letters', jsonb_build_object('total', (select coalesce(sum(n), 0) from cp09_dl), 'by_reason', (select coalesce(jsonb_object_agg(reason_code, n), '{}'::jsonb) from cp09_dl))),
    'mode', case when v_mgr then jsonb_build_object('semi_authorized', (select n from cp09_semi), 'unprovable', (select count(*) from cp09_c) - (select n from cp09_semi))
                 else jsonb_build_object('semi_authorized', null, 'unprovable', null, 'restricted', true) end,
    'by_platform', (select coalesce(jsonb_agg(r order by r.platform), '[]'::jsonb) from (
        select p.platform, (select count(*) from cp09_c c where c.platform = p.platform) as confirmed, (select count(*) from cp09_a a where a.platform = p.platform) as attempts
          from unnest(array['telegram', 'discord', 'facebook']) p(platform) where p_platform is null or p.platform = p_platform) r),
    'by_brand', jsonb_build_object('basis', 'snapshot_at_delivery', 'has_more', (select count(*) from cp09_br) > 50,
        'rows', (select coalesce(jsonb_agg(to_jsonb(r) order by r.brand_key nulls first), '[]'::jsonb) from (select * from cp09_br limit 50) r)),
    'by_channel', jsonb_build_object('page', p_page, 'has_more', (select count(*) from cp09_ch) > 50,
        'rows', (select coalesce(jsonb_agg(to_jsonb(r) - 'rn' order by r.rn), '[]'::jsonb) from cp09_ch r where r.rn <= p_page * 50)),
    'unavailable', jsonb_build_object('success_rate', 'no_proven_cohort', 'monetary_cost', 'no_price_source', 'image_ai_calls', 'not_instrumented', 'delivery_mode', 'no_per_delivery_provenance'))
  into v_result;
  return v_result;
end $$;

revoke all on function public.cp09_delivery_analytics(uuid, uuid, date, date, text, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.cp09_delivery_analytics(uuid, uuid, date, date, text, uuid, integer) to authenticated;

commit;
