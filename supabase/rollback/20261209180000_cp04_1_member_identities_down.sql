-- MANUAL rollback of 20261209180000_cp04_1_member_identities.sql. Never auto-applied. Drops the read-only function; no data is changed.
begin;
drop function if exists public.list_workspace_member_identities(uuid);
commit;
