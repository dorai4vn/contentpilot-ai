-- Down for 20261226140000_mc_p4c_facebook_review_toggle: drop the two Owner RPCs and restore the exact P4b guard_channel_enabled
-- body. The facebook_app_review flag rows stay (P4b still owns the key; an operator can still set or delete them).
begin;

drop function public.set_facebook_app_review(uuid, boolean);
drop function public.get_facebook_app_review(uuid);

create or replace function contentpilot_private.guard_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.enabled and (tg_op = 'INSERT' or not old.enabled) then
    perform pg_advisory_xact_lock(hashtextextended('fanout:' || new.workspace_id || new.hub_id, 0));
    -- P4b: no Facebook send before Meta App Review is approved for the workspace
    if new.platform = 'facebook' and not contentpilot_private.facebook_review_approved(new.workspace_id) then
      raise exception 'facebook_app_review_pending' using errcode = 'CP409';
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

commit;
