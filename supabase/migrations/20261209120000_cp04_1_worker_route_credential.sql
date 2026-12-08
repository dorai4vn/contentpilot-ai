-- CP04.1 checkpoint 4 (additive). Worker integration for the dynamic Telegram route. See docs/architecture/CP04_1_DYNAMIC_CHANNEL_DESIGN.md §7.
--  * social_channels.enabled may now be true ONLY for Telegram and ONLY for the channel selected by a dynamic route; it is derived
--    from the route (trigger), never writable by API roles (no UPDATE grant on the table).
--  * read_route_channel_credential: scoped worker RPC (can_run_news) returning ciphertext of the ONE currently selected, active, enabled,
--    credentialed Telegram channel. No service role, no worker role change, no plaintext (decryption stays in the app with CHANNEL_CREDENTIAL_KEY).
--  * revalidate_route_send / contentpilot_private.route_send_state: single revalidation of route + version + mode (stop) + channel +
--    credential + destination. Called by the app immediately before every external send and enforced by triggers on EVERY claim path
--    (publish_deliveries -> 'sending', sports_auto_publish_deliveries insert). Fails closed; never falls back to the legacy destination.
--  * The CP503 guard on Semi/Auto for a dynamic route (guard_mode_route) is deliberately KEPT in this checkpoint.
begin;

alter table public.social_channels drop constraint social_channels_not_enabled;
alter table public.social_channels add constraint social_channels_enabled_telegram_only check (not enabled or platform = 'telegram');

create function contentpilot_private.guard_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.enabled and (tg_op = 'INSERT' or not old.enabled) then
    if new.platform <> 'telegram' or new.status <> 'active' or new.credential_status <> 'active'
       or not exists (select 1 from contentpilot_private.sports_delivery_routes r
                      where r.workspace_id = new.workspace_id and r.route = 'dynamic' and r.channel_id = new.id) then
      raise exception 'Channel cannot be enabled outside the dynamic route' using errcode = 'CP409';
    end if;
  end if;
  return new;
end $$;
create trigger social_channels_enabled_guard before insert or update of enabled on public.social_channels
for each row execute function contentpilot_private.guard_channel_enabled();

-- enabled is derived from the route: the selected channel is enabled, a previously selected one is disabled.
create function contentpilot_private.sync_route_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and old.channel_id is not null and old.channel_id is distinct from new.channel_id then
    update public.social_channels set enabled = false where id = old.channel_id and enabled;
  end if;
  if new.route = 'dynamic' and new.channel_id is not null then
    update public.social_channels set enabled = true where id = new.channel_id and not enabled;
  end if;
  return null;
end $$;
create trigger sports_delivery_routes_sync_enabled after insert or update on contentpilot_private.sports_delivery_routes
for each row execute function contentpilot_private.sync_route_channel_enabled();

-- One place that decides whether a send through p_destination_id is allowed right now. Returns 'ok' or a fixed reason code.
create function contentpilot_private.route_send_state(p_workspace_id uuid, p_destination_id uuid, p_route_version integer default null,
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
  select * into r from contentpilot_private.sports_delivery_routes x
   where x.workspace_id = p_workspace_id and x.route = 'dynamic' and x.destination_id = p_destination_id;
  if not found then return 'route_not_selected'; end if;
  if p_route_version is not null and r.version <> p_route_version then return 'route_changed'; end if;
  select * into m from contentpilot_private.sports_automation_modes x where (x.workspace_id, x.project_id) = (r.workspace_id, r.project_id);
  if not found or m.destination_id is distinct from p_destination_id or m.mode not in ('semi', 'auto') then return 'automation_off'; end if;
  if d.status <> 'active' or d.kind <> 'telegram' then return 'destination_inactive'; end if;
  select * into c from public.social_channels x where x.id = r.channel_id and x.workspace_id = p_workspace_id;
  if not found or c.id is distinct from d.channel_id or c.platform <> 'telegram' or c.status <> 'active' or not c.enabled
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
revoke all on function contentpilot_private.route_send_state(uuid, uuid, integer, integer) from public, anon, authenticated, service_role;

create function public.revalidate_route_send(p_workspace_id uuid, p_destination_id uuid, p_route_version integer default null,
  p_credential_version integer default null)
returns text language plpgsql stable security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then raise exception 'Worker is not authorized' using errcode = '42501'; end if;
  return contentpilot_private.route_send_state(p_workspace_id, p_destination_id, p_route_version, p_credential_version);
end $$;

-- Ciphertext of the selected channel ONLY (zero rows when no dynamic route / channel not eligible => the app fails closed).
create function public.read_route_channel_credential(p_workspace_id uuid, p_project_id uuid)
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
       and c.platform = 'telegram' and c.status = 'active' and c.enabled and c.credential_status = 'active';
end $$;

-- Claim paths: refuse (CP409, whole statement rolls back, nothing is sent) when the route state is not 'ok'. Legacy destinations are 'ok'
-- unless a dynamic route owns their project, so current behaviour is unchanged by default.
create function contentpilot_private.guard_delivery_claim()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text;
begin
  if new.status = 'sending' and old.status is distinct from 'sending' then
    v_state := contentpilot_private.route_send_state(new.workspace_id, new.destination_id);
    if v_state <> 'ok' then raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409'; end if;
  end if;
  return new;
end $$;
create trigger publish_deliveries_route_guard before update on public.publish_deliveries
for each row execute function contentpilot_private.guard_delivery_claim();

create function contentpilot_private.guard_auto_claim()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text; v_ws uuid; v_dest uuid;
begin
  select r.workspace_id, r.destination_id into v_ws, v_dest from public.content_publish_requests r where r.id = new.request_id;
  v_state := contentpilot_private.route_send_state(v_ws, v_dest);
  if v_state <> 'ok' then raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409'; end if;
  return new;
end $$;
create trigger sports_auto_publish_deliveries_route_guard before insert on contentpilot_private.sports_auto_publish_deliveries
for each row execute function contentpilot_private.guard_auto_claim();

revoke all on function contentpilot_private.guard_channel_enabled(), contentpilot_private.sync_route_channel_enabled(),
  contentpilot_private.guard_delivery_claim(), contentpilot_private.guard_auto_claim() from public, anon, authenticated, service_role;
revoke all on function public.revalidate_route_send(uuid, uuid, integer, integer), public.read_route_channel_credential(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.revalidate_route_send(uuid, uuid, integer, integer) to authenticated;
grant execute on function public.read_route_channel_credential(uuid, uuid) to authenticated;

commit;
