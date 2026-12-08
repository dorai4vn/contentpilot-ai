-- CP04 final QC hardening (additive, replaces two RPC bodies only; no table change, no data touched).
--
--  1. store_channel_credential now requires the exact ciphertext ENVELOPE produced by the app (src/lib/channels/crypto.ts):
--       v1.<keyId>.<salt 16B b64url>.<iv 12B b64url>.<GCM tag 16B b64url>.<body b64url>
--     and p_key_id must equal the envelope key id. A raw token (e.g. "123456:ABC...") or any free text is refused (22023).
--     LIMITATION (by design): the database holds no key, so it can only check the SHAPE; it cannot prove the bytes are valid
--     AES-GCM. A manager calling the RPC directly can still store a well-formed but undecryptable envelope; that only breaks
--     that channel's own health check (decrypt fails closed). The envelope is never returned to non-managers and never logged.
--  2. record_channel_health takes the credential version the result was computed for. A stale result (credential rotated or
--     revoked while the check was running) is refused with 40001 and cannot overwrite the reset status. Health stays
--     informational: it is never an authorization or publish gate.
begin;

create or replace function public.store_channel_credential(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_version integer, p_key_id text, p_ciphertext text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_channel public.social_channels; v_env text[];
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_key_id is null or p_key_id !~ '^[a-z0-9]{4,32}$' or p_ciphertext is null or char_length(p_ciphertext) not between 40 and 4096 then
    raise exception 'Invalid credential' using errcode = '22023';
  end if;
  v_env := regexp_match(p_ciphertext, '^v1\.([a-z0-9]{4,32})\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{16}\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{2,}$');
  if v_env is null or v_env[1] <> p_key_id then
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

drop function public.record_channel_health(uuid, uuid, uuid, text, text, text, text, text);
create function public.record_channel_health(p_workspace_id uuid, p_hub_id uuid, p_channel_id uuid, p_credential_version integer,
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
