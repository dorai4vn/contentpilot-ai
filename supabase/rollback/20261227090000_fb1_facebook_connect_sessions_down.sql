-- Down for 20261227090000_fb1_facebook_connect_sessions: drops the three RPCs and the pending-session table.
-- Pending sessions are short-lived (30 min) and hold only data the user can recreate by connecting again; they are discarded.
begin;
drop function if exists public.consume_facebook_connect_session(uuid, uuid, uuid);
drop function if exists public.read_facebook_connect_session(uuid, uuid, uuid);
drop function if exists public.create_facebook_connect_session(uuid, uuid, jsonb, text, text);
drop table if exists contentpilot_private.facebook_connect_sessions;
commit;
