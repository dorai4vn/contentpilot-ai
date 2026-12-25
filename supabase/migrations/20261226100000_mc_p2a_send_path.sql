-- Multi-channel P2a (MULTI_CHANNEL_ROUTE_DESIGN.md rev. 4 §2.1 T3–T7, §3.3, §3.6, §4.3; Owner D2/D3/D4): the legacy worker SEND path
-- accepts every enabled channel of the route project's HUB on any platform.
--  * route_send_state (T3): a destination is sendable when it is the route's primary OR its channel belongs to a HUB of the route's
--    project; destination kind must equal the channel platform; the mode row no longer has to point at this destination.
--  * read_route_channel_credential (T4), set_sports_delivery_route (T5/T6), guard_mode_route (T7): no Telegram-only condition.
--  * set_route_channel_enabled: enabling also creates/activates the channel's stable destination (kind = platform).
--  * public.read_fanout_channel_credentials (worker, keyset pages) and public.report_channel_failure (worker; D3 auto-disable).
-- Not here (P2b): auto-publish windows per destination and the claim RPCs (T8–T11, S2–S6). Until P2b the worker still requests
-- only the primary destination, so no non-primary delivery exists yet.
begin;
create or replace function contentpilot_private.route_send_state(p_workspace_id uuid, p_destination_id uuid, p_route_version integer default null,
  p_credential_version integer default null)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  d public.publishing_destinations; r contentpilot_private.sports_delivery_routes; c public.social_channels; m contentpilot_private.sports_automation_modes;
begin
  select * into d from public.publishing_destinations x where (x.workspace_id, x.id) = (p_workspace_id, p_destination_id);
  if not found then return 'destination_unknown'; end if;
  if d.channel_id is null then
    -- A legacy destination is inert while a dynamic route owns its project (no fallback, no dual delivery).
    if exists (select 1 from contentpilot_private.sports_delivery_routes x
               where x.workspace_id = p_workspace_id and x.route = 'dynamic' and x.legacy_destination_id = p_destination_id) then
      return 'legacy_destination_inactive';
    end if;
    return 'ok';
  end if;
  -- the route's own (primary) destination, or a fan-out destination: its channel belongs to a HUB whose project has the dynamic route
  select * into r from contentpilot_private.sports_delivery_routes x
   where x.workspace_id = p_workspace_id and x.route = 'dynamic'
     and (x.destination_id = p_destination_id
          or x.project_id = (select h.project_id from public.social_channels c2 join public.hubs h on (h.workspace_id, h.id) = (c2.workspace_id, c2.hub_id)
                              where (c2.workspace_id, c2.id) = (p_workspace_id, d.channel_id)))
   order by (x.destination_id = p_destination_id) desc limit 1;
  if not found then return 'route_not_selected'; end if;
  if p_route_version is not null and r.version <> p_route_version then return 'route_changed'; end if;
  select * into m from contentpilot_private.sports_automation_modes x where (x.workspace_id, x.project_id) = (r.workspace_id, r.project_id);
  if not found or m.mode not in ('semi', 'auto') then return 'automation_off'; end if;
  select * into c from public.social_channels x where x.id = d.channel_id and x.workspace_id = p_workspace_id;
  if d.status <> 'active' or d.kind is distinct from c.platform then return 'destination_inactive'; end if;
  if c.id is null or c.status <> 'active' or not c.enabled or c.health_status = 'failing'
     or c.target_ref <> d.target_ref
     or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active') then
    return 'channel_unavailable';
  end if;
  if c.credential_status <> 'active' or not exists (select 1 from public.channel_credentials k
       where k.channel_id = c.id and k.revoked_at is null and k.version = c.credential_version) then
    return 'credential_unavailable';
  end if;
  if p_credential_version is not null and c.credential_version <> p_credential_version then return 'credential_changed'; end if;
  return 'ok';
end $$;

create or replace function public.read_route_channel_credential(p_workspace_id uuid, p_project_id uuid)
returns table (route_version integer, channel_id uuid, hub_id uuid, destination_id uuid, target_ref text, credential_version integer,
               key_id text, ciphertext text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then raise exception 'Worker is not authorized' using errcode = '42501'; end if;
  return query
    select r.version, c.id, c.hub_id, r.destination_id, c.target_ref, k.version, k.key_id, k.ciphertext
      from contentpilot_private.sports_delivery_routes r
      join public.social_channels c on c.id = r.channel_id and c.workspace_id = r.workspace_id
      join public.channel_credentials k on k.channel_id = c.id and k.version = c.credential_version and k.revoked_at is null
      join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active'
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.route = 'dynamic'
       and c.status = 'active' and c.enabled and c.credential_status = 'active';
end $$;

create or replace function public.set_sports_delivery_route(p_workspace_id uuid, p_project_id uuid, p_route text, p_channel_id uuid default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_old contentpilot_private.sports_delivery_routes;
  v_mode contentpilot_private.sports_automation_modes;
  v_current uuid; v_new uuid; v_version integer; v_ch public.social_channels; v_now timestamptz := clock_timestamp();
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can switch the delivery route' using errcode = '42501';
  end if;
  if p_route is null or p_route not in ('legacy', 'dynamic') or (p_route = 'dynamic') <> (p_channel_id is not null) then
    raise exception 'Invalid route' using errcode = '22023';
  end if;
  perform 1 from public.content_projects p where (p.id, p.workspace_id) = (p_project_id, p_workspace_id) and p.archived_at is null;
  if not found then raise exception 'Project unavailable' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('automation:' || p_workspace_id || p_project_id, 0));
  select * into v_mode from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id) for update;
  if found and v_mode.mode <> 'off' then raise exception 'Automation must be Off' using errcode = 'CP409'; end if;
  select * into v_old from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) for update;
  v_current := case when v_old.route = 'dynamic' then v_old.destination_id else v_mode.destination_id end;
  if contentpilot_private.destination_has_outstanding(p_workspace_id, v_current) then
    raise exception 'route_blocked_outstanding' using errcode = 'CP409';
  end if;

  if p_route = 'dynamic' then
    select * into v_ch from public.social_channels c where c.id = p_channel_id and c.workspace_id = p_workspace_id for update;
    if not found or v_ch.status <> 'active' or v_ch.health_status = 'failing' or v_ch.credential_status <> 'active'
       or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (v_ch.workspace_id, v_ch.hub_id) and h.status = 'active') then
      raise exception 'Channel is not eligible' using errcode = '22023';
    end if;
    select d.id into v_new from public.publishing_destinations d where d.channel_id = v_ch.id;
    if v_new is null then
      insert into public.publishing_destinations (workspace_id, kind, name, target_ref, channel_id)
      values (p_workspace_id, v_ch.platform, left('Kênh: ' || v_ch.name, 100), v_ch.target_ref, v_ch.id) returning id into v_new;
    else
      update public.publishing_destinations set status = 'active' where id = v_new;
    end if;
    if contentpilot_private.destination_has_outstanding(p_workspace_id, v_new) then
      raise exception 'route_blocked_outstanding' using errcode = 'CP409';
    end if;
    insert into contentpilot_private.sports_delivery_routes as r
      (workspace_id, project_id, route, channel_id, destination_id, legacy_destination_id, updated_by, updated_at)
    values (p_workspace_id, p_project_id, 'dynamic', v_ch.id, v_new,
            case when v_old.route = 'dynamic' then v_old.legacy_destination_id else v_mode.destination_id end, (select auth.uid()), v_now)
    on conflict (workspace_id, project_id) do update
      set route = 'dynamic', channel_id = excluded.channel_id, destination_id = excluded.destination_id,
          legacy_destination_id = case when r.route = 'dynamic' then r.legacy_destination_id else excluded.legacy_destination_id end,
          version = r.version + 1, updated_by = excluded.updated_by, updated_at = excluded.updated_at
    returning r.version into v_version;
    insert into contentpilot_private.sports_automation_modes as m (workspace_id, project_id, destination_id, mode, updated_by, updated_at)
    values (p_workspace_id, p_project_id, v_new, 'off', (select auth.uid()), v_now)
    on conflict (workspace_id, project_id) do update
      set destination_id = excluded.destination_id, version = m.version + 1, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  else
    -- Explicit rollback to legacy (while Off). Idempotent when already legacy. Never automatic.
    if v_old.route is distinct from 'dynamic' then return coalesce(v_old.version, 0); end if;
    update contentpilot_private.sports_delivery_routes r
       set route = 'legacy', channel_id = null, destination_id = null, version = r.version + 1, updated_by = (select auth.uid()), updated_at = v_now
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) returning r.version into v_version;
    if v_old.legacy_destination_id is null then
      delete from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id) and m.mode = 'off';
    else
      update contentpilot_private.sports_automation_modes m
         set destination_id = v_old.legacy_destination_id, version = m.version + 1, updated_by = (select auth.uid()), updated_at = v_now
       where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id);
    end if;
  end if;
  insert into contentpilot_private.sports_delivery_route_events (workspace_id, project_id, from_route, to_route, channel_id, actor, created_at)
  values (p_workspace_id, p_project_id, coalesce(v_old.route, 'legacy'), p_route, p_channel_id, (select auth.uid()), v_now);
  return v_version;
end $$;

create or replace function contentpilot_private.guard_mode_route()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r contentpilot_private.sports_delivery_routes; v_channel uuid; c public.social_channels; d public.publishing_destinations;
begin
  select * into r from contentpilot_private.sports_delivery_routes x where (x.workspace_id, x.project_id) = (new.workspace_id, new.project_id);
  select d2.channel_id into v_channel from public.publishing_destinations d2 where (d2.workspace_id, d2.id) = (new.workspace_id, new.destination_id);
  if r.route = 'dynamic' then
    if new.destination_id is distinct from r.destination_id then
      raise exception 'Destination must match the dynamic route' using errcode = 'CP409';
    end if;
    if new.mode <> 'off' then
      select * into d from public.publishing_destinations x where (x.workspace_id, x.id) = (new.workspace_id, new.destination_id);
      select * into c from public.social_channels x where x.id = r.channel_id and x.workspace_id = r.workspace_id;
      if d.id is null or c.id is null or d.channel_id is distinct from c.id or d.kind <> c.platform or d.status <> 'active'
         or c.status <> 'active' or not c.enabled or c.target_ref <> d.target_ref
         or c.credential_status <> 'active'
         or not exists (select 1 from public.channel_credentials k where k.channel_id = c.id and k.revoked_at is null
                          and k.version = c.credential_version and k.ciphertext is not null)
         or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active') then
        raise exception 'Dynamic route delivery is not available' using errcode = 'CP503';
      end if;
    end if;
  elsif v_channel is not null then
    raise exception 'A channel destination requires the dynamic route' using errcode = 'CP409';
  end if;
  return new;
end $$;

create or replace function public.set_route_channel_enabled(p_workspace_id uuid, p_channel_id uuid, p_enabled boolean)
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
  if p_enabled then -- P2a: every enabled channel gets its stable destination (kind = platform) so the worker can fan out to it
    insert into public.publishing_destinations (workspace_id, kind, name, target_ref, channel_id)
    values (c.workspace_id, c.platform, left('Kênh: ' || c.name, 100), c.target_ref, c.id)
    on conflict (channel_id) where channel_id is not null do update set status = 'active';
  end if;
  perform contentpilot_private.audit_hub(c.workspace_id, c.hub_id,
    case when p_enabled then 'channel_enabled' else 'channel_disabled' end, c.id, c.platform);
  return jsonb_build_object('ok', true);
end $$;

-- Fan-out credentials of the HUB(s) of one project, one keyset page at a time (no channel count is assumed anywhere).
create function public.read_fanout_channel_credentials(p_workspace_id uuid, p_project_id uuid, p_after_id uuid default null, p_limit integer default 100)
returns table (route_version integer, channel_id uuid, hub_id uuid, destination_id uuid, platform text, target_ref text, credential_version integer,
               key_id text, ciphertext text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then raise exception 'Worker is not authorized' using errcode = '42501'; end if;
  if p_limit is null or p_limit < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  return query
    select r.version, c.id, c.hub_id, d.id, c.platform, c.target_ref, k.version, k.key_id, k.ciphertext
      from contentpilot_private.sports_delivery_routes r
      join public.hubs h on (h.workspace_id, h.project_id) = (r.workspace_id, r.project_id) and h.status = 'active'
      join public.social_channels c on (c.workspace_id, c.hub_id) = (h.workspace_id, h.id)
      join public.channel_credentials k on k.channel_id = c.id and k.version = c.credential_version and k.revoked_at is null
      join public.publishing_destinations d on d.channel_id = c.id and d.workspace_id = c.workspace_id and d.status = 'active'
                                           and d.kind = c.platform and d.target_ref = c.target_ref
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.route = 'dynamic'
       and c.status = 'active' and c.enabled and c.credential_status = 'active' and c.health_status <> 'failing'
       and (p_after_id is null or c.id > p_after_id)
     order by c.id
     limit least(p_limit, 100); -- page size, not a channel cap
end $$;

-- D3: channel error strikes (private; only report_channel_failure writes it).
create table contentpilot_private.channel_error_strikes (
  workspace_id uuid not null,
  channel_id   uuid primary key references public.social_channels (id) on delete cascade,
  strikes      integer not null check (strikes >= 0),
  window_start timestamptz not null,
  last_at      timestamptz not null
);
alter table contentpilot_private.channel_error_strikes enable row level security;
revoke all on table contentpilot_private.channel_error_strikes from public, anon, authenticated, service_role;

-- Worker reports a classified channel failure (src/lib/channels/failure-class.ts). Only ever makes things safer: E1/E2 disable at once,
-- E3 (HTTP 429) disables after 5 strikes within one hour (older strikes decay), E4–E6 change nothing. Never enables a channel.
-- p_code is for the worker's own log only; the DB stores fixed codes per class. Already-disabled channels are left as they are.
-- shortcut: strikes decay after 1h instead of resetting on the next success (the frozen contract has no success signal); revisit if
-- 429 bursts on healthy channels cause false disables.
create function public.report_channel_failure(p_workspace_id uuid, p_channel_id uuid, p_class text, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.social_channels; v_strikes integer := 0; v_code text; v_now timestamptz := clock_timestamp();
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then raise exception 'Worker is not authorized' using errcode = '42501'; end if;
  if p_channel_id is null or p_class is null or p_class not in ('E1', 'E2', 'E3', 'E4', 'E5', 'E6') then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  select * into c from public.social_channels x where (x.workspace_id, x.id) = (p_workspace_id, p_channel_id) for update;
  if not found then raise exception 'Invalid request' using errcode = '22023'; end if;
  if p_class = 'E3' then
    insert into contentpilot_private.channel_error_strikes as s (workspace_id, channel_id, strikes, window_start, last_at)
    values (p_workspace_id, c.id, 1, v_now, v_now)
    on conflict (channel_id) do update -- a fixed 1-hour window from its first strike
      set strikes = case when s.window_start < v_now - interval '1 hour' then 1 else s.strikes + 1 end,
          window_start = case when s.window_start < v_now - interval '1 hour' then v_now else s.window_start end, last_at = v_now
    returning s.strikes into v_strikes;
  end if;
  v_code := case when p_class = 'E1' then 'channel_unauthorized' when p_class = 'E2' then 'channel_target_gone'
                 when p_class = 'E3' and v_strikes >= 5 then 'channel_rate_limited' end;
  if v_code is null or not c.enabled then
    return jsonb_build_object('ok', true, 'disabled', false, 'strikes', v_strikes);
  end if;
  update public.social_channels set enabled = false, health_status = 'failing', health_code = v_code, last_health_at = v_now where id = c.id;
  delete from contentpilot_private.channel_error_strikes where channel_id = c.id;
  perform contentpilot_private.audit_hub(c.workspace_id, c.hub_id, 'channel_auto_disabled', c.id, v_code);
  return jsonb_build_object('ok', true, 'disabled', true, 'strikes', v_strikes);
end $$;

revoke all on function public.read_fanout_channel_credentials(uuid, uuid, uuid, integer), public.report_channel_failure(uuid, uuid, text, text)
  from public, anon, service_role;
grant execute on function public.read_fanout_channel_credentials(uuid, uuid, uuid, integer), public.report_channel_failure(uuid, uuid, text, text)
  to authenticated;

commit;
