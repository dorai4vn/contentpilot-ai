-- Multi-channel P4c (#203, Owner 2026-12-26 "làm nút bật cờ App Review cho Owner"): the Owner flips the workspace's
-- Facebook App Review flag (P4b private pq_config key facebook_app_review) from the app instead of operator SQL.
--  * public.get_facebook_app_review(ws) (Owner): {approved, set_at}.
--  * public.set_facebook_app_review(ws, approved) (Owner): approve = upsert value 1 (set_by/set_at record who); revoke = delete,
--    refused with code facebook_channels_enabled while any Facebook channel of the workspace is enabled (turn those off first),
--    so a revoked workspace never keeps sending to Facebook.
--  * guard_channel_enabled: a Facebook enable takes a SHARED advisory lock fbreview:<ws> before reading the flag; revoke takes it
--    EXCLUSIVE, so an enable and a revoke cannot both commit (no Facebook channel enabled without the flag).
begin;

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
