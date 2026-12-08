\set ON_ERROR_STOP on
-- CP04.1 checkpoint 2: role semantics (Owner / Admin of granted HUBs / Member read) and the Owner-only delivery route.
-- Self-contained fixtures (prefix ce4). No worker/delivery behaviour is exercised here (worker integration is a later checkpoint).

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

\set ws 'ce400000-0000-0000-0000-000000000001'
\set project 'ce400000-0000-0000-0000-0000000000a1'
\set owner '00000000-0000-0000-0000-0000000ce401'
\set adm_granted '00000000-0000-0000-0000-0000000ce402'
\set adm_none '00000000-0000-0000-0000-0000000ce403'
\set mem_view '00000000-0000-0000-0000-0000000ce404'
\set mem_legacy_mgr '00000000-0000-0000-0000-0000000ce405'
\set mem_none '00000000-0000-0000-0000-0000000ce406'

reset role;
insert into auth.users (id, email) select u::uuid, 'ce4-' || n || '@example.test'
from (values (:'owner', 1), (:'adm_granted', 2), (:'adm_none', 3), (:'mem_view', 4), (:'mem_legacy_mgr', 5), (:'mem_none', 6)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP04.1 WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values
  (:'ws', :'adm_granted', 'admin'), (:'ws', :'adm_none', 'admin'), (:'ws', :'mem_view', 'member'),
  (:'ws', :'mem_legacy_mgr', 'member'), (:'ws', :'mem_none', 'member');
select pg_temp.as_user(:'owner');
insert into public.content_projects (id, workspace_id, name) values (:'project', :'ws', 'Football');

set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'CE Hub A', 'ce-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'CE Hub B', 'ce-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'adm_granted', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'mem_view', 'viewer');

-- legacy data: an ordinary member that held a 'manager' grant under CP04 (inserted as superuser, as the old RPC allowed)
reset role;
insert into public.hub_members (workspace_id, hub_id, user_id, role) values (:'ws', :'hub_a', :'mem_legacy_mgr', 'manager');
select count(*) as grants_before from public.hub_members \gset

-- A. roles
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') = 'manager' and public.hub_access_role(:'ws', :'hub_b') = 'manager', 'Owner manages every HUB');
select pg_temp.as_user(:'adm_granted');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') = 'manager' and public.hub_access_role(:'ws', :'hub_b') is null, 'Admin manages only the granted HUB, other HUBs inert/denied');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'CE TG', '-1002000000001') as ch \gset
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''x'',''-1002000000002'')', :'ws', :'hub_b'), '42501', 'Admin cannot manage an ungranted HUB');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'mem_none'), '42501', 'Admin cannot grant');
select pg_temp.as_user(:'adm_none');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') is null and (select count(*) from public.social_channels) = 0, 'Admin without grant sees nothing (narrowing)');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''x'',''-1002000000003'')', :'ws', :'hub_a'), '42501', 'Admin without grant cannot create');
select pg_temp.as_user(:'mem_view');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') = 'viewer' and (select count(*) from public.social_channels) = 1, 'Member reads granted HUB');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''x'',''-1002000000004'')', :'ws', :'hub_a'), '42501', 'Member cannot write');
select pg_temp.as_user(:'mem_legacy_mgr');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') = 'viewer' and not public.has_hub_access(:'ws', :'hub_a', 'manager'), 'legacy manager grant of an ordinary Member is capped to read');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''x'',''-1002000000005'')', :'ws', :'hub_a'), '42501', 'legacy-manager Member cannot create');
select pg_temp.denied(format('select public.update_channel(%L,%L,%L,''renamed'')', :'ws', :'hub_a', :'ch'), '42501', 'legacy-manager Member cannot update (direct RPC)');
select pg_temp.denied(format('select public.next_credential_version(%L,%L,%L)', :'ws', :'hub_a', :'ch'), '42501', 'legacy-manager Member cannot touch credentials');
select pg_temp.denied(format('select * from public.read_channel_credential_ciphertext(%L,%L,%L)', :'ws', :'hub_a', :'ch'), '42501', 'legacy-manager Member cannot read ciphertext');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''manager'')', :'ws', :'hub_a', :'mem_legacy_mgr'), '42501', 'Member cannot self-escalate');
select pg_temp.as_user(:'mem_none');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') is null, 'Member without grant is denied');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''manager'')', :'ws', :'hub_a', :'mem_none'), '22023', 'manager role cannot be granted to an ordinary Member');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'owner'), '22023', 'Owner is not a valid grantee');
reset role;
select pg_temp.check_mode((select count(*) from public.hub_members) = :grants_before, 'existing grants preserved (no deletion, no automatic broad grants)');

-- B. route (fixtures as superuser: legacy destination + a channel with an active credential)
insert into public.publishing_destinations (workspace_id, kind, name, target_ref) values (:'ws', 'telegram', 'Legacy TG', '-1001999999999') returning id as legacy_dest \gset
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode) values (:'ws', :'project', :'legacy_dest', 'off');
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
values (:'ws', :'hub_a', :'ch', 1, 'k1abcd', 'v1.k1abcd.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY');
update public.social_channels set credential_status = 'active', credential_version = 1 where id = :'ch';

set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode((select route from public.get_sports_delivery_route(:'ws', :'project')) = 'legacy', 'default route is legacy');
select pg_temp.as_user(:'adm_granted');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',%L)', :'ws', :'project', :'ch'), '42501', 'Admin cannot switch the route');
select pg_temp.as_user(:'mem_view');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',%L)', :'ws', :'project', :'ch'), '42501', 'Member cannot switch the route');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',null)', :'ws', :'project'), '22023', 'dynamic needs a channel');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''legacy'',%L)', :'ws', :'project', :'ch'), '22023', 'legacy takes no channel');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',gen_random_uuid())', :'ws', :'project'), '22023', 'unknown channel refused');

-- not Off => refused
reset role;
update contentpilot_private.sports_automation_modes set mode = 'semi' where project_id = :'project';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',%L)', :'ws', :'project', :'ch'), 'CP409', 'switch refused while mode is not Off');
reset role;
update contentpilot_private.sports_automation_modes set mode = 'off' where project_id = :'project';

-- outstanding legacy delivery / approval blocks the cutover; pending approvals are untouched
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(public.set_sports_delivery_route(:'ws', :'project', 'dynamic', :'ch') >= 1, 'Owner switches to dynamic while Off with nothing outstanding');
select pg_temp.check_mode((select route = 'dynamic' and channel_id = :'ch' from public.get_sports_delivery_route(:'ws', :'project')), 'route reads dynamic');
reset role;
select pg_temp.check_mode((select count(*) = 1 from public.publishing_destinations where channel_id = :'ch' and kind = 'telegram' and target_ref = '-1002000000001'), 'one stable destination bound to the channel (no new queue)');
select pg_temp.check_mode((select destination_id from contentpilot_private.sports_automation_modes where project_id = :'project') = (select id from public.publishing_destinations where channel_id = :'ch') and (select mode from contentpilot_private.sports_automation_modes where project_id = :'project') = 'off', 'mode row follows the route and stays Off');
select pg_temp.denied(format('update public.publishing_destinations set channel_id = null where channel_id = %L', :'ch'), '42501', 'channel binding is immutable');
-- fail closed: no Semi/Auto on the dynamic route yet, no re-pointing to legacy through the mode setter
set role authenticated;
select pg_temp.as_user(:'owner');
-- activation: the fixture channel is eligible (active credential v1, enabled by the route, active HUB), so Semi is allowed on the dynamic route
reset role;
update public.social_channels set credential_status = 'revoked' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''semi'',40)', :'ws', :'project', :'ch'), 'CP503', 'Semi refused: credential revoked');
reset role;
update public.social_channels set credential_status = 'active' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
reset role;
update public.social_channels set credential_version = 2 where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''semi'',40)', :'ws', :'project', :'ch'), 'CP503', 'Semi refused: credential version mismatch (no ciphertext at current version)');
reset role;
update public.social_channels set credential_version = 1 where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
reset role;
update public.social_channels set target_ref = '-1002000000099' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''semi'',40)', :'ws', :'project', :'ch'), 'CP503', 'Semi refused: channel target differs from destination');
reset role;
update public.social_channels set target_ref = '-1002000000001' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
reset role;
update public.social_channels set status = 'archived' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''semi'',40)', :'ws', :'project', :'ch'), 'CP503', 'Semi refused: channel archived');
reset role;
update public.social_channels set status = 'active' where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
reset role;
update public.social_channels set enabled = false where id = :'ch';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''semi'',40)', :'ws', :'project', :'ch'), 'CP503', 'Semi refused: channel disabled');
reset role;
update public.social_channels set enabled = true where id = :'ch';
select pg_temp.check_mode((select count(*) = 1 from public.channel_credentials where channel_id = :'ch' and revoked_at is null and version = 1) and (select credential_status = 'active' and credential_version = 1 and enabled and status = 'active' and target_ref = '-1002000000001' from public.social_channels where id = :'ch'), 'fixture restored after negative activation tests');
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select count(*) from public.channel_credentials where channel_id = %L', :'ch'), '42501', 'channel_credentials stays denied for the Owner (no table grant)');
select public.set_sports_automation_mode(:'ws', :'project', (select id from public.publishing_destinations where channel_id = :'ch'), 'semi', 40);
reset role;
select pg_temp.check_mode((select mode from contentpilot_private.sports_automation_modes where project_id = :'project') = 'semi', 'Semi activated on the eligible dynamic route');
-- Off again before any re-pointing / rollback
set role authenticated;
select pg_temp.as_user(:'owner');
select public.set_sports_automation_mode(:'ws', :'project', (select id from public.publishing_destinations where channel_id = :'ch'), 'off', 40);
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,%L,''off'',40)', :'ws', :'project', :'legacy_dest'), 'CP409', 'mode setter cannot silently re-point the dynamic route to legacy');
-- explicit rollback while Off
select pg_temp.check_mode(public.set_sports_delivery_route(:'ws', :'project', 'legacy') >= 2, 'explicit rollback to legacy while Off');
reset role;
select pg_temp.check_mode((select destination_id from contentpilot_private.sports_automation_modes where project_id = :'project') = :'legacy_dest', 'rollback restores the legacy destination, data kept');
select pg_temp.check_mode((select count(*) = 1 from public.publishing_destinations where channel_id = :'ch'), 'channel destination row is kept after rollback');
-- legacy route: a channel-bound destination cannot be used by the mode setter
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,(select id from public.publishing_destinations where channel_id=%L),''off'',40)', :'ws', :'project', :'ch'), 'CP409', 'legacy route refuses a channel destination');
-- outstanding unknown outcome blocks both directions
reset role;
select count(*) as pend from public.content_publish_requests where destination_id = :'legacy_dest' \gset
select pg_temp.check_mode(contentpilot_private.destination_has_outstanding(:'ws', null) is not true, 'null destination is never outstanding');
select pg_temp.check_mode(not contentpilot_private.destination_has_outstanding(:'ws', :'legacy_dest'), 'no outstanding work on the legacy destination in this fixture');

-- privileges
select pg_temp.check_mode(not has_function_privilege('anon', 'public.set_sports_delivery_route(uuid,uuid,text,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.get_sports_delivery_route(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.destination_has_outstanding(uuid,uuid)', 'execute')
  and not has_table_privilege('authenticated', 'contentpilot_private.sports_delivery_routes', 'select')
  and not has_table_privilege('service_role', 'contentpilot_private.sports_delivery_routes', 'select'), 'route RPC limited to authenticated; route tables private');

-- C. checkpoint 13: Owner-only member identities (display name + email), scoped to the caller's own workspace
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000ce4f1', 'ce4-foreign-owner@example.test'), ('00000000-0000-0000-0000-0000000ce4f2', 'ce4-outsider@example.test');
insert into public.workspaces (id, name, created_by) values ('ce400000-0000-0000-0000-0000000000f1', 'CP04.1 foreign WS', '00000000-0000-0000-0000-0000000ce4f1');
-- user_profiles_before_write forces user_id := auth.uid(), so the profile must be created AS that member (authenticated, own row).
set role authenticated;
select pg_temp.as_user(:'mem_view');
insert into public.user_profiles (display_name) values ('Thành Viên Xem');
reset role;
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode((select count(*) = 6 from public.list_workspace_member_identities(:'ws')), 'Owner lists exactly the 6 members of own workspace');
select pg_temp.check_mode((select bool_and(email like 'ce4-%@example.test') from public.list_workspace_member_identities(:'ws')), 'Owner sees member emails (fallback identity)');
select pg_temp.check_mode(not exists (select 1 from public.list_workspace_member_identities(:'ws') where email like '%foreign%' or email like '%outsider%'), 'no cross-tenant identity in the result');
select pg_temp.check_mode((select display_name from public.list_workspace_member_identities(:'ws') where user_id = :'mem_view') = 'Thành Viên Xem', 'meaningful display name is returned when a profile exists');
select pg_temp.denied(format('select * from public.list_workspace_member_identities(%L)', 'ce400000-0000-0000-0000-0000000000f1'), '42501', 'Owner of ANOTHER workspace cannot list this/foreign identities (cross-tenant)');
select pg_temp.as_user(:'adm_granted');
select pg_temp.denied(format('select * from public.list_workspace_member_identities(%L)', :'ws'), '42501', 'Admin (even HUB-granted) cannot list identities');
select pg_temp.as_user(:'mem_view');
select pg_temp.denied(format('select * from public.list_workspace_member_identities(%L)', :'ws'), '42501', 'Member cannot list identities');
select pg_temp.as_user('00000000-0000-0000-0000-0000000ce4f2');
select pg_temp.denied(format('select * from public.list_workspace_member_identities(%L)', :'ws'), '42501', 'outsider (no membership) cannot list identities');
select pg_temp.as_user('00000000-0000-0000-0000-0000000ce4f1');
select pg_temp.denied(format('select * from public.list_workspace_member_identities(%L)', :'ws'), '42501', 'foreign Owner cannot list this workspace');
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(not has_function_privilege('anon', 'public.list_workspace_member_identities(uuid)', 'execute')
  and not has_function_privilege('service_role', 'public.list_workspace_member_identities(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.list_workspace_member_identities(uuid)', 'execute'), 'identity RPC: authenticated only (not anon/service_role)');
