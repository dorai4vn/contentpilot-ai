-- Multi-channel P1 (docs/architecture/MULTI_CHANNEL_ROUTE_DESIGN.md rev. 4, Owner D1–D4 2026-12-26): one HUB may have many enabled
-- channels on any platform (telegram/discord/facebook), up to a configurable cap per HUB (default 50).
--  * drops the Telegram-only CHECK; guard_channel_enabled now allows enabling a channel of any platform when the channel and its
--    credential are active, its HUB is active, the HUB's project has a dynamic route and the HUB is below fanout_cap(workspace).
--  * sync_route_channel_enabled: selecting a route channel enables it and no longer disables the previous one; route -> legacy
--    still disables the route channel only (as before).
--  * public.set_route_channel_enabled (Owner): enable/disable one channel; public.set_fanout_cap (Owner): change the cap (1..1000)
--    through the existing pq_config row (set_by/set_at record who changed it last).
-- Not here (P2): the legacy worker send path (route_send_state, read_route_channel_credential, set_sports_delivery_route,
-- guard_mode_route, destination fan-out). Until P2 that path stays Telegram-only and single-destination, so it fails closed.
-- Quota is unchanged (per-channel CP08 quota, D1 rev. 4).
begin;

alter table public.social_channels drop constraint social_channels_enabled_telegram_only;

create or replace function contentpilot_private.pq_config_cap(p_key text) returns integer
language sql immutable set search_path = '' as $$
  select case p_key
    when 'worker_concurrency' then 16 when 'claim_batch' then 10 when 'lease_leased_s' then 120 when 'lease_sending_s' then 300
    when 'http_timeout_s' then 30 when 'lease_generation_s' then 1200 when 'generation_total_lease_s' then 1200
    when 'retry_max_delivery' then 8 when 'retry_max_generation' then 5 when 'backoff_cap_s' then 3600
    when 'inflight_channel' then 4 when 'inflight_hub' then 8 when 'inflight_platform' then 16
    when 'provider_429_rejects_telegram' then 1 when 'provider_429_rejects_discord' then 1 when 'provider_429_rejects_facebook' then 1
    when 'fanout_channels_per_hub' then 1000
  end
$$;

-- Enabled channels allowed per HUB in this workspace: the pq_config value, else the product default 50.
create function contentpilot_private.fanout_cap(p_workspace_id uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce((select c.value from contentpilot_private.pq_config c
                    where (c.workspace_id, c.key) = (p_workspace_id, 'fanout_channels_per_hub')), 50)
$$;
revoke all on function contentpilot_private.fanout_cap(uuid) from public, anon, authenticated, service_role;

-- Every enable (RPC or route selection) passes here; the per-HUB lock makes the cap count exact under concurrency.
create or replace function contentpilot_private.guard_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.enabled and (tg_op = 'INSERT' or not old.enabled) then
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || new.workspace_id || new.hub_id, 0));
    -- allowed: a dynamic route's own channel (CP04.1 rule, kept) or any channel of a HUB whose project has a dynamic route
    if new.status <> 'active' or new.credential_status <> 'active' or new.health_status = 'failing'
       or (not exists (select 1 from contentpilot_private.sports_delivery_routes r
                        where r.workspace_id = new.workspace_id and r.route = 'dynamic' and r.channel_id = new.id)
           and not exists (select 1 from public.hubs h join contentpilot_private.sports_delivery_routes r
                             on (r.workspace_id, r.project_id) = (h.workspace_id, h.project_id) and r.route = 'dynamic'
                           where (h.workspace_id, h.id) = (new.workspace_id, new.hub_id) and h.status = 'active')) then
      raise exception 'Channel cannot be enabled outside the dynamic route' using errcode = 'CP409';
    end if;
    if (select count(*) from public.social_channels c
         where (c.workspace_id, c.hub_id) = (new.workspace_id, new.hub_id) and c.enabled and c.id <> new.id)
       >= contentpilot_private.fanout_cap(new.workspace_id) then
      raise exception 'fanout_cap_reached' using errcode = 'CP409';
    end if;
  end if;
  return new;
end $$;

create or replace function contentpilot_private.sync_route_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Unchanged from CP04.1 except: a dynamic -> dynamic reselect keeps the previous channel enabled (it stays in the fan-out).
  -- Other channels of a project switched to legacy may stay enabled: every send path also requires the dynamic route.
  if tg_op = 'UPDATE' and old.channel_id is not null and new.channel_id is null then
    update public.social_channels set enabled = false where id = old.channel_id and enabled;
  end if;
  if new.route = 'dynamic' and new.channel_id is not null then
    update public.social_channels set enabled = true where id = new.channel_id and not enabled;
  end if;
  return null;
end $$;

create function public.set_route_channel_enabled(p_workspace_id uuid, p_channel_id uuid, p_enabled boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.social_channels;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can enable or disable a channel' using errcode = '42501';
  end if;
  if p_channel_id is null or p_enabled is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into c from public.social_channels x where (x.workspace_id, x.id) = (p_workspace_id, p_channel_id);
  if not found then return jsonb_build_object('ok', false, 'code', 'channel_ineligible'); end if;
  if p_enabled then
    -- lock first, then re-read: a concurrent enable of the same channel must see it enabled (idempotent), not count it against the cap
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || c.workspace_id || c.hub_id, 0));
    select * into c from public.social_channels x where x.id = c.id for update;
  end if;
  if c.enabled = p_enabled then return jsonb_build_object('ok', true); end if;
  if p_enabled then
    if c.health_status = 'failing' then return jsonb_build_object('ok', false, 'code', 'channel_failing'); end if;
    if c.status <> 'active' or c.credential_status <> 'active'
       or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active') then
      return jsonb_build_object('ok', false, 'code', 'channel_ineligible');
    end if;
    if not exists (select 1 from public.hubs h join contentpilot_private.sports_delivery_routes r
                     on (r.workspace_id, r.project_id) = (h.workspace_id, h.project_id) and r.route = 'dynamic'
                   where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)) then
      return jsonb_build_object('ok', false, 'code', 'route_not_dynamic');
    end if;
    if (select count(*) from public.social_channels x where (x.workspace_id, x.hub_id) = (c.workspace_id, c.hub_id) and x.enabled)
       >= contentpilot_private.fanout_cap(c.workspace_id) then
      return jsonb_build_object('ok', false, 'code', 'fanout_cap_reached');
    end if;
  end if;
  update public.social_channels set enabled = p_enabled where id = c.id;
  perform contentpilot_private.audit_hub(c.workspace_id, c.hub_id,
    case when p_enabled then 'channel_enabled' else 'channel_disabled' end, c.id, c.platform);
  return jsonb_build_object('ok', true);
end $$;

create function public.set_fanout_cap(p_workspace_id uuid, p_cap integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_old integer := contentpilot_private.fanout_cap(p_workspace_id);
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change the channel cap' using errcode = '42501';
  end if;
  if p_cap is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  -- pq_config_guard refuses values outside 1..pq_config_cap (CP706). Lowering never disables channels already enabled.
  insert into contentpilot_private.pq_config as x (workspace_id, key, value, set_by, set_at)
  values (p_workspace_id, 'fanout_channels_per_hub', p_cap, (select auth.uid()), clock_timestamp())
  on conflict (workspace_id, key) do update set value = excluded.value, set_by = excluded.set_by, set_at = excluded.set_at;
  return jsonb_build_object('ok', true, 'old', v_old, 'new', p_cap);
end $$;

revoke all on function public.set_route_channel_enabled(uuid, uuid, boolean), public.set_fanout_cap(uuid, integer)
  from public, anon, service_role;
grant execute on function public.set_route_channel_enabled(uuid, uuid, boolean), public.set_fanout_cap(uuid, integer) to authenticated;

-- Fan-out reads and the cap count scan only enabled channels of one HUB.
create index social_channels_enabled_hub_idx on public.social_channels (workspace_id, hub_id, id) where enabled;

commit;
