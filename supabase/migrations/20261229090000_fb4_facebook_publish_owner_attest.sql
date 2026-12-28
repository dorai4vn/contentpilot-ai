-- FB4 (docs/architecture/FACEBOOK_CONNECT_DESIGN.md §3.6, FB3 review SHOULD 1, Owner GO 2026-12-29): a Facebook channel's
-- publish_permission = 'indicated' (the FB3 enable gate) may be recorded only by the workspace Owner. A HUB manager's health
-- check or Facebook Connect still records health and may lower the permission ('denied'/'unverified'), but an 'indicated'
-- result from a non-Owner keeps the stored value. The app acts as the signed-in user (no service role), so the database cannot
-- tell the app's own call from a direct RPC call: the Owner, who alone can enable, is the trust root. Other platforms unchanged.
begin;

create or replace function public.record_channel_health(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_credential_version integer,
  p_health text, p_code text, p_identity text, p_target text, p_publish text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_channel public.social_channels; v_publish text := p_publish;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_credential_version is null or p_credential_version < 1
     or p_health not in ('ok', 'degraded', 'failing') or p_identity not in ('ok', 'failed') or p_target not in ('ok', 'failed')
     or p_publish not in ('unverified', 'indicated', 'denied') or (p_code is not null and p_code !~ '^[a-z_]{1,40}$') then
    raise exception 'Invalid health result' using errcode = '22023';
  end if;
  select * into v_channel from public.social_channels c
   where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id) and c.status = 'active' for update;
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
  -- Stale result: the credential was rotated or revoked after the check started. Never overwrite the reset state.
  if v_channel.credential_status <> 'active' or v_channel.credential_version <> p_credential_version then
    raise exception 'Stale health result' using errcode = '40001';
  end if;
  -- FB4: only the Owner (the one role that can enable a channel) may attest that a Facebook Page token can post.
  -- A HUB manager's check can still lower the permission, but never raises it: the stored value is kept.
  if v_channel.platform = 'facebook' and p_publish = 'indicated'
     and not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    v_publish := v_channel.publish_permission;
  end if;
  update public.social_channels set health_status = p_health, health_code = p_code, identity_status = p_identity,
    target_status = p_target, publish_permission = v_publish, last_health_at = now()
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id);
end $$;

revoke all on function public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text) to authenticated;

commit;
