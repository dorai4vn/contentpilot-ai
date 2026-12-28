\set ON_ERROR_STOP on
-- Multi-channel P1 (MULTI_CHANNEL_ROUTE_DESIGN.md rev. 4 §3.2, §3.5, §3.6; tests 1, 1a, 2): many enabled channels per HUB across
-- telegram/discord/facebook, Owner-only enable/disable, configurable per-HUB cap. Fixtures prefix mc1.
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
create function pg_temp.code(r jsonb) returns text language sql as $$ select case when (r->>'ok')::boolean then 'ok' else r->>'code' end $$;

\set ws '3c100000-0000-0000-0000-000000000001'
\set ws2 '3c100000-0000-0000-0000-000000000002'
\set owner '00000000-0000-0000-0000-00000003c101'
\set admin '00000000-0000-0000-0000-00000003c102'
\set plain '00000000-0000-0000-0000-00000003c103'
\set owner2 '00000000-0000-0000-0000-00000003c104'

reset role;
insert into auth.users (id, email) values (:'owner', 'mc1-1@example.test'), (:'admin', 'mc1-2@example.test'), (:'plain', 'mc1-3@example.test'),
  (:'owner2', 'mc1-4@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'MC1 WS', :'owner'), (:'ws2', 'MC1 WS2', :'owner2');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'admin', 'admin'), (:'ws', :'plain', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'MC Hub', 'mc-hub') as hub \gset
select public.create_hub(:'ws', 'MC Legacy Hub', 'mc-legacy') as hubl \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'MC TG1', '-1004000000001') as t1 \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'MC TG2', '-1004000000002') as t2 \gset
select public.create_channel(:'ws', :'hub', 'discord', 'MC DC', '40000000001') as d1 \gset
select public.create_channel(:'ws', :'hub', 'facebook', 'MC FB', '40000000002') as f1 \gset
select public.create_channel(:'ws', :'hub', 'discord', 'MC DC2', '40000000003') as d2 \gset
select public.create_channel(:'ws', :'hubl', 'discord', 'MC L DC', '40000000004') as l1 \gset
select pg_temp.as_user(:'owner2');
select public.create_hub(:'ws2', 'MC Other', 'mc-other') as hub2 \gset
select public.create_channel(:'ws2', :'hub2', 'discord', 'MC X DC', '40000000005') as x1 \gset
reset role;
select project_id as proj from public.hubs where id = :'hub' \gset
-- active credentials (no secret: placeholder envelope, as in 99f)
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
select c.workspace_id, c.hub_id, c.id, 1, 'k1mc01', 'v1.k1mc01.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY'
  from public.social_channels c where c.id in (:'t1', :'t2', :'d1', :'f1', :'d2', :'l1', :'x1');
update public.social_channels set credential_status = 'active', credential_version = 1 where id in (:'t1', :'t2', :'d1', :'f1', :'d2', :'l1', :'x1');

-- before any dynamic route: nothing can be enabled (guard and RPC)
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'d1'), 'CP409', 'no dynamic route: guard refuses a Discord channel');
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d1', true)) = 'route_not_dynamic', 'no dynamic route: RPC answers route_not_dynamic');

-- dynamic route on TG1 (primary); then the Owner enables channels of every platform in the same HUB
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'t1') as rv \gset
-- FB3: a Facebook channel sends only once its own publish permission is 'indicated' (RPC code + guard on every enable path)
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'f1', true)) = 'facebook_publish_unverified', 'FB3: Facebook enable refused while unverified');
reset role;
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'f1'), 'CP409', 'FB3: guard refuses an unverified Facebook enable');
update public.social_channels set publish_permission = 'denied' where id = :'f1';
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'f1'), 'CP409', 'FB3: guard refuses a denied Facebook enable');
select pg_temp.check_mode(not (select enabled from public.social_channels where id = :'f1'), 'FB3: Facebook channel stays off');
update public.social_channels set publish_permission = 'indicated' where id = :'f1';
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d1', true)) = 'ok', 'Owner enables a Discord channel');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'f1', true)) = 'ok', 'Owner enables a Facebook channel');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'t2', true)) = 'ok', 'Owner enables a second Telegram channel');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'t2', true)) = 'ok', 'enabling an enabled channel is idempotent');
reset role;
select pg_temp.check_mode((select count(*) = 4 and count(distinct platform) = 3 from public.social_channels where hub_id = :'hub' and enabled),
  'one HUB has 4 enabled channels across telegram, discord and facebook');
select pg_temp.check_mode((select count(*) = 3 from public.hub_audit_events where hub_id = :'hub' and action = 'channel_enabled'), 'each enable is audited once (idempotent call writes nothing)');

-- roles and tenants
set role authenticated;
select pg_temp.as_user(:'admin');
select pg_temp.denied(format('select public.set_route_channel_enabled(%L,%L,true)', :'ws', :'d2'), '42501', 'Admin cannot enable a channel');
select pg_temp.denied(format('select public.set_fanout_cap(%L,10)', :'ws'), '42501', 'Admin cannot change the cap');
select pg_temp.as_user(:'plain');
select pg_temp.denied(format('select public.set_route_channel_enabled(%L,%L,false)', :'ws', :'d1'), '42501', 'Member cannot disable a channel');
select pg_temp.as_user(:'owner2');
select pg_temp.denied(format('select public.set_route_channel_enabled(%L,%L,true)', :'ws', :'d2'), '42501', 'Owner of another workspace is refused');
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'x1', true)) = 'channel_ineligible', 'cross-tenant channel id => channel_ineligible (no leak)');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'l1', true)) = 'route_not_dynamic', 'channel of a HUB whose project has no dynamic route => route_not_dynamic');
reset role;
set role anon;
select pg_temp.denied(format('select public.set_route_channel_enabled(%L,%L,true)', :'ws', :'d2'), '42501', 'anon cannot execute the RPC');
reset role;

-- eligibility
update public.social_channels set credential_status = 'revoked' where id = :'d2';
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'channel_ineligible', 'revoked credential => channel_ineligible');
reset role;
update public.social_channels set credential_status = 'active', health_status = 'failing' where id = :'d2';
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'channel_failing', 'failing channel cannot be re-enabled until fixed (D3)');
reset role;
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'d2'), 'CP409', 'guard also refuses a failing channel (covers route selection)');
update public.social_channels set health_status = 'unknown' where id = :'d2';

-- configurable cap (D2): default 50, Owner sets 4 => the 5th enable is refused by RPC and by the guard; raising needs no migration
select pg_temp.check_mode(contentpilot_private.fanout_cap(:'ws') = 50, 'default cap is 50 without a config row');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.set_fanout_cap(:'ws', 4)) = '{"ok": true, "old": 50, "new": 4}'::jsonb, 'Owner sets the cap to 4 (old/new returned)');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'fanout_cap_reached', 'cap 4 with 4 enabled => fanout_cap_reached');
reset role;
select version as rv_cap from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
update public.social_channels set enabled = false where id = :'t2';
update public.social_channels set enabled = true where id = :'d2';
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',%L)', :'ws', :'proj', :'t2'), 'CP409', 'selecting a new route channel at the cap is refused (whole switch rolls back)');
reset role;
select pg_temp.check_mode((select version = :rv_cap and channel_id = :'t1' from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj'))
  and not (select enabled from public.social_channels where id = :'t2'), 'route unchanged and the channel still disabled after the refused switch');
update public.social_channels set enabled = false where id = :'d2';
update public.social_channels set enabled = true where id = :'t2';
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_fanout_cap(%L,0)', :'ws'), 'CP706', 'cap 0 refused');
select pg_temp.denied(format('select public.set_fanout_cap(%L,1001)', :'ws'), 'CP706', 'cap above the hard bound 1000 refused');
reset role;
select pg_temp.denied(format('update public.social_channels set enabled = true where id = %L', :'d2'), 'CP409', 'guard enforces the cap on a direct write too');
select pg_temp.check_mode((select set_by = :'owner'::uuid from contentpilot_private.pq_config where workspace_id = :'ws' and key = 'fanout_channels_per_hub'), 'cap change records who set it');
select pg_temp.check_mode(contentpilot_private.fanout_cap(:'ws2') = 50, 'cap is per workspace (other workspace keeps 50)');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.set_fanout_cap(:'ws', 3))->>'new' = '3', 'lowering the cap below the enabled count is allowed');
reset role;
select pg_temp.check_mode((select count(*) = 4 from public.social_channels where hub_id = :'hub' and enabled), 'lowering the cap disables nothing');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.set_fanout_cap(:'ws', 120))->>'new' = '120', 'raising the cap is a config change only');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'ok', 'after raising, the 5th channel can be enabled');

-- disable is always allowed; route reselect keeps the previous channel; legacy disables the route channel
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', false)) = 'ok', 'Owner disables a channel');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', false)) = 'ok', 'disabling a disabled channel is idempotent');
reset role;
select pg_temp.check_mode((select not enabled from public.social_channels where id = :'d2')
  and (select count(*) = 1 from public.hub_audit_events where target_id = :'d2' and action = 'channel_disabled'), 'disable applied and audited');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'t2') as rv2 \gset
reset role;
select pg_temp.check_mode((select enabled from public.social_channels where id = :'t1') and (select enabled from public.social_channels where id = :'d1'),
  'reselecting the primary keeps the previous primary and the other channels enabled');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'legacy');
reset role;
select pg_temp.check_mode((select not enabled from public.social_channels where id = :'t2') and (select enabled from public.social_channels where id = :'d1'),
  'route -> legacy disables the route channel only (CP04.1 behaviour kept; sends also require the dynamic route)');

-- P2a send path (T3–T7, §3.3, §4.3): fan-out destinations of any platform, worker credential pages, D3 auto-disable
\set worker '00000000-0000-0000-0000-00000003c105'
insert into auth.users (id, email) values (:'worker', 'mc1-5@example.test');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'worker', 'member');
insert into contentpilot_private.sports_news_workers (workspace_id, user_id) values (:'ws', :'worker');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'d1') as rv3 \gset
reset role;
select pg_temp.check_mode((select kind = 'discord' from public.publishing_destinations where channel_id = :'d1'), 'a Discord channel can be the route primary (destination kind = discord)');
select id as dd1 from public.publishing_destinations where channel_id = :'d1' \gset
select id as df1 from public.publishing_destinations where channel_id = :'f1' \gset
select id as dt1 from public.publishing_destinations where channel_id = :'t1' \gset
select id as dd2 from public.publishing_destinations where channel_id = :'d2' \gset
update public.hubs set inert = false where id = :'hub'; -- setup DML on the disposable DB only (precedent cp10_chain.sql:75)
update contentpilot_private.sports_automation_modes set mode = 'semi' where (workspace_id, project_id) = (:'ws', :'proj');
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'dd1') = 'ok', 'primary Discord destination is sendable');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'df1') = 'ok', 'fan-out Facebook destination is sendable');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'dt1') = 'ok', 'fan-out Telegram destination (old primary) is sendable');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'dd2') = 'channel_unavailable', 'destination of a disabled channel is refused');
select pg_temp.check_mode((select count(*) = 3 and count(distinct platform) = 3 and bool_and(destination_id is not null and ciphertext is not null)
  from public.read_fanout_channel_credentials(:'ws', :'proj')), 'worker reads the 3 enabled channels of 3 platforms (one page)');
select (array_agg(channel_id order by channel_id))[2] as page_cut from public.read_fanout_channel_credentials(:'ws', :'proj', null, 2) \gset
select pg_temp.check_mode((select count(*) from public.read_fanout_channel_credentials(:'ws', :'proj', null, 2)) = 2
  and (select count(*) from public.read_fanout_channel_credentials(:'ws', :'proj', :'page_cut', 2)) = 1, 'keyset pages: 2 + 1, no overlap');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'f1', 'E4', 'network'))->>'disabled' = 'false', 'E4 (temporary) never disables');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'t1', 'E3', 'rate_limited'))->>'strikes' = '1', 'E3 counts a strike');
select public.report_channel_failure(:'ws', :'t1', 'E3', 'rate_limited') from generate_series(1, 3);
reset role;
select pg_temp.check_mode((select enabled from public.social_channels where id = :'t1'), '4 strikes: still enabled');
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'t1', 'E3', 'rate_limited'))->>'disabled' = 'true', '5th strike within 1h disables the channel');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'f1', 'E1', 'unauthorized'))->>'disabled' = 'true', 'E1 (credential) disables at once');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'df1') = 'channel_unavailable' and public.revalidate_route_send(:'ws', :'dd1') = 'ok',
  'the auto-disabled channel stops, the other channel keeps sending (D3)');
select pg_temp.denied(format('select public.report_channel_failure(%L,%L,''E9'',''x'')', :'ws', :'d1'), '22023', 'unknown class refused');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'d1', 'E3', 'rate_limited'))->>'strikes' = '1', 'first strike on the primary');
reset role;
update contentpilot_private.channel_error_strikes set window_start = now() - interval '61 minutes' where channel_id = :'d1';
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.check_mode((public.report_channel_failure(:'ws', :'d1', 'E3', 'rate_limited'))->>'strikes' = '1', 'a strike after the 1-hour window starts a new window (fixed window, not gap-based)');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.report_channel_failure(%L,%L,''E1'',''x'')', :'ws', :'d1'), '42501', 'Owner is not the worker: cannot report failures');
select pg_temp.denied(format('select * from public.read_fanout_channel_credentials(%L,%L)', :'ws', :'proj'), '42501', 'Owner cannot read fan-out credentials');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'f1', true)) = 'channel_failing', 'auto-disabled channel needs a fix before the Owner re-enables it');
reset role;
select pg_temp.check_mode((select health_status = 'failing' and health_code = 'channel_unauthorized' from public.social_channels where id = :'f1')
  and (select count(*) = 2 from public.hub_audit_events where hub_id = :'hub' and action = 'channel_auto_disabled'),
  'auto-disable marks the channel failing with a fixed code and is audited (Owner notice source)');
update contentpilot_private.sports_automation_modes set mode = 'off' where (workspace_id, project_id) = (:'ws', :'proj');

-- P2b auto-publish windows per fan-out destination (T8–T11, §3.4)
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'ok', 'P2b: Owner enables DC2 again');
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'auto', 20) as mv \gset
reset role;
create function pg_temp.open_windows(p_dest uuid) returns bigint language sql as $$
  select count(*) from contentpilot_private.sports_auto_publish_windows w where w.destination_id = p_dest and w.starts_at <= clock_timestamp() and w.ends_at > clock_timestamp() $$;
select pg_temp.check_mode(pg_temp.open_windows(:'dd1') = 1 and pg_temp.open_windows(:'dd2') = 1 and pg_temp.open_windows(:'df1') = 0,
  'Auto opens one persistent window per enabled fan-out destination (primary Discord + DC2; disabled Facebook none)');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'t2', true)) = 'ok', 'P2b: Owner enables TG2 while Auto runs');
reset role;
select id as dt2 from public.publishing_destinations where channel_id = :'t2' \gset
select pg_temp.check_mode(pg_temp.open_windows(:'dt2') = 1 and (select bool_and(w.persistent and w.ends_at = 'infinity' and w.max_per_day = 20)
  from contentpilot_private.sports_auto_publish_windows w where w.destination_id = :'dt2'), 'a channel enabled during Auto copies the primary window (same end and limits)');
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.check_mode((select count(*) = 1 from public.get_sports_auto_publish_window(:'ws', :'proj', :'dt2'))
  and (select count(*) = 1 from public.get_sports_auto_publish_window(:'ws', :'proj', :'dd1')), 'worker sees the windows of Telegram and Discord destinations');
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', false)) = 'ok', 'P2b: Owner disables DC2 during Auto');
reset role;
select pg_temp.check_mode(pg_temp.open_windows(:'dd2') = 0 and pg_temp.open_windows(:'dt2') = 1, 'disabling a channel closes only its window');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'off', 20) as mv2 \gset
reset role;
select pg_temp.check_mode(pg_temp.open_windows(:'dd1') = 0 and pg_temp.open_windows(:'dt2') = 0, 'Off closes every fan-out window');
-- B1 (review #208): a queued delivery to a fan-out (secondary) destination can be claimed under Semi; the disabled channel is not sendable
update contentpilot_private.sports_automation_modes set mode = 'semi' where (workspace_id, project_id) = (:'ws', :'proj');
insert into public.content_posts (id, workspace_id, project_id, title, body) values ('3c100000-0000-0000-0000-0000000000b1', :'ws', :'proj', 'Tin', 'Noi dung');
insert into public.content_publish_requests (id, workspace_id, post_id, post_version, request_source, requested_by, expires_at, destination_id)
values ('3c100000-0000-0000-0000-0000000000c1', :'ws', '3c100000-0000-0000-0000-0000000000b1', 1, 'user', :'owner', now() + interval '7 days', :'dt2');
update public.content_publish_requests set expires_at = requested_at + interval '7 days' where id = '3c100000-0000-0000-0000-0000000000c1';
update public.content_publish_requests set status = 'approved', decided_by = :'owner', decided_at = clock_timestamp() + interval '1 second' where id = '3c100000-0000-0000-0000-0000000000c1';
insert into public.publish_deliveries (id, workspace_id, request_id, destination_id, post_id, post_version, status, next_attempt_at, idempotency_key)
values ('3c100000-0000-0000-0000-0000000000d1', :'ws', '3c100000-0000-0000-0000-0000000000c1', :'dt2', '3c100000-0000-0000-0000-0000000000b1', 1, 'queued', now(), 'request:3c100000-0000-0000-0000-0000000000c1');
update public.publish_deliveries set status = 'sending' where id = '3c100000-0000-0000-0000-0000000000d1';
select pg_temp.check_mode((select status = 'sending' from public.publish_deliveries where id = '3c100000-0000-0000-0000-0000000000d1'), 'claim guard accepts a fan-out (secondary) Telegram destination under Semi');
update public.publish_deliveries set status = 'failed', completed_at = now() where id = '3c100000-0000-0000-0000-0000000000d1';
select pg_temp.check_mode(contentpilot_private.route_send_state(:'ws', :'dd2') <> 'ok', 'the disabled DC2 destination is not sendable (claim filter skips it, trigger refuses it)');
select pg_temp.check_mode(pg_get_functiondef('public.claim_social_deliveries(uuid,uuid[])'::regprocedure) like '%route_send_state(q.workspace_id, q.destination_id) = ''ok''%',
  'claim candidates skip rows the trigger would refuse (no poison pill)');
update contentpilot_private.sports_automation_modes set mode = 'off' where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.check_mode(pg_get_functiondef('public.record_sports_news(uuid,uuid,text,text,numeric,text,text,text,text,uuid[])'::regprocedure) like '%fanout_cap(p_workspace_id)%',
  'record_sports_news destination limit follows the configurable cap (S4)');

-- P3d (Owner: no primary/fan-out distinction): the route channel is only an anchor; any usable channel is enough
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d1', false)) = 'ok', 'P3d: Owner disables the anchor channel (Discord DC1)');
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'semi', 20) as mv3 \gset
reset role;
select pg_temp.check_mode((select mode = 'semi' from contentpilot_private.sports_automation_modes where (workspace_id, project_id) = (:'ws', :'proj')),
  'P3d: Semi turns on with the anchor disabled while another channel (TG2) is usable');
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.check_mode(public.revalidate_route_send(:'ws', :'dt2') = 'ok' and public.revalidate_route_send(:'ws', :'dd1') = 'channel_unavailable',
  'P3d: with the anchor disabled the other channel keeps sending; the anchor is refused like any disabled channel');
select pg_temp.check_mode((select array_agg(channel_id) = array[:'t2']::uuid[] from public.read_fanout_channel_credentials(:'ws', :'proj')),
  'P3d: the worker page lists exactly the usable channels (anchor absent while disabled)');
select pg_temp.as_user(:'owner');
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'off', 20) as mv4 \gset
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'auto', 20) as mv5 \gset
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', true)) = 'ok', 'P3d: DC2 enabled during Auto with the anchor disabled');
reset role;
select pg_temp.check_mode(pg_temp.open_windows(:'dd1') = 1 and pg_temp.open_windows(:'dt2') = 1 and pg_temp.open_windows(:'dd2') = 1,
  'P3d: Auto with the anchor disabled: the project window stays, TG2 has one and DC2 (enabled later) copies it');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'d2', false)) = 'ok', 'P3d: DC2 disabled again');
select public.set_sports_automation_mode(:'ws', :'proj', :'dd1', 'off', 20) as mv6 \gset
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'t2', false)) = 'ok', 'P3d: Owner disables the last usable channel');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,%L,''semi'',20)', :'ws', :'proj', :'dd1'), 'CP503', 'P3d: no usable channel at all => Semi refused');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws', :'t2', true)) = 'ok', 'P3d: TG2 enabled again');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''legacy'')', :'ws', :'proj'), 'CP409',
  'P3d: an approved, undelivered request on a non-anchor channel (TG2) blocks the route switch');
reset role;
update public.publish_deliveries set status = 'cancelled' where id = '3c100000-0000-0000-0000-0000000000d1';
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'legacy');
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic') as rv4 \gset
reset role;
select pg_temp.check_mode((select channel_id = :'t2'::uuid from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj')),
  'P3d: dynamic without a channel picks an enabled usable channel as the internal anchor');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''legacy'',%L)', :'ws', :'proj', :'t2'), '22023', 'P3d: legacy with a channel is still invalid');
reset role;

-- privileges
select pg_temp.check_mode(
  not has_function_privilege('anon', 'public.set_route_channel_enabled(uuid,uuid,boolean)', 'execute')
  and not has_function_privilege('service_role', 'public.set_route_channel_enabled(uuid,uuid,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.set_fanout_cap(uuid,integer)', 'execute')
  and not has_function_privilege('service_role', 'public.set_fanout_cap(uuid,integer)', 'execute')
  and has_function_privilege('authenticated', 'public.set_fanout_cap(uuid,integer)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.fanout_cap(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.report_channel_failure(uuid,uuid,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.read_fanout_channel_credentials(uuid,uuid,uuid,integer)', 'execute')
  and not has_table_privilege('authenticated', 'contentpilot_private.channel_error_strikes', 'select')
  and not has_table_privilege('authenticated', 'public.social_channels', 'update'),
  'privileges: RPCs authenticated-only, cap helper private, no direct UPDATE on channels');

-- FB3: per-channel Facebook publish gate replaces the P4b/P4c workspace App Review flag (explicit and auto-picked anchor,
-- enable via the health-recorded permission, disable never blocked)
select pg_temp.check_mode(
  to_regprocedure('contentpilot_private.facebook_review_approved(uuid)') is null
  and to_regprocedure('public.get_facebook_app_review(uuid)') is null
  and to_regprocedure('public.set_facebook_app_review(uuid,boolean)') is null
  and not exists (select 1 from contentpilot_private.pq_config where key = 'facebook_app_review'),
  'FB3: App Review flag functions and rows are gone');
select pg_temp.denied(format('insert into contentpilot_private.pq_config (workspace_id, key, value) values (%L, ''facebook_app_review'', 1)', :'ws2'), 'CP706', 'FB3: the flag key is no longer accepted');
begin;
-- ws2's only usable channel is a Facebook one
set local session_replication_role = replica;
update public.social_channels set status = 'archived' where id = :'x1';
set local session_replication_role = origin;
select pg_temp.as_user(:'owner2');
set local role authenticated;
select public.create_channel(:'ws2', :'hub2', 'facebook', 'MC X FB', '40000000006') as xf \gset
reset role;
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
select c.workspace_id, c.hub_id, c.id, 1, 'k1mc01', 'v1.k1mc01.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY'
  from public.social_channels c where c.id = :'xf';
update public.social_channels set credential_status = 'active', credential_version = 1 where id = :'xf';
select project_id as proj2 from public.hubs where id = :'hub2' \gset
set local role authenticated;
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'',%L)', :'ws2', :'proj2', :'xf'), 'CP409', 'FB3: explicit unverified Facebook anchor refused');
select pg_temp.denied(format('select public.set_sports_delivery_route(%L,%L,''dynamic'')', :'ws2', :'proj2'), '22023', 'FB3: anchor auto-pick skips the unverified Facebook channel (none left to pick)');
-- FB4: a HUB manager records health but can only lower a Facebook posting right, never attest it
reset role;
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws2', :'admin', 'admin');
set local role authenticated;
select public.grant_hub_member(:'ws2', :'hub2', :'admin', 'manager');
select pg_temp.as_user(:'admin');
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'ok', null, 'ok', 'ok', 'indicated');
reset role;
select pg_temp.check_mode((select publish_permission = 'unverified' and health_status = 'ok' and last_health_at is not null from public.social_channels where id = :'xf'),
  'FB4: a HUB manager''s indicated result keeps the stored Facebook permission (health still recorded)');
set local role authenticated;
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'degraded', 'publish_not_permitted', 'ok', 'ok', 'denied');
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'ok', null, 'ok', 'ok', 'indicated');
reset role;
select pg_temp.check_mode((select publish_permission = 'denied' from public.social_channels where id = :'xf'),
  'FB4: a HUB manager can lower the Facebook permission, and a later manager indicated does not raise it');
set local role authenticated;
select pg_temp.as_user(:'owner2');
-- Facebook Connect / health check run by the Owner records the Page token's posting right
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'ok', null, 'ok', 'ok', 'indicated');
select pg_temp.check_mode((select publish_permission = 'indicated' from public.social_channels where id = :'xf'), 'FB4: the Owner attests the Facebook posting right');
-- a HUB manager's indicated keeps an attested value; a manager can lower the Owner's attest (fail-safe; the Owner re-checks)
select pg_temp.as_user(:'admin');
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'ok', null, 'ok', 'ok', 'indicated');
select pg_temp.check_mode((select publish_permission = 'indicated' from public.social_channels where id = :'xf'), 'FB4: a HUB manager''s indicated keeps an Owner-attested permission');
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'degraded', 'publish_not_permitted', 'ok', 'ok', 'denied');
select pg_temp.check_mode((select publish_permission = 'denied' from public.social_channels where id = :'xf'), 'FB4: a HUB manager can lower an Owner-attested permission');
select pg_temp.as_user(:'owner2');
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'ok', null, 'ok', 'ok', 'indicated');
select pg_temp.check_mode(public.set_sports_delivery_route(:'ws2', :'proj2', 'dynamic') > 0, 'FB3: auto-pick takes the verified Facebook channel');
reset role;
select pg_temp.check_mode((select channel_id = :'xf' from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws2', :'proj2')),
  'FB3: the verified Facebook channel is the anchor');
set local role authenticated;
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws2', :'xf', true)) = 'ok', 'FB3: Owner enables a verified Facebook channel');
-- a later check that finds no posting right: the channel stays as it is, can be turned off, and cannot be turned back on
select public.record_channel_health(:'ws2', :'hub2', :'xf', 1, 'degraded', 'publish_not_permitted', 'ok', 'ok', 'denied');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws2', :'xf', false)) = 'ok', 'FB3: Owner disables a denied Facebook channel');
select pg_temp.check_mode(pg_temp.code(public.set_route_channel_enabled(:'ws2', :'xf', true)) = 'facebook_publish_unverified', 'FB3: re-enable refused while denied');
reset role;
select pg_temp.check_mode(not (select enabled from public.social_channels where id = :'xf'), 'FB3: the Facebook channel is off');
-- FB4: other platforms are unchanged (a HUB manager's indicated is recorded)
set local role authenticated;
select pg_temp.as_user(:'owner2');
select public.create_channel(:'ws2', :'hub2', 'discord', 'MC X DC2', '40000000007') as xd \gset
reset role;
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
select c.workspace_id, c.hub_id, c.id, 1, 'k1mc01', 'v1.k1mc01.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY'
  from public.social_channels c where c.id = :'xd';
update public.social_channels set credential_status = 'active', credential_version = 1 where id = :'xd';
set local role authenticated;
select pg_temp.as_user(:'admin');
select public.record_channel_health(:'ws2', :'hub2', :'xd', 1, 'ok', null, 'ok', 'ok', 'indicated');
reset role;
select pg_temp.check_mode((select publish_permission = 'indicated' from public.social_channels where id = :'xd'), 'FB4: a HUB manager''s indicated is recorded on a non-Facebook channel');
rollback;

-- FB1 (#203 Facebook Connect): pending "pick your Pages" session; private table, HUB-manager RPCs, creator-only read/consume
select pg_temp.check_mode(
  has_function_privilege('authenticated', 'public.create_facebook_connect_session(uuid,uuid,jsonb,text,text)', 'execute')
  and has_function_privilege('authenticated', 'public.read_facebook_connect_session(uuid,uuid,uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.consume_facebook_connect_session(uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.create_facebook_connect_session(uuid,uuid,jsonb,text,text)', 'execute')
  and not has_function_privilege('service_role', 'public.read_facebook_connect_session(uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.consume_facebook_connect_session(uuid,uuid,uuid)', 'execute'),
  'FB1: session RPCs are authenticated-only');
select pg_temp.check_mode(
  not has_table_privilege('authenticated', 'contentpilot_private.facebook_connect_sessions', 'select')
  and not has_table_privilege('anon', 'contentpilot_private.facebook_connect_sessions', 'select')
  and not has_table_privilege('service_role', 'contentpilot_private.facebook_connect_sessions', 'select')
  and (select relrowsecurity from pg_class where oid = 'contentpilot_private.facebook_connect_sessions'::regclass),
  'FB1: session table has RLS and no API-role grant');
\set fbpages '[{"page_id":"50000000001","name":"Page A","eligible":true,"reason":null},{"page_id":"50000000002","name":"Page B","eligible":false,"reason":"scope_missing"}]'
\set fbct 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
begin;
set local role authenticated;
select pg_temp.as_user(:'plain');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub', :'fbpages', 'k1abcd', :'fbct'), '42501', 'FB1: a non-manager cannot create a session');
select pg_temp.as_user(:'owner2');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub', :'fbpages', 'k1abcd', :'fbct'), '42501', 'FB1: an outsider cannot create a session');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"12","name":"x","eligible":true,"reason":null}]', 'k1abcd', :'fbct'), '22023', 'FB1: a malformed Page id is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":true,"reason":null,"access_token":"t"}]', 'k1abcd', :'fbct'), '22023', 'FB1: an extra key (e.g. a token) in the Page list is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":true,"token":"EAAB"}]', 'k1abcd', :'fbct'), '22023', 'FB1: a token key in place of reason is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":false,"reason":1}]', 'k1abcd', :'fbct'), '22023', 'FB1: a non-string reason is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":false,"reason":{}}]', 'k1abcd', :'fbct'), '22023', 'FB1: an object reason is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":true,"reason":"token_invalid"}]', 'k1abcd', :'fbct'), '22023', 'FB1: eligible with a reason is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":false,"reason":null}]', 'k1abcd', :'fbct'), '22023', 'FB1: not eligible without a reason is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[1]', 'k1abcd', :'fbct'), '22023', 'FB1: a non-object element is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '{}', 'k1abcd', :'fbct'), '22023', 'FB1: an object instead of a list is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '1', 'k1abcd', :'fbct'), '22023', 'FB1: a scalar instead of a list is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":true,"reason":null},{"page_id":"50000000001","name":"y","eligible":true,"reason":null}]', 'k1abcd', :'fbct'), '22023', 'FB1: a duplicate Page is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub',
  '[{"page_id":"50000000001","name":"x","eligible":false,"reason":"other"}]', 'k1abcd', :'fbct'), '22023', 'FB1: an unknown reason code is refused');
select pg_temp.denied(format('select public.create_facebook_connect_session(%L, %L, %L::jsonb, %L, %L)', :'ws', :'hub', :'fbpages', 'k1abcd', 'short'), '22023', 'FB1: a too-short ciphertext is refused');
select public.create_facebook_connect_session(:'ws', :'hub', :'fbpages', 'k1abcd', :'fbct') as fbs1 \gset
select public.grant_hub_member(:'ws', :'hub', :'admin', 'manager');
select pg_temp.check_mode((select count(*) = 1 and bool_and(jsonb_array_length(pages) = 2 and key_id = 'k1abcd' and ciphertext = :'fbct')
  from public.read_facebook_connect_session(:'ws', :'hub', :'fbs1')), 'FB1: the creator reads the session');
select pg_temp.as_user(:'admin');
select pg_temp.check_mode((select count(*) = 0 from public.read_facebook_connect_session(:'ws', :'hub', :'fbs1')), 'FB1: another manager cannot read it');
select pg_temp.check_mode(not public.consume_facebook_connect_session(:'ws', :'hub', :'fbs1'), 'FB1: another manager cannot consume it');
select pg_temp.denied('select * from contentpilot_private.facebook_connect_sessions', '42501', 'FB1: no direct table read');
select pg_temp.as_user(:'owner');
select public.create_facebook_connect_session(:'ws', :'hub', :'fbpages', 'k1abcd', :'fbct') as fbs2 \gset
select pg_temp.check_mode((select count(*) = 0 from public.read_facebook_connect_session(:'ws', :'hub', :'fbs1')), 'FB1: a new session replaces the creator''s earlier one');
reset role;
update contentpilot_private.facebook_connect_sessions set expires_at = now() - interval '1 second' where id = :'fbs2';
set local role authenticated;
select pg_temp.check_mode((select count(*) = 0 from public.read_facebook_connect_session(:'ws', :'hub', :'fbs2')), 'FB1: an expired session is not readable');
select pg_temp.as_user(:'admin');
select public.create_facebook_connect_session(:'ws', :'hub', :'fbpages', 'k1abcd', :'fbct') as fbs3 \gset
reset role;
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.facebook_connect_sessions where hub_id = :'hub'), 'FB1: expired sessions of the HUB are purged on create');
set local role authenticated;
select pg_temp.check_mode(public.consume_facebook_connect_session(:'ws', :'hub', :'fbs3'), 'FB1: the creator consumes the session');
select pg_temp.check_mode(not public.consume_facebook_connect_session(:'ws', :'hub', :'fbs3'), 'FB1: consuming twice deletes nothing');
select pg_temp.check_mode((select count(*) = 0 from public.read_facebook_connect_session(:'ws', :'hub', :'fbs3')), 'FB1: a consumed session is gone');
reset role;
rollback;
