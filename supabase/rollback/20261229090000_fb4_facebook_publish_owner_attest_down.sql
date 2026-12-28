-- Rollback of 20261229090000_fb4_facebook_publish_owner_attest: restores record_channel_health verbatim from
-- 20261208100000_channel_credential_envelope_health_version (any HUB manager may record 'indicated').
begin;

create or replace function public.record_channel_health(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_credential_version integer,
  p_health text, p_code text, p_identity text, p_target text, p_publish text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_channel public.social_channels;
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
  update public.social_channels set health_status = p_health, health_code = p_code, identity_status = p_identity,
    target_status = p_target, publish_permission = p_publish, last_health_at = now()
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id);
end $$;

revoke all on function public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text) to authenticated;

commit;
