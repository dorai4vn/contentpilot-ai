-- MANUAL rollback of 20261208090000_channel_group_rename.sql. Never auto-applied; run BEFORE the social_channels down script.
begin;
drop function if exists public.update_channel_group(uuid,uuid,uuid,text);
commit;
