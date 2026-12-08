-- MANUAL rollback of 20261209120000_cp04_1_worker_route_credential.sql. Never auto-applied. Run BEFORE the 20261209090000 down script.
-- Only valid while every route is legacy (switch back while Off first). `enabled` is derived data: it is reset to false (no data loss).
begin;
do $q$
begin
  if exists (select 1 from contentpilot_private.sports_delivery_routes where route <> 'legacy') then
    raise exception 'rollback refused: a dynamic route is still active (switch to legacy while Off first)';
  end if;
end $q$;
drop trigger if exists sports_auto_publish_deliveries_route_guard on contentpilot_private.sports_auto_publish_deliveries;
drop trigger if exists publish_deliveries_route_guard on public.publish_deliveries;
drop trigger if exists sports_delivery_routes_sync_enabled on contentpilot_private.sports_delivery_routes;
drop trigger if exists social_channels_enabled_guard on public.social_channels;
drop function if exists contentpilot_private.guard_auto_claim();
drop function if exists contentpilot_private.guard_delivery_claim();
drop function if exists public.read_route_channel_credential(uuid, uuid);
drop function if exists public.revalidate_route_send(uuid, uuid, integer, integer);
drop function if exists contentpilot_private.route_send_state(uuid, uuid, integer, integer);
drop function if exists contentpilot_private.sync_route_channel_enabled();
drop function if exists contentpilot_private.guard_channel_enabled();
update public.social_channels set enabled = false where enabled;
alter table public.social_channels drop constraint social_channels_enabled_telegram_only;
alter table public.social_channels add constraint social_channels_not_enabled check (not enabled);
commit;
