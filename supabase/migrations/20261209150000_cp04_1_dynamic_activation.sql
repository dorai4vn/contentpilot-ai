-- CP04.1 checkpoint 7: replace the temporary CP503 "dynamic route is Off-only" guard with proven activation conditions.
-- Semi/Auto on a dynamic route is allowed ONLY when the route's destination is the mode row's destination AND the channel is currently
-- eligible: destination active telegram bound to the route channel, channel telegram/active/enabled with matching target, credential
-- active at the current version (not revoked), HUB active. Otherwise CP503 (unchanged code) so existing denial semantics stay.
-- Every actual claim/send still re-runs route_send_state (claim triggers + revalidate_route_send), so enabling is never the only gate.
begin;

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
      if d.id is null or c.id is null or d.channel_id is distinct from c.id or d.kind <> 'telegram' or d.status <> 'active'
         or c.platform <> 'telegram' or c.status <> 'active' or not c.enabled or c.target_ref <> d.target_ref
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
revoke all on function contentpilot_private.guard_mode_route() from public, anon, authenticated, service_role;

commit;
