-- Multi-channel P3d (#203, Owner 2026-12-26: "bỏ phân biệt kênh chính / fan-out"): every enabled channel of a HUB is equal.
--  * set_sports_delivery_route: dynamic may omit p_channel_id; the stored channel becomes an internal anchor picked automatically.
--  * set_sports_delivery_route: outstanding work on any channel destination of the project's HUB blocks a switch (was: anchor only).
--  * guard_mode_route: Semi/Auto requires ANY usable channel of the project's HUB, no longer the anchor channel (a disabled or
--    auto-disabled anchor no longer blocks the mode while other channels are usable).
--  * read_fanout_channel_credentials: the route's own channel is a member even when it sits in another HUB (CP04.1 allows it),
--    so the worker's channel set == the guard's set (project's HUB channels + the route's channel).
--  * sync_channel_windows: disabling the mode destination's channel keeps the project's Auto window open (CP08 reads it), so other
--    channels keep auto-publishing and newly enabled channels still copy it.
-- The worker reads every channel from read_fanout_channel_credentials (src/lib/sports-news/route-resolution.ts), so a failing
-- anchor no longer stops the other channels. Down: supabase/rollback/20261226120000_mc_p3d_equal_channels_down.sql.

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
  -- P3d: dynamic may omit the channel (every channel of the HUB is equal; the stored channel is only an internal anchor)
  if p_route is null or p_route not in ('legacy', 'dynamic') or (p_route = 'legacy' and p_channel_id is not null) then
    raise exception 'Invalid route' using errcode = '22023';
  end if;
  perform 1 from public.content_projects p where (p.id, p.workspace_id) = (p_project_id, p_workspace_id) and p.archived_at is null;
  if not found then raise exception 'Project unavailable' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('automation:' || p_workspace_id || p_project_id, 0));
  select * into v_mode from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, p_project_id) for update;
  if found and v_mode.mode <> 'off' then raise exception 'Automation must be Off' using errcode = 'CP409'; end if;
  select * into v_old from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) for update;
  v_current := case when v_old.route = 'dynamic' then v_old.destination_id else v_mode.destination_id end;
  -- P3d: outstanding work on ANY channel destination of the project's HUB blocks the switch, not only the anchor's
  if contentpilot_private.destination_has_outstanding(p_workspace_id, v_current)
     or exists (select 1 from public.publishing_destinations d
                  join public.social_channels c on c.id = d.channel_id and c.workspace_id = d.workspace_id
                  join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.project_id = p_project_id
                 where d.workspace_id = p_workspace_id and contentpilot_private.destination_has_outstanding(p_workspace_id, d.id)) then
    raise exception 'route_blocked_outstanding' using errcode = 'CP409';
  end if;

  if p_route = 'dynamic' then
    if p_channel_id is null then -- anchor: an already enabled eligible channel of the project's HUB first, then any eligible one
      select c.id into p_channel_id from public.social_channels c
        join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.project_id = p_project_id and h.status = 'active'
       where c.workspace_id = p_workspace_id and c.status = 'active' and c.credential_status = 'active' and c.health_status <> 'failing'
       order by c.enabled desc, c.id limit 1;
    end if;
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
declare r contentpilot_private.sports_delivery_routes; v_channel uuid;
begin
  select * into r from contentpilot_private.sports_delivery_routes x where (x.workspace_id, x.project_id) = (new.workspace_id, new.project_id);
  select d2.channel_id into v_channel from public.publishing_destinations d2 where (d2.workspace_id, d2.id) = (new.workspace_id, new.destination_id);
  if r.route = 'dynamic' then
    if new.destination_id is distinct from r.destination_id then
      raise exception 'Destination must match the dynamic route' using errcode = 'CP409';
    end if;
    -- P3d: Semi/Auto needs ANY usable channel (the route's own, or any of the project's HUB): a disabled anchor no longer blocks it
    if new.mode <> 'off' and not exists (
         select 1 from public.social_channels c
           join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active'
           join public.publishing_destinations d on d.channel_id = c.id and d.workspace_id = c.workspace_id
          where c.workspace_id = new.workspace_id and (c.id = r.channel_id or h.project_id = new.project_id)
            and c.status = 'active' and c.enabled and c.credential_status = 'active' and c.health_status <> 'failing'
            and d.status = 'active' and d.kind = c.platform and d.target_ref = c.target_ref
            and exists (select 1 from public.channel_credentials k where k.channel_id = c.id and k.revoked_at is null
                          and k.version = c.credential_version and k.ciphertext is not null)) then
      raise exception 'Dynamic route delivery is not available' using errcode = 'CP503';
    end if;
  elsif v_channel is not null then
    raise exception 'A channel destination requires the dynamic route' using errcode = 'CP409';
  end if;
  return new;
end $$;

create or replace function public.read_fanout_channel_credentials(p_workspace_id uuid, p_project_id uuid, p_after_id uuid default null, p_limit integer default 100)
returns table (route_version integer, channel_id uuid, hub_id uuid, destination_id uuid, platform text, target_ref text, credential_version integer,
               key_id text, ciphertext text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then raise exception 'Worker is not authorized' using errcode = '42501'; end if;
  if p_limit is null or p_limit < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  return query
    select r.version, c.id, c.hub_id, d.id, c.platform, c.target_ref, k.version, k.key_id, k.ciphertext
      from contentpilot_private.sports_delivery_routes r
      join public.social_channels c on c.workspace_id = r.workspace_id
      join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id) and h.status = 'active'
                        and (h.project_id = r.project_id or c.id = r.channel_id) -- P3d: the route's own channel is a member even in another HUB
      join public.channel_credentials k on k.channel_id = c.id and k.version = c.credential_version and k.revoked_at is null
      join public.publishing_destinations d on d.channel_id = c.id and d.workspace_id = c.workspace_id and d.status = 'active'
                                           and d.kind = c.platform and d.target_ref = c.target_ref
     where (r.workspace_id, r.project_id) = (p_workspace_id, p_project_id) and r.route = 'dynamic'
       and c.status = 'active' and c.enabled and c.credential_status = 'active' and c.health_status <> 'failing'
       and (p_after_id is null or c.id > p_after_id)
     order by c.id
     limit least(p_limit, 100); -- page size, not a channel cap
end $$;

create or replace function contentpilot_private.sync_channel_windows(p_workspace_id uuid, p_channel_id uuid, p_enabled boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_dest uuid; v_proj uuid; v_primary uuid; v_now timestamptz := clock_timestamp();
begin
  select d.id, h.project_id into v_dest, v_proj
    from public.social_channels c
    join public.hubs h on (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)
    left join public.publishing_destinations d on d.channel_id = c.id
   where (c.workspace_id, c.id) = (p_workspace_id, p_channel_id);
  if v_dest is null then return; end if;
  select m.destination_id into v_primary from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, v_proj);
  if not p_enabled then
    -- P3d: the mode destination's window is the project's Auto window (CP08 reads it); it stays open when that channel is disabled.
    -- The disabled channel itself is skipped by the worker and refused by route_send_state like any disabled channel.
    if v_dest = v_primary then return; end if;
    update contentpilot_private.sports_auto_publish_windows w set ends_at = v_now, stopped_by = (select auth.uid())
     where (w.workspace_id, w.project_id, w.destination_id) = (p_workspace_id, v_proj, v_dest) and w.starts_at < v_now and w.ends_at > v_now;
    return;
  end if;
  if v_primary is null or v_primary = v_dest then return; end if;
  insert into contentpilot_private.sports_auto_publish_windows
    (workspace_id, project_id, destination_id, starts_at, ends_at, persistent, max_per_slot, max_per_window, max_per_day)
  select p_workspace_id, v_proj, v_dest, v_now, w.ends_at, w.persistent, w.max_per_slot, w.max_per_window, w.max_per_day
    from contentpilot_private.sports_auto_publish_windows w
   where (w.workspace_id, w.project_id, w.destination_id) = (p_workspace_id, v_proj, v_primary) and w.starts_at <= v_now and w.ends_at > v_now
     and not exists (select 1 from contentpilot_private.sports_auto_publish_windows x
                      where (x.workspace_id, x.project_id, x.destination_id) = (p_workspace_id, v_proj, v_dest)
                        and x.persistent = w.persistent and x.starts_at <= v_now and x.ends_at > v_now);
end $$;
