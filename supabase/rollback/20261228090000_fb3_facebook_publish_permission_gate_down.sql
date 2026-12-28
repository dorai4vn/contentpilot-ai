-- Rollback of 20261228090000_fb3_facebook_publish_permission_gate: restores the P4b/P4c workspace App Review flag gate
-- (function bodies verbatim from those migrations). The deleted pq_config flag rows are NOT restored.
begin;

create or replace function contentpilot_private.pq_config_cap(p_key text) returns integer
language sql immutable set search_path = '' as $$
  select case p_key
    when 'worker_concurrency' then 16 when 'claim_batch' then 10 when 'lease_leased_s' then 120 when 'lease_sending_s' then 300
    when 'http_timeout_s' then 30 when 'lease_generation_s' then 1200 when 'generation_total_lease_s' then 1200
    when 'retry_max_delivery' then 8 when 'retry_max_generation' then 5 when 'backoff_cap_s' then 3600
    when 'inflight_channel' then 4 when 'inflight_hub' then 8 when 'inflight_platform' then 16
    when 'provider_429_rejects_telegram' then 1 when 'provider_429_rejects_discord' then 1 when 'provider_429_rejects_facebook' then 1
    when 'fanout_channels_per_hub' then 1000
    when 'facebook_app_review' then 1 -- P4b: 1 = Meta App Review approved for this workspace
  end
$$;

create function contentpilot_private.facebook_review_approved(p_workspace_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from contentpilot_private.pq_config c
                  where (c.workspace_id, c.key) = (p_workspace_id, 'facebook_app_review') and c.value = 1)
$$;
revoke all on function contentpilot_private.facebook_review_approved(uuid) from public, anon, authenticated, service_role;

create or replace function contentpilot_private.guard_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.enabled and (tg_op = 'INSERT' or not old.enabled) then
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || new.workspace_id || new.hub_id, 0));
    -- P4b: no Facebook send before Meta App Review is approved for the workspace
    if new.platform = 'facebook' then
      -- P4c: shared with other enables, exclusive against set_facebook_app_review(revoke)
      perform pg_advisory_xact_lock_shared(hashtextextended('fbreview:' || new.workspace_id, 0));
      if not contentpilot_private.facebook_review_approved(new.workspace_id) then
        raise exception 'facebook_app_review_pending' using errcode = 'CP409';
      end if;
    end if;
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
  -- P2b lock order = the setters' (automation:<project> first, then fanout:<hub> in the guard): no lock-order cycle
  perform pg_advisory_xact_lock(hashtextextended('automation:' || c.workspace_id
    || (select h.project_id from public.hubs h where (h.workspace_id, h.id) = (c.workspace_id, c.hub_id)), 0));
  if p_enabled then
    -- lock first, then re-read: a concurrent enable of the same channel must see it enabled (idempotent), not count it against the cap
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || c.workspace_id || c.hub_id, 0));
    select * into c from public.social_channels x where x.id = c.id for update;
  end if;
  if c.enabled = p_enabled then return jsonb_build_object('ok', true); end if;
  if p_enabled then
    -- P4b: same rule as guard_channel_enabled, answered as a code instead of an exception
    if c.platform = 'facebook' and not contentpilot_private.facebook_review_approved(c.workspace_id) then
      return jsonb_build_object('ok', false, 'code', 'facebook_app_review_pending');
    end if;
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
  -- P2b: the channel joins (or leaves) the project's open auto-publish windows, never longer than the primary's window
  perform contentpilot_private.sync_channel_windows(c.workspace_id, c.id, p_enabled);
  perform contentpilot_private.audit_hub(c.workspace_id, c.hub_id,
    case when p_enabled then 'channel_enabled' else 'channel_disabled' end, c.id, c.platform);
  return jsonb_build_object('ok', true);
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
         and (c.platform <> 'facebook' or contentpilot_private.facebook_review_approved(c.workspace_id)) -- P4b: never pick a Facebook anchor before App Review
       order by c.enabled desc, c.id limit 1;
    end if;
    select * into v_ch from public.social_channels c where c.id = p_channel_id and c.workspace_id = p_workspace_id for update;
    if not found or v_ch.status <> 'active' or v_ch.health_status = 'failing' or v_ch.credential_status <> 'active'
       or not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (v_ch.workspace_id, v_ch.hub_id) and h.status = 'active') then
      raise exception 'Channel is not eligible' using errcode = '22023';
    end if;
    -- P4b: an explicit Facebook anchor is refused too (the anchor's destination receives posts as the project's mode destination)
    if v_ch.platform = 'facebook' and not contentpilot_private.facebook_review_approved(v_ch.workspace_id) then
      raise exception 'facebook_app_review_pending' using errcode = 'CP409';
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

create function public.get_facebook_app_review(p_workspace_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_at timestamptz;
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can read the Facebook App Review flag' using errcode = '42501';
  end if;
  select c.set_at into v_at from contentpilot_private.pq_config c
   where (c.workspace_id, c.key) = (p_workspace_id, 'facebook_app_review') and c.value = 1;
  return jsonb_build_object('approved', v_at is not null, 'set_at', v_at);
end $$;

create function public.set_facebook_app_review(p_workspace_id uuid, p_approved boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change the Facebook App Review flag' using errcode = '42501';
  end if;
  if p_approved is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if p_approved then
    insert into contentpilot_private.pq_config as x (workspace_id, key, value, set_by, set_at)
    values (p_workspace_id, 'facebook_app_review', 1, (select auth.uid()), clock_timestamp())
    on conflict (workspace_id, key) do nothing; -- already approved: keep who/when approved first
    return jsonb_build_object('ok', true);
  end if;
  perform pg_advisory_xact_lock(hashtextextended('fbreview:' || p_workspace_id, 0));
  if exists (select 1 from public.social_channels c where c.workspace_id = p_workspace_id and c.platform = 'facebook' and c.enabled) then
    return jsonb_build_object('ok', false, 'code', 'facebook_channels_enabled');
  end if;
  delete from contentpilot_private.pq_config c where (c.workspace_id, c.key) = (p_workspace_id, 'facebook_app_review');
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.get_facebook_app_review(uuid), public.set_facebook_app_review(uuid, boolean) from public, anon, service_role;
grant execute on function public.get_facebook_app_review(uuid), public.set_facebook_app_review(uuid, boolean) to authenticated;

commit;
