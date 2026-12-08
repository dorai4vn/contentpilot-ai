-- MANUAL rollback of 20261208100000 (disposable databases only unless the owner approved it). Run FIRST in the reverse order.
-- Restores the previous store_channel_credential (shape-only validation) and the 8-argument record_channel_health.
begin;
drop function if exists public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text);
create function public.record_channel_health(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_health text, p_code text,
  p_identity text, p_target text, p_publish text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_health not in ('ok', 'degraded', 'failing') or p_identity not in ('ok', 'failed') or p_target not in ('ok', 'failed')
     or p_publish not in ('unverified', 'indicated', 'denied') or (p_code is not null and p_code !~ '^[a-z_]{1,40}$') then
    raise exception 'Invalid health result' using errcode = '22023';
  end if;
  update public.social_channels set health_status = p_health, health_code = p_code, identity_status = p_identity,
    target_status = p_target, publish_permission = p_publish, last_health_at = now()
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id) and status = 'active';
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
end $$;
revoke all on function public.record_channel_health(uuid,uuid,uuid,text,text,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.record_channel_health(uuid,uuid,uuid,text,text,text,text,text) to authenticated;

create or replace function public.store_channel_credential(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_version integer, p_key_id text, p_ciphertext text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_channel public.social_channels;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_key_id is null or p_key_id !~ '^[a-z0-9]{4,32}$' or p_ciphertext is null or char_length(p_ciphertext) not between 40 and 4096 then
    raise exception 'Invalid credential' using errcode = '22023';
  end if;
  select * into v_channel from public.social_channels c
   where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, p_channel_id) and c.status = 'active' for update;
  if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
  if p_version is distinct from v_channel.credential_version + 1 then raise exception 'Version conflict' using errcode = '40001'; end if;
  insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext, created_by)
  values (p_workspace_id, p_hub_id, p_channel_id, p_version, p_key_id, p_ciphertext, (select auth.uid()))
  on conflict (channel_id) do update
    set version = excluded.version, key_id = excluded.key_id, ciphertext = excluded.ciphertext, rotated_at = now(), revoked_at = null;
  update public.social_channels set credential_status = 'active', credential_version = p_version, credential_updated_at = now(),
    health_status = 'unknown', health_code = null, identity_status = 'unknown', target_status = 'unknown', publish_permission = 'unverified', last_health_at = null
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_channel_id);
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, case when p_version = 1 then 'credential_created' else 'credential_rotated' end, p_channel_id, 'version:' || p_version);
end $$;
commit;
