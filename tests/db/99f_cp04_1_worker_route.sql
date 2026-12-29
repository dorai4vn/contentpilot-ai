\set ON_ERROR_STOP on
-- CP04.1 checkpoint 4: worker credential RPC, route revalidation, enable guard, claim-path triggers. Fixtures prefix cf4.
create function pg_temp.check_mode(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.denied(stmt text, expected text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;

\set ws 'cf400000-0000-0000-0000-000000000001'
\set project 'cf400000-0000-0000-0000-0000000000a1'
\set owner '00000000-0000-0000-0000-0000000cf401'
\set worker '00000000-0000-0000-0000-0000000cf402'
\set plain '00000000-0000-0000-0000-0000000cf403'

reset role;
insert into auth.users (id, email) values (:'owner', 'cf4-1@example.test'), (:'worker', 'cf4-2@example.test'), (:'plain', 'cf4-3@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP04.1 worker WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'worker', 'member'), (:'ws', :'plain', 'member');
insert into contentpilot_private.sports_news_workers (workspace_id, user_id) values (:'ws', :'worker');
select pg_temp.as_user(:'owner');
insert into public.content_projects (id, workspace_id, name) values (:'project', :'ws', 'Football');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'CF Hub', 'cf-hub') as hub \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'CF TG', '-1003000000001') as ch \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'CF TG2', '-1003000000002') as ch2 \gset
select public.create_channel(:'ws', :'hub', 'discord', 'CF DC', '30000000001') as chd \gset
reset role;
insert into public.publishing_destinations (workspace_id, kind, name, target_ref) values (:'ws', 'telegram', 'Legacy TG', '-1001999999998') returning id as legacy_dest \gset
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode) values (:'ws', :'project', :'legacy_dest', 'off');
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
values (:'ws', :'hub', :'ch', 1, 'k1abcd', 'v1.k1abcd.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY');
update public.social_channels set credential_status = 'active', credential_version = 1 where id in (:'ch');

-- enable guard: cannot be enabled outside the route, only Telegram
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'ch'), 'CP409', 'channel cannot be enabled outside the dynamic route');
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'chd'), 'CP409', 'a non-Telegram channel cannot be enabled (guard)');
-- Defence in depth until multi-channel P1; from P1 on (Owner D2/D4) the CHECK is gone on purpose and the guard is the single decider.
-- Both states are asserted because cp04_rollback.sh replays this suite on the CP04.1-only schema.
select set_config('cf4.chd', :'chd', false);
do $$ begin
  if exists (select 1 from pg_constraint where conname = 'social_channels_enabled_telegram_only') then
    alter table public.social_channels disable trigger social_channels_enabled_guard;
    perform pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', current_setting('cf4.chd')), '23514', 'a non-Telegram channel cannot be enabled (CHECK, defence in depth)');
    alter table public.social_channels enable trigger social_channels_enabled_guard;
  else
    raise notice 'ok - Telegram-only CHECK removed by multi-channel P1 (guard is the single decider)';
  end if;
end $$;
select pg_temp.check_mode((select not enabled from public.social_channels where id = :'ch'), 'channels start disabled');

-- legacy default: worker RPCs deny / are inert
set role authenticated;
select pg_temp.as_user(:'plain');
select pg_temp.denied(format('select * from public.read_route_channel_credential(%L,%L)', :'ws', :'project'), '42501', 'ordinary member cannot read the route credential');
select pg_temp.denied(format('select public.revalidate_route_send(%L,%L)', :'ws', :'legacy_dest'), '42501', 'ordinary member cannot call revalidation');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select * from public.read_route_channel_credential(%L,%L)', :'ws', :'project'), '42501', 'Owner is not the worker: no credential RPC either');

select pg_temp.as_user(:'worker');
select pg_temp.check_mode((select count(*) = 0 from public.read_route_channel_credential(:'ws', :'project')), 'legacy route: no credential is exposed to the worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'legacy_dest') = 'ok', 'legacy destination stays ok by default (behaviour unchanged)');
select pg_temp.denied(format('select * from public.read_channel_credential_ciphertext(%L,%L,%L)', :'ws', :'hub', :'ch'), '42501', 'worker still cannot use the hub-manager ciphertext RPC (no escalation)');

-- switch (Owner, Off)
select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'project', 'dynamic', :'ch') as rv \gset
reset role;
select id as cdest from public.publishing_destinations where channel_id = :'ch' \gset
select pg_temp.check_mode((select enabled from public.social_channels where id = :'ch') and not (select enabled from public.social_channels where id = :'ch2'), 'route enables ONLY the selected channel');
set role authenticated;
select pg_temp.as_user(:'worker');
select pg_temp.check_mode((select count(*) = 1 and bool_and(channel_id = :'ch' and destination_id = :'cdest' and target_ref = '-1003000000001' and credential_version = 1 and key_id = 'k1abcd' and route_version = :rv) from public.read_route_channel_credential(:'ws', :'project')), 'worker receives ciphertext of the selected channel only');
-- multi-channel P3d: the worker reads channels from the fan-out page; the route's own channel is a member even though it sits in
-- another project's HUB (as here). State-tolerant: cp04_rollback replays this file on schemas without that RPC.
create function pg_temp.fanout_has(p_ws uuid, p_project uuid, p_channel uuid) returns boolean language plpgsql as $f$
declare ok boolean;
begin
  if to_regprocedure('public.read_fanout_channel_credentials(uuid,uuid,uuid,integer)') is null then return true; end if;
  execute 'select bool_or(channel_id = $3) from public.read_fanout_channel_credentials($1, $2)' into ok using p_ws, p_project, p_channel;
  return coalesce(ok, false);
end $f$;
select pg_temp.check_mode(pg_temp.fanout_has(:'ws', :'project', :'ch'), 'P3d: the route channel in another HUB is in the worker channel page');
select pg_temp.as_user(:'plain');
select pg_temp.denied(format('select * from public.read_route_channel_credential(%L,%L)', :'ws', :'project'), '42501', 'ordinary member still denied on a dynamic route');
select pg_temp.as_user(:'worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'cdest') = 'automation_off', 'Off (emergency stop) => channel send refused');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'legacy_dest') = 'legacy_destination_inactive', 'legacy destination is inert on a dynamic route (no fallback)');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', gen_random_uuid()) = 'destination_unknown', 'unknown destination refused');

-- activation: Semi/Auto on the dynamic route is allowed only while every condition holds (guard replaces the temporary CP503 Off-only block)
reset role;
update public.social_channels set credential_status = 'revoked' where id = :'ch';
select pg_temp.denied(format('update contentpilot_private.sports_automation_modes set mode = ''semi'' where project_id = %L', :'project'), 'CP503', 'activation denied: credential not active');
update public.social_channels set credential_status = 'active' where id = :'ch';
update public.publishing_destinations set status = 'disabled' where id = :'cdest';
select pg_temp.denied(format('update contentpilot_private.sports_automation_modes set mode = ''auto'' where project_id = %L', :'project'), 'CP503', 'activation denied: destination not active');
update public.publishing_destinations set status = 'active' where id = :'cdest';
update public.hubs set status = 'archived', archived_at = now() where id = :'hub';
select pg_temp.denied(format('update contentpilot_private.sports_automation_modes set mode = ''semi'' where project_id = %L', :'project'), 'CP503', 'activation denied: HUB not active');
update public.hubs set status = 'active', archived_at = null where id = :'hub';
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
select pg_temp.check_mode((select mode = 'semi' from contentpilot_private.sports_automation_modes where project_id = :'project'), 'normal activation: Semi allowed when every condition holds');
update contentpilot_private.sports_automation_modes set mode = 'auto' where project_id = :'project';
select pg_temp.check_mode((select mode = 'auto' from contentpilot_private.sports_automation_modes where project_id = :'project'), 'normal activation: Auto allowed when every condition holds');
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
select pg_temp.denied(format('update contentpilot_private.sports_automation_modes set destination_id = %L where project_id = %L', :'legacy_dest', :'project'), 'CP409', 'mode row cannot be re-pointed away from the dynamic route (no fallback)');
set role authenticated;
select pg_temp.as_user(:'worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'cdest', :rv, 1) = 'ok', 'all conditions hold => ok');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'cdest', :rv + 1, 1) = 'route_changed', 'stale route version refused');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'cdest', :rv, 2) = 'credential_changed', 'stale credential version refused');

-- claim-path trigger: a queued delivery on the channel destination
reset role;
insert into public.content_posts (id, workspace_id, project_id, title, body) values ('cf400000-0000-0000-0000-0000000000b1', :'ws', :'project', 'Tin', 'Noi dung');
insert into public.content_publish_requests (id, workspace_id, post_id, post_version, request_source, requested_by, expires_at, destination_id)
values ('cf400000-0000-0000-0000-0000000000c1', :'ws', 'cf400000-0000-0000-0000-0000000000b1', 1, 'user', :'owner', now() + interval '7 days', :'cdest');
update public.content_publish_requests set expires_at = requested_at + interval '7 days' where id = 'cf400000-0000-0000-0000-0000000000c1';
update public.content_publish_requests set status = 'approved', decided_by = :'owner', decided_at = clock_timestamp() + interval '1 second' where id = 'cf400000-0000-0000-0000-0000000000c1';
insert into public.publish_deliveries (id, workspace_id, request_id, destination_id, post_id, post_version, status, next_attempt_at, idempotency_key)
values ('cf400000-0000-0000-0000-0000000000d1', :'ws', 'cf400000-0000-0000-0000-0000000000c1', :'cdest', 'cf400000-0000-0000-0000-0000000000b1', 1, 'queued', now(), 'request:cf400000-0000-0000-0000-0000000000c1');

-- route revoked mid-flight (credential revoked) => claim fails closed, nothing is sent, row stays queued
update public.channel_credentials set ciphertext = null, key_id = null, revoked_at = now() where channel_id = :'ch';
update public.social_channels set credential_status = 'revoked' where id = :'ch';
select pg_temp.denied(format('update public.publish_deliveries set status = ''sending'' where id = %L', 'cf400000-0000-0000-0000-0000000000d1'), 'CP409', 'claim refused when the credential is revoked');
select pg_temp.check_mode((select status = 'queued' from public.publish_deliveries where id = 'cf400000-0000-0000-0000-0000000000d1'), 'refused claim leaves the delivery queued (no implicit resend, no retarget)');
select pg_temp.check_mode((select destination_id = :'cdest' from public.content_publish_requests where id = 'cf400000-0000-0000-0000-0000000000c1'), 'approval keeps its destination');
set role authenticated;
select pg_temp.as_user(:'worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'cdest') = 'channel_unavailable' or public.revalidate_route_send(:'ws', :'cdest') = 'credential_unavailable', 'revoked credential => revalidation refuses');
select pg_temp.check_mode((select count(*) = 0 from public.read_route_channel_credential(:'ws', :'project')), 'revoked credential => worker gets no ciphertext (fails closed, no env fallback in the app)');
reset role;

-- Off again => claim refused as well
update public.channel_credentials set ciphertext = 'v1.k1abcd.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY', key_id = 'k1abcd', revoked_at = null where channel_id = :'ch';
update public.social_channels set credential_status = 'active' where id = :'ch';
update contentpilot_private.sports_automation_modes set mode = 'off' where project_id = :'project';
select pg_temp.denied(format('update public.publish_deliveries set status = ''sending'' where id = %L', 'cf400000-0000-0000-0000-0000000000d1'), 'CP409', 'claim refused while Off');
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
-- all valid => claim transition allowed
update public.publish_deliveries set status = 'sending' where id = 'cf400000-0000-0000-0000-0000000000d1';
select pg_temp.check_mode((select status = 'sending' from public.publish_deliveries where id = 'cf400000-0000-0000-0000-0000000000d1'), 'claim allowed when route/version/credential/mode are all valid');
update public.publish_deliveries set status = 'failed', completed_at = now(), last_error_code = 'delivery_unconfirmed' where id = 'cf400000-0000-0000-0000-0000000000d1';
select pg_temp.check_mode(contentpilot_private.destination_has_outstanding(:'ws', :'cdest'), 'unknown outcome (delivery_unconfirmed) blocks switching');

update contentpilot_private.sports_automation_modes set mode = 'off' where project_id = :'project';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''legacy'')', :'ws', :'project'), 'CP409', 'rollback to legacy refused while an unknown outcome is outstanding');
-- the Owner resolves the unknown outcome manually (no implicit resend), then rolls back explicitly while Off
reset role;
update public.publish_deliveries set status = 'cancelled', last_error_code = 'resolved_by_owner' where id = 'cf400000-0000-0000-0000-0000000000d1';
set role authenticated;
select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'project', 'legacy');
reset role;
select pg_temp.check_mode((select not enabled from public.social_channels where id = :'ch') and (select route = 'legacy' from contentpilot_private.sports_delivery_routes where project_id = :'project'), 'explicit rollback disables the channel again and restores legacy');
select pg_temp.check_mode((select status = 'cancelled' and external_post_id is null from public.publish_deliveries where id = 'cf400000-0000-0000-0000-0000000000d1'), 'rollback did not resend the delivery');
set role authenticated;
select pg_temp.as_user(:'worker');
select pg_temp.check_mode((select count(*) = 0 from public.read_route_channel_credential(:'ws', :'project')) and public.revalidate_route_send(:'ws', :'legacy_dest') = 'ok', 'after rollback the worker credential path is closed and legacy is ok again');
reset role;
select pg_temp.check_mode(has_function_privilege('authenticated', 'public.read_route_channel_credential(uuid,uuid)', 'execute') and not has_function_privilege('anon', 'public.read_route_channel_credential(uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.revalidate_route_send(uuid,uuid,integer,integer)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.route_send_state(uuid,uuid,integer,integer)', 'execute')
  and not has_table_privilege('authenticated', 'public.social_channels', 'update'), 'privileges: worker RPCs authenticated-only; helper private; enabled not API-writable');
