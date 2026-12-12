\set ON_ERROR_STOP on
-- CP06: RSS image URL pinned write-once to the immutable source revision (prefix c08). Disposable database only.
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
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;

\set ws 'c0800000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0801'
\set viewer '00000000-0000-0000-0000-0000000c0802'
\set outsider '00000000-0000-0000-0000-0000000c0803'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'

reset role;
insert into auth.users (id, email) select u::uuid, 'c08-' || n || '@example.test' from (values (:'owner', 1), (:'viewer', 2), (:'outsider', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 rss pin WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'viewer', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C08 Hub A', 'c08-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C08 Hub B', 'c08-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'viewer', 'viewer');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG', '-1008000000001') as tg \gset
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg', :'pv', :'ph') as snap \gset
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
reset role; set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'rss-story-1', 'event-v4', true, null, 'https://news.example.test/1', 'Alpha thang Beta', 's', pg_temp.sha('r1')) as st1 \gset
select cp06_test.append_source_revision(:'ws', :'hub_a', :'st1', 'https://news.example.test/1', 'Alpha thang Beta (sua)', 's2', pg_temp.sha('r2')) as rev2 \gset
reset role;
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0800000-0000-0000-0000-0000000000a1', :'ws', :'hub_a', :'st1', 'request-key-1', pg_temp.sha('sel'), :'pv', :'ph', 'qc-1');
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1', :'st1', :'tg', 'telegram', :'snap');
insert into public.cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision)
values (:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1', :'st1', 1);

set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.get_source_rss_image(:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1')) = jsonb_build_object('revision', 1, 'pinned', false, 'rss_image_url', null),
  'before any pin: pinned=false, no URL (article only)');
select cp06_test.pin_source_rss_image(:'ws', :'hub_a', :'st1', 1, 'https://cdn.example.test/rss1.png');
select cp06_test.pin_source_rss_image(:'ws', :'hub_a', :'st1', 1, 'https://cdn.example.test/rss1.png');
select pg_temp.check_mode((public.get_source_rss_image(:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1'))->>'rss_image_url' = 'https://cdn.example.test/rss1.png', 'pinned URL is returned; same-value retry is idempotent');
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,1,%L)', :'ws', :'hub_a', :'st1', 'https://cdn.example.test/other.png'), 'CP602', 'changed URL for a pinned revision = conflict');
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,1,null)', :'ws', :'hub_a', :'st1'), 'CP602', 'URL -> NULL for a pinned revision = conflict');
select cp06_test.pin_source_rss_image(:'ws', :'hub_a', :'st1', 2, 'https://cdn.example.test/rss2.png'); -- a newer revision pins its own URL
select pg_temp.check_mode((public.get_source_rss_image(:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1'))->>'rss_image_url' = 'https://cdn.example.test/rss1.png',
  'the selection keeps its PINNED revision (1); a later revision URL does not leak into it');
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,9,%L)', :'ws', :'hub_a', :'st1', 'https://cdn.example.test/x.png'), 'CP404', 'unknown revision refused');
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,1,%L)', :'ws', :'hub_b', :'st1', 'https://cdn.example.test/x.png'), 'CP601', 'another HUB (Off) cannot pin; never a write');
select pg_temp.denied(format('select public.get_source_rss_image(%L,%L,%L)', :'ws', :'hub_b', 'c0800000-0000-0000-0000-0000000000a1'), 'CP404', 'cross-HUB selection read refused');
reset role;
select pg_temp.denied(format('insert into public.cv_source_images (workspace_id, hub_id, story_id, revision, rss_image_url) values (%L,%L,%L,1,%L)', :'ws', :'hub_a', :'st1', 'http://cdn.example.test/p.png'), '23514', 'http:// URL refused by CHECK');
select pg_temp.denied(format('insert into public.cv_source_images (workspace_id, hub_id, story_id, revision, rss_image_url) values (%L,%L,%L,1,%L)', :'ws', :'hub_a', :'st1', 'https://user@cdn.example.test/p.png'), '23514', 'credentials in URL refused by CHECK');
select pg_temp.denied(format('update public.cv_source_images set rss_image_url = null where story_id = %L', :'st1'), '42501', 'pinned rows are immutable (superuser UPDATE refused)');
select pg_temp.denied(format('delete from public.cv_source_images where story_id = %L', :'st1'), '42501', 'pinned rows cannot be deleted');
select pg_temp.denied(format('insert into public.cv_source_images (workspace_id, hub_id, story_id, revision, rss_image_url) values (%L,%L,%L,3,null)', :'ws', :'hub_b', :'st1'), '23503', 'composite FK: wrong HUB / nonexistent revision refused');

-- API roles: no engine RPC, no direct write; viewers read, outsiders do not
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,2,%L)', :'ws', :'hub_a', :'st1', 'https://cdn.example.test/x.png'), '42501', 'authenticated owner cannot call pin_source_rss_image');
select pg_temp.denied(format('select public.get_source_rss_image(%L,%L,%L)', :'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1'), '42501', 'authenticated cannot call get_source_rss_image');
select pg_temp.denied(format('insert into public.cv_source_images (workspace_id, hub_id, story_id, revision) values (%L,%L,%L,2)', :'ws', :'hub_a', :'st1'), '42501', 'no direct insert for authenticated');
select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) from public.cv_source_images) = 2, 'HUB viewer reads the pins');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) from public.cv_source_images) = 0, 'outsider sees no pins (RLS)');
reset role; set role anon;
select pg_temp.denied('select count(*) from public.cv_source_images', '42501', 'anon has no access');
reset role;

-- Off: pin refused, reads still allowed (settle/control only)
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_cp06_hub_enabled(:'ws', :'hub_a', false);
reset role; set role contentpilot_cp06_engine;
select pg_temp.denied(format('select cp06_test.pin_source_rss_image(%L,%L,%L,2,null)', :'ws', :'hub_a', :'st1'), 'CP601', 'HUB Off blocks a new pin');
select pg_temp.check_mode((public.get_source_rss_image(:'ws', :'hub_a', 'c0800000-0000-0000-0000-0000000000a1'))->>'revision' = '1', 'HUB Off still allows the read');
reset role;
