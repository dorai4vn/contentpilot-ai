-- MANUAL rollback of 20261207100000_social_channels.sql. Never auto-applied; never run against a live DB without owner approval.
-- DESTROYS channel, group and credential-ciphertext rows created by CP04. Export first if they matter.
begin;
drop function if exists public.record_channel_health(uuid,uuid,uuid,text,text,text,text,text);
drop function if exists public.read_channel_credential_ciphertext(uuid,uuid,uuid);
drop function if exists public.revoke_channel_credential(uuid,uuid,uuid);
drop function if exists public.store_channel_credential(uuid,uuid,uuid,integer,text,text);
drop function if exists public.next_credential_version(uuid,uuid,uuid);
drop function if exists public.change_group_members(uuid,uuid,uuid,uuid[],text);
drop function if exists public.set_channel_group_status(uuid,uuid,uuid,text);
drop function if exists public.create_channel_group(uuid,uuid,text,text,text);
drop function if exists public.set_channels_status(uuid,uuid,uuid[],text);
drop function if exists public.update_channel(uuid,uuid,uuid,text);
drop function if exists public.create_channel(uuid,uuid,text,text,text);
drop policy if exists "HUB managers read HUB audit" on public.hub_audit_events;
drop table if exists public.channel_credentials;
drop table if exists public.channel_group_members;
drop table if exists public.social_channels;
drop table if exists public.channel_groups;
drop function if exists contentpilot_private.guard_group_member();
commit;
