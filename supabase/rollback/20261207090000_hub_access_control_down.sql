-- MANUAL rollback of 20261207090000_hub_access_control.sql. Run 20261207100000_social_channels_down.sql FIRST.
-- Destroys hub_members grants and hub_audit_events. Never auto-applied; never run against a live DB without owner approval.
begin;
drop function if exists public.revoke_hub_member(uuid, uuid, uuid);
drop function if exists public.grant_hub_member(uuid, uuid, uuid, public.hub_role);
drop function if exists contentpilot_private.audit_hub(uuid, uuid, text, uuid, text);
drop function if exists contentpilot_private.assert_hub_access(uuid, uuid, text);
drop table if exists public.hub_audit_events;
drop table if exists public.hub_members;
drop function if exists public.has_hub_access(uuid, uuid, text);
drop function if exists public.hub_access_role(uuid, uuid);
drop type if exists public.hub_role;
commit;
