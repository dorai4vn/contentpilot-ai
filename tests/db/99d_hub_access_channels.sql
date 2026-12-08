\set ON_ERROR_STOP on
-- CP04: per-HUB authorization, channels, groups, credentials. Self-contained fixtures (prefix cd4).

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
-- Dummy ciphertext ENVELOPE (same shape as src/lib/channels/crypto.ts: v1.<keyId>.<salt22>.<iv16>.<tag22>.<body>). Not real GCM output.
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;

\set ws 'cd400000-0000-0000-0000-000000000001'
\set ws2 'cd400000-0000-0000-0000-000000000002'
\set owner '00000000-0000-0000-0000-0000000cd401'
\set admin '00000000-0000-0000-0000-0000000cd402'
\set viewer '00000000-0000-0000-0000-0000000cd403'
\set nogrant '00000000-0000-0000-0000-0000000cd404'
\set mgr '00000000-0000-0000-0000-0000000cd405'
\set outsider '00000000-0000-0000-0000-0000000cd406'

reset role;
insert into auth.users (id, email) select u::uuid, 'cd4-' || n || '@example.test'
from (values (:'owner', 1), (:'admin', 2), (:'viewer', 3), (:'nogrant', 4), (:'mgr', 5), (:'outsider', 6)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP04 WS', :'owner'), (:'ws2', 'CP04 other', :'outsider');
insert into public.workspace_members (workspace_id, user_id, role) values
  (:'ws', :'admin', 'admin'), (:'ws', :'viewer', 'member'), (:'ws', :'nogrant', 'member'), (:'ws', :'mgr', 'admin');  -- CP04.1: a HUB manager must be a workspace Admin with an explicit grant

select count(*) as dest0, (select count(*) from contentpilot_private.sports_automation_modes) as modes0 from public.publishing_destinations \gset
-- 1. structure
select pg_temp.check_mode((select bool_and(relrowsecurity) from pg_class where oid in
  ('public.hub_members'::regclass, 'public.hub_audit_events'::regclass, 'public.channel_groups'::regclass, 'public.social_channels'::regclass,
   'public.channel_group_members'::regclass, 'public.channel_credentials'::regclass)), 'all CP04 tables have RLS');
select pg_temp.check_mode(not has_table_privilege('authenticated', 'public.channel_credentials', 'select')
  and not has_table_privilege('service_role', 'public.channel_credentials', 'select')
  and not has_table_privilege('anon', 'public.channel_credentials', 'select')
  and not has_table_privilege('authenticated', 'public.social_channels', 'insert')
  and not has_table_privilege('authenticated', 'public.social_channels', 'update')
  and not has_table_privilege('authenticated', 'public.social_channels', 'delete')
  and not has_table_privilege('authenticated', 'public.channel_group_members', 'delete')
  and not has_table_privilege('authenticated', 'public.hub_members', 'insert')
  and not has_table_privilege('anon', 'public.social_channels', 'select'), 'credentials unreadable by every API role; no direct writes; anon denied');
select pg_temp.check_mode(not has_function_privilege('anon', 'public.create_channel(uuid,uuid,text,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.read_channel_credential_ciphertext(uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.grant_hub_member(uuid,uuid,uuid,public.hub_role)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.assert_hub_access(uuid,uuid,text)', 'execute'), 'RPC execute is limited to authenticated; private helpers are not callable');
select pg_temp.check_mode(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and (p.proname ilike '%decrypt%' or p.proname ilike '%plaintext%' or p.proname ilike '%reveal%')), 'no decrypt/plaintext RPC exists');

-- 2. HUBs
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'Hub A', 'hub-a') as hub_a \gset
select public.create_hub(:'ws', 'Hub B', 'hub-b') as hub_b \gset
select pg_temp.as_user(:'outsider');
select public.create_hub(:'ws2', 'Foreign', 'foreign') as hub_f \gset

-- 3. fail closed: ordinary member without grant
select pg_temp.as_user(:'nogrant');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_a') is null and not public.has_hub_access(:'ws', :'hub_a', 'viewer'), 'member without grant has no HUB role');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''X'',''-1001234567'')', :'ws', :'hub_a'), '42501', 'member without grant cannot create a channel');
select pg_temp.denied(format('select public.create_channel_group(%L,%L,''G'')', :'ws', :'hub_a'), '42501', 'member without grant cannot create a group');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''manager'')', :'ws', :'hub_a', :'nogrant'), '42501', 'member cannot self-grant');
select pg_temp.denied(format('insert into public.hub_members (workspace_id, hub_id, user_id, role) values (%L,%L,%L,''manager'')', :'ws', :'hub_a', :'nogrant'), '42501', 'no direct insert into hub_members');
select pg_temp.denied(format('select * from public.read_channel_credential_ciphertext(%L,%L,gen_random_uuid())', :'ws', :'hub_a'), '42501', 'member without grant cannot read ciphertext');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws2', :'hub_f', :'nogrant'), '42501', 'member cannot grant in a foreign workspace either');

-- 4. grants (Owner/Admin only)
select pg_temp.as_user(:'owner');
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.grant_hub_member(:'ws', :'hub_a', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_b', :'viewer', 'viewer');
select public.revoke_hub_member(:'ws', :'hub_b', :'viewer');
select pg_temp.check_mode((select count(*) from public.hub_members where hub_id = :'hub_b') = 0, 'Owner can grant and revoke (explicit, per HUB)');
select pg_temp.as_user(:'admin');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'nogrant'), '42501', 'CP04.1: workspace Admin cannot grant');
select pg_temp.denied(format('select public.revoke_hub_member(%L,%L,%L)', :'ws', :'hub_a', :'viewer'), '42501', 'CP04.1: workspace Admin cannot revoke');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'owner'), '22023', 'cannot grant to the Owner (implicit manager)');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'outsider'), '22023', 'grantee must belong to the same workspace');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_f', :'nogrant'), 'CP404', 'a HUB of another workspace is not addressable');
select pg_temp.as_user(:'outsider');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'nogrant'), '42501', 'outsider cannot grant in this workspace');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''X'',''-1001234567'')', :'ws', :'hub_a'), '42501', 'outsider cannot create channel in this workspace/HUB');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''X'',''-1001234567'')', :'ws2', :'hub_a'), 'CP404', 'cross-workspace: foreign HUB id with own workspace id is not found');

-- 5. channel lifecycle by a HUB manager; scope isolation across HUBs
select pg_temp.as_user(:'mgr');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG A', '-1001234567890') as ch_tg \gset
select public.create_channel(:'ws', :'hub_a', 'discord', 'DC A', '123456789012345678') as ch_dc \gset
select public.create_channel(:'ws', :'hub_a', 'facebook', 'FB A', '100000000001') as ch_fb \gset
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''dup'',''-1001234567890'')', :'ws', :'hub_a'), '23505', 'same target twice in one HUB is refused');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''bad'',''@name'')', :'ws', :'hub_a'), '22023', 'invalid telegram target');
select pg_temp.denied(format('select public.create_channel(%L,%L,''bogus'',''bad'',''12345'')', :'ws', :'hub_a'), '22023', 'unknown platform');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''x'',''-1001234567890'')', :'ws', :'hub_b'), '42501', 'manager of HUB A cannot create in HUB B');
select pg_temp.check_mode((select count(*) from public.social_channels) = 3, 'manager sees the 3 channels of HUB A');
select pg_temp.check_mode((select bool_and(not enabled and credential_status = 'none' and health_status = 'unknown' and publish_permission = 'unverified') from public.social_channels), 'new channels are disabled, no credential, health unknown, publish permission unverified');
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) from public.social_channels where hub_id = :'hub_a') = 3, 'viewer reads channels');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''v'',''-1009999999999'')', :'ws', :'hub_a'), '42501', 'viewer cannot create');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''abcd'',%L)', :'ws', :'hub_a', :'ch_tg', repeat('x', 50)), '42501', 'viewer cannot store credentials');
select pg_temp.denied(format('select * from public.read_channel_credential_ciphertext(%L,%L,%L)', :'ws', :'hub_a', :'ch_tg'), '42501', 'viewer cannot read ciphertext');
select pg_temp.denied('select * from public.channel_credentials', '42501', 'channel_credentials is not selectable');
select pg_temp.as_user(:'nogrant');
select pg_temp.check_mode((select count(*) from public.social_channels) = 0 and (select count(*) from public.channel_groups) = 0, 'member without grant sees zero channels/groups (RLS)');
select pg_temp.as_user(:'owner');
select pg_temp.check_mode((select count(*) from public.social_channels where hub_id = :'hub_a') = 3, 'Owner implicitly manages every HUB of the workspace');
select pg_temp.denied(format('select public.update_channel(%L,%L,%L,''Renamed'')', :'ws', :'hub_b', :'ch_tg'), 'CP404', 'a channel id addressed through another HUB is not found');

-- 6. groups and bulk operations
select pg_temp.as_user(:'mgr');
select public.create_channel_group(:'ws', :'hub_a', 'Telegram brand X', 'telegram', 'Brand X') as g_tg \gset
select public.create_channel_group(:'ws', :'hub_a', 'Mixed') as g_mix \gset
select pg_temp.denied(format('select public.create_channel_group(%L,%L,''telegram brand x'')', :'ws', :'hub_a'), '23505', 'group names are unique per HUB (case-insensitive)');
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,array[%L]::uuid[],''add'')', :'ws', :'hub_a', :'g_tg', :'ch_dc'), '22023', 'platform group refuses a channel of another platform');
select pg_temp.check_mode(public.change_group_members(:'ws', :'hub_a', :'g_mix', array[:'ch_tg', :'ch_dc', :'ch_fb']::uuid[], 'add') = 3, 'bulk add 3 channels to a mixed group');
select pg_temp.check_mode(public.change_group_members(:'ws', :'hub_a', :'g_mix', array[:'ch_tg', :'ch_tg']::uuid[], 'remove') = 1, 'duplicate ids in bulk are de-duplicated');
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,array[]::uuid[],''add'')', :'ws', :'hub_a', :'g_mix'), '22023', 'empty bulk refused');
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,(select array_agg(gen_random_uuid()) from generate_series(1,101)),''add'')', :'ws', :'hub_a', :'g_mix'), '22023', 'bulk larger than 100 refused');
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,array[gen_random_uuid()]::uuid[],''add'')', :'ws', :'hub_a', :'g_mix'), 'CP404', 'unknown channel in bulk aborts all');
select public.update_channel_group(:'ws', :'hub_a', :'g_mix', 'Mixed renamed');
select pg_temp.check_mode((select name from public.channel_groups where id = :'g_mix') = 'Mixed renamed', 'manager renames a group');
select pg_temp.denied(format('select public.update_channel_group(%L,%L,%L,''telegram BRAND x'')', :'ws', :'hub_a', :'g_mix'), '23505', 'group rename keeps names unique per HUB (case-insensitive)');
select pg_temp.denied(format('select public.update_channel_group(%L,%L,%L,''   '')', :'ws', :'hub_a', :'g_mix'), '22023', 'blank group name refused');
select pg_temp.denied(format('select public.update_channel_group(%L,%L,%L,''x'')', :'ws', :'hub_b', :'g_mix'), '42501', 'manager of HUB A cannot rename through HUB B');
select public.set_channel_group_status(:'ws', :'hub_a', :'g_mix', 'archived');
select public.set_channel_group_status(:'ws', :'hub_a', :'g_mix', 'active');
select pg_temp.check_mode((select status from public.channel_groups where id = :'g_mix') = 'active', 'group archive then restore');
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.update_channel_group(%L,%L,%L,''v'')', :'ws', :'hub_a', :'g_mix'), '42501', 'viewer cannot rename a group');
select pg_temp.as_user(:'nogrant');
select pg_temp.denied(format('select public.update_channel_group(%L,%L,%L,''n'')', :'ws', :'hub_a', :'g_mix'), '42501', 'member without grant cannot rename a group');
select pg_temp.as_user(:'owner');
select public.create_channel(:'ws', :'hub_b', 'telegram', 'TG B', '-1002222222222') as ch_b \gset
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,array[%L,%L]::uuid[],''add'')', :'ws', :'hub_a', :'g_mix', :'ch_tg', :'ch_b'), 'CP404', 'cross-HUB channel in a bulk call aborts the whole call');
select pg_temp.check_mode((select count(*) from public.channel_group_members where group_id = :'g_mix') = 2, 'aborted bulk changed nothing');
select pg_temp.denied(format('select public.set_channels_status(%L,%L,array[%L,%L]::uuid[],''archived'')', :'ws', :'hub_a', :'ch_tg', :'ch_b'), 'CP404', 'bulk archive with a foreign-HUB id aborts atomically');
select pg_temp.check_mode((select count(*) from public.social_channels where hub_id = :'hub_a' and status = 'active') = 3, 'nothing archived by the aborted bulk');
select pg_temp.check_mode(public.set_channels_status(:'ws', :'hub_a', array[:'ch_fb']::uuid[], 'archived') = 1, 'bulk archive works within the HUB');
select pg_temp.denied(format('select public.change_group_members(%L,%L,%L,array[%L]::uuid[],''add'')', :'ws', :'hub_a', :'g_tg', :'ch_fb'), '22023', 'archived channel cannot join a group');
select pg_temp.check_mode(public.set_channels_status(:'ws', :'hub_a', array[:'ch_fb']::uuid[], 'active') = 1, 'restore works (no delete exists)');

-- 7. credentials: ciphertext only, rotation, revocation
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode(public.next_credential_version(:'ws', :'hub_a', :'ch_tg') = 1, 'first credential version is 1');
-- envelope validation (negative cases first: none of them may change the channel)
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', '123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw-0123456789'), '22023', 'a raw Telegram-style token is refused as ciphertext');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', repeat('B', 50)), '22023', 'free text of valid length is refused');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', 'short'), '22023', 'ciphertext shape validated');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', replace(pg_temp.env('k1abcd', 'BODY'), 'v1.', 'v2.')), '22023', 'unknown envelope version refused');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', pg_temp.env('k9zzzz', 'BODY')), '22023', 'envelope key id must equal p_key_id');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', pg_temp.env('k1abcd', 'BODY') || '.extra'), '22023', 'envelope with an extra segment refused');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', pg_temp.env('k1abcd', 'BO DY+/=')), '22023', 'non base64url characters refused');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', 'v1.k1abcd.' || repeat('S', 21) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODY'), '22023', 'wrong salt length refused');
select pg_temp.check_mode((select credential_status = 'none' and credential_version = 0 from public.social_channels where id = :'ch_tg'), 'refused envelopes leave the channel untouched');
select public.store_channel_credential(:'ws', :'hub_a', :'ch_tg', 1, 'k1abcd', pg_temp.env('k1abcd', 'CIPHERTEXT-MARKER-' || repeat('A', 40)));
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_a', :'ch_tg', pg_temp.env('k1abcd', repeat('B', 30))), '40001', 'stale version does not overwrite a newer credential');
select pg_temp.denied(format('select public.store_channel_credential(%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_b', :'ch_tg', pg_temp.env('k1abcd', repeat('B', 30))), '42501', 'credential cannot be stored through another HUB');
select pg_temp.check_mode((select credential_status = 'active' and credential_version = 1 and health_status = 'unknown' from public.social_channels where id = :'ch_tg'), 'channel shows credential status/version only');
select pg_temp.check_mode((select ciphertext like '%CIPHERTEXT-MARKER%' from public.read_channel_credential_ciphertext(:'ws', :'hub_a', :'ch_tg')), 'manager server session reads opaque ciphertext');
select public.store_channel_credential(:'ws', :'hub_a', :'ch_tg', public.next_credential_version(:'ws', :'hub_a', :'ch_tg'), 'k2abcd', pg_temp.env('k2abcd', repeat('R', 30)));
select pg_temp.check_mode((select version = 2 and key_id = 'k2abcd' from public.read_channel_credential_ciphertext(:'ws', :'hub_a', :'ch_tg')), 'rotation replaces the credential and bumps the version');
select pg_temp.denied(format('select public.record_channel_health(%L,%L,%L,1,''ok'',null,''ok'',''ok'',''unverified'')', :'ws', :'hub_a', :'ch_tg'), '40001', 'stale health (rotated-away version 1) is refused');
select pg_temp.check_mode((select health_status = 'unknown' and last_health_at is null from public.social_channels where id = :'ch_tg'), 'stale health did not overwrite the reset status');
select public.record_channel_health(:'ws', :'hub_a', :'ch_tg', 2, 'ok', null, 'ok', 'ok', 'unverified');
select pg_temp.denied(format('select public.record_channel_health(%L,%L,%L,2,''ok'',''bad code!'',''ok'',''ok'',''unverified'')', :'ws', :'hub_a', :'ch_tg'), '22023', 'health result uses a fixed vocabulary');
select pg_temp.denied(format('select public.record_channel_health(%L,%L,%L,3,''ok'',null,''ok'',''ok'',''unverified'')', :'ws', :'hub_a', :'ch_tg'), '40001', 'health for a future/unknown version is refused');
select pg_temp.check_mode((select health_status = 'ok' and publish_permission = 'unverified' and last_health_at is not null from public.social_channels where id = :'ch_tg'), 'health stored; publish permission stays unverified');
select public.revoke_channel_credential(:'ws', :'hub_a', :'ch_tg');
select pg_temp.check_mode((select count(*) from public.read_channel_credential_ciphertext(:'ws', :'hub_a', :'ch_tg')) = 0, 'revoked credential returns nothing');
select pg_temp.denied(format('select public.revoke_channel_credential(%L,%L,%L)', :'ws', :'hub_a', :'ch_tg'), 'CP404', 'double revoke is not found');
select pg_temp.denied(format('select public.record_channel_health(%L,%L,%L,2,''ok'',null,''ok'',''ok'',''unverified'')', :'ws', :'hub_a', :'ch_tg'), '40001', 'stale health after revoke is refused');
select pg_temp.check_mode((select credential_status = 'revoked' and health_status = 'unknown' from public.social_channels where id = :'ch_tg'), 'revoke resets health');
select public.store_channel_credential(:'ws', :'hub_a', :'ch_tg', public.next_credential_version(:'ws', :'hub_a', :'ch_tg'), 'k2abcd', pg_temp.env('k2abcd', repeat('V', 30)));
select pg_temp.check_mode((select version = 3 from public.read_channel_credential_ciphertext(:'ws', :'hub_a', :'ch_tg')), 'credential can be re-created after revoke (version continues)');

reset role;
select pg_temp.check_mode((select ciphertext is not null and revoked_at is null from public.channel_credentials where channel_id = :'ch_tg'), 'superuser view: ciphertext stored');
select pg_temp.check_mode(not exists (select 1 from public.hub_audit_events where detail ~* 'marker|cipher' or action ~* 'marker'), 'audit never contains credential material');
select pg_temp.check_mode((select count(*) from public.hub_audit_events where action in ('credential_created', 'credential_rotated', 'credential_revoked')) >= 4, 'credential lifecycle is audited with codes only');
select pg_temp.check_mode(not exists (select 1 from public.social_channels c where c::text like '%CIPHERTEXT-MARKER%'), 'channel rows never carry credential material');

-- 8. composite FKs: mixing scopes is impossible even for direct writes
select pg_temp.denied(format('insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values (%L,%L,%L,%L)', :'ws', :'hub_a', :'g_mix', :'ch_b'), '23503', 'group member: channel of another HUB refused (composite FK)');
select pg_temp.denied(format('insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values (%L,%L,%L,%L)', :'ws', :'hub_b', :'g_mix', :'ch_b'), '23503', 'group member: group of another HUB refused (composite FK)');
select pg_temp.denied(format('insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values (%L,%L,''telegram'',''x'',''-1003333333333'')', :'ws2', :'hub_a'), '23503', 'channel: hub of another workspace refused');
select pg_temp.denied(format('insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext) values (%L,%L,%L,1,''k1abcd'',%L)', :'ws', :'hub_b', :'ch_dc', repeat('z', 50)), '23503', 'credential: channel of another HUB refused (composite FK)');
select pg_temp.denied(format('insert into public.hub_members (workspace_id, hub_id, user_id, role) values (%L,%L,%L,''viewer'')', :'ws', :'hub_a', :'outsider'), '23503', 'hub_members: grantee of another workspace refused');
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'ch_tg'), 'CP409', 'channels cannot be enabled outside a dynamic route (CP04.1 guard; CP04 blanket CHECK replaced)');
select pg_temp.denied(format('update public.channel_credentials set ciphertext = null where channel_id = %L', :'ch_tg'), '23514', 'revoked <=> wiped invariant');

-- 9. archived HUB denies everyone, data kept
set role authenticated;
select pg_temp.as_user(:'owner');
select public.archive_hub(:'ws', :'hub_b');
select pg_temp.check_mode((select count(*) from public.social_channels where hub_id = :'hub_b') = 0, 'archived HUB: channels hidden even from the Owner');
select pg_temp.denied(format('select public.create_channel(%L,%L,''telegram'',''n'',''-1004444444444'')', :'ws', :'hub_b'), 'CP404', 'archived HUB: Owner cannot add channels');
select pg_temp.denied(format('select public.grant_hub_member(%L,%L,%L,''viewer'')', :'ws', :'hub_b', :'viewer'), 'CP404', 'archived HUB: no new grants');
select pg_temp.as_user(:'mgr');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG A2', '-1005555555555');
reset role;
select pg_temp.check_mode((select count(*) from public.social_channels where hub_id = :'hub_b') = 1, 'archived HUB data is kept (no deletion)');
select pg_temp.check_mode(public.hub_access_role(:'ws', :'hub_b') is null, 'no JWT => no role');

-- 10. revoke takes effect immediately; demotion/removal drops grants
set role authenticated;
select pg_temp.as_user(:'owner');
select public.revoke_hub_member(:'ws', :'hub_a', :'viewer');
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) from public.social_channels) = 0, 'after revoke the former viewer sees nothing');
reset role;
delete from public.workspace_members where workspace_id = :'ws' and user_id = :'mgr';
select pg_temp.check_mode(not exists (select 1 from public.hub_members where user_id = :'mgr'), 'leaving the workspace drops HUB grants');
select pg_temp.check_mode((select count(*) from public.social_channels where created_by = :'mgr') >= 3, 'channels created by a departed member are kept');

-- 11. inert guarantees: channels are not destinations and touch no automation
select pg_temp.check_mode((select count(*) from public.publishing_destinations) = :dest0, 'channels create/alter no publishing destination (legacy destinations untouched)');
select pg_temp.check_mode((select count(*) from contentpilot_private.sports_automation_modes) = :modes0, 'creating HUBs and channels adds no automation row');
select pg_temp.check_mode((select count(*) = 3 and bool_and(inert) from public.hubs where id in (:'hub_a', :'hub_b', :'hub_f')), 'the three CP04-created HUBs (including the archived one) stay inert');

-- 12. bounded: per-HUB channel cap (1000)
insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref)
select :'ws', :'hub_a', 'discord', 'bulk ' || n, (10000000 + n)::text from generate_series(1, 1000) n;
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.create_channel(%L,%L,''discord'',''over'',''99999999'')', :'ws', :'hub_a'), '54000', 'per-HUB channel cap is enforced');
