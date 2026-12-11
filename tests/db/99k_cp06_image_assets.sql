\set ON_ERROR_STOP on
-- CP06 step 3: image assets / derivatives / revision binding (prefix c07). Disposable database only.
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

\set ws 'c0700000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0701'
\set view_a '00000000-0000-0000-0000-0000000c0702'
\set outsider '00000000-0000-0000-0000-0000000c0703'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'

reset role;
insert into auth.users (id, email) select u::uuid, 'c07-' || n || '@example.test' from (values (:'owner', 1), (:'view_a', 2), (:'outsider', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 img WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'view_a', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C07 Hub A', 'c07-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C07 Hub B', 'c07-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'view_a', 'viewer');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG', '-1007000000001') as tg \gset
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg', :'pv', :'ph') as snap \gset
select public.set_cp06_hub_enabled(:'ws', :'hub_a', true);
reset role; set role contentpilot_cp06_engine;
select public.create_canonical_story(:'ws', :'hub_a', 'img-story-1', 'event-v4', true, null, 'https://example.test/1', 'Alpha thang Beta', 's', pg_temp.sha('s1')) as st1 \gset
select public.create_canonical_story(:'ws', :'hub_a', 'img-story-2', 'event-v4', true, null, 'https://example.test/2', 'Gamma thang Delta', 's', pg_temp.sha('s2')) as st2 \gset
reset role;
-- variant + revision fixture (superuser)
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0700000-0000-0000-0000-0000000000a1', :'ws', :'hub_a', :'st1', 'request-key-1', pg_temp.sha('sel'), :'pv', :'ph', 'qc-1');
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000a1', :'st1', :'tg', 'telegram', :'snap');
insert into public.cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform) values ('c0700000-0000-0000-0000-0000000000b1', :'ws', :'hub_a', :'st1', :'tg', 'telegram');
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
values (:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', 1, :'st1', :'tg', 'c0700000-0000-0000-0000-0000000000a1', :'snap', 'Noi dung', '[]', pg_temp.sha('Noi dung'), 'qc-1');

-- A. originals ------------------------------------------------------------------------------------------------------------------
set role contentpilot_cp06_engine;
select public.record_story_image(:'ws', :'hub_a', :'st1', 'rss', 'https://img.example.test/a.jpg', now(), '{}', '{}', pg_temp.sha('img-a'), 'image/jpeg', 800, 600, 120000, 'blob://a', 'ipl-1.0') as asset1 \gset
select pg_temp.check_mode(public.record_story_image(:'ws', :'hub_a', :'st1', 'rss', 'https://img.example.test/a.jpg', now(), '{}', '{}', pg_temp.sha('img-a'), 'image/jpeg', 800, 600, 120000, 'blob://a', 'ipl-1.0') = :'asset1'::uuid,
  'same story + same bytes = idempotent (same id)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/b.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://b'',''ipl-1.0'')', :'ws', :'hub_a', :'st1', pg_temp.sha('img-b')),
  'CP602', 'a second, different original for the same story = conflict (one original per story)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''article'',''https://img.example.test/c.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://c'',''ipl-1.0'')', :'ws', :'hub_a', :'st2', pg_temp.sha('img-a')),
  'CP602', 'same bytes already bound to another story = cross-story reuse refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''search'',''https://img.example.test/s.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://s'',''ipl-1.0'')', :'ws', :'hub_a', :'st2', pg_temp.sha('img-s')),
  '23514', 'search original without verified rights + relevance evidence is refused (fail-closed)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/t.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,3000000,''blob://t'',''ipl-1.0'')', :'ws', :'hub_a', :'st2', pg_temp.sha('img-t')),
  '23514', 'original over the 2 MiB store cap is refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''http://img.example.test/t.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://t'',''ipl-1.0'')', :'ws', :'hub_a', :'st2', pg_temp.sha('img-t')),
  '23514', 'non-HTTPS source URL is refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/t.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://t'',''ipl-1.0'')', :'ws', :'hub_b', :'st2', pg_temp.sha('img-t')),
  'CP601', 'HUB B is Off: no new image work');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/t.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''blob://t'',''ipl-1.0'')', :'ws', :'hub_b', :'st1', pg_temp.sha('img-t')),
  'CP601', 'wrong HUB for the story is refused before touching data');
select public.record_story_image(:'ws', :'hub_a', :'st2', 'search', 'https://club.example.test/p', now(), '{"licence":"CC-BY-4.0","pageVerified":true}', '{"entities":["Gamma","Delta"],"dateDelta":0}',
  pg_temp.sha('img-s2'), 'image/png', 900, 700, 5000, 'blob://s2', 'ipl-1.0') as asset2 \gset
select pg_temp.check_mode(true, 'search original with verified rights + relevance evidence is stored');

-- B. derivatives ----------------------------------------------------------------------------------------------------------------
select public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'telegram_photo', pg_temp.sha('dk-tg'), pg_temp.sha('d-tg'), 800, 600, 50000, 'blob://d-tg') as der1 \gset
select pg_temp.check_mode(public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'telegram_photo', pg_temp.sha('dk-tg'), pg_temp.sha('d-tg'), 800, 600, 50000, 'blob://d-tg') = :'der1'::uuid,
  'same (asset, spec) + same bytes = shared/idempotent');
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,%L,800,600,50000,''blob://x'')', :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('dk-tg'), pg_temp.sha('other')),
  'CP602', 'same (asset, spec) with different bytes = conflict');
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,%L,800,600,50000,''blob://x'')', :'ws', :'hub_a', :'st2', :'asset1', pg_temp.sha('dk'), pg_temp.sha('o2')),
  'CP404', 'another story''s asset cannot take a derivative');
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''instagram'',%L,%L,800,600,50000,''blob://x'')', :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('dk'), pg_temp.sha('o3')),
  '23514', 'unknown spec key is refused');
select public.record_image_derivative(:'ws', :'hub_a', :'st2', :'asset2', 'telegram_photo', pg_temp.sha('dk-tg2'), pg_temp.sha('d-tg2'), 800, 600, 50000, 'blob://d-tg2');
select public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'discord_image', pg_temp.sha('dk-dc'), pg_temp.sha('d-dc'), 800, 600, 50000, 'blob://d-dc');

-- C. binding --------------------------------------------------------------------------------------------------------------------
select pg_temp.denied(format('select public.bind_variant_asset(%L,%L,%L,1,%L,''discord_image'')', :'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', :'asset1'),
  'CP603', 'a Discord derivative cannot be bound to a Telegram variant');
select pg_temp.denied(format('select public.bind_variant_asset(%L,%L,%L,1,%L,''telegram_photo'')', :'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', :'asset2'),
  '23503', 'another story''s asset cannot be bound (composite FK)');
select public.bind_variant_asset(:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', 1, :'asset1', 'telegram_photo');
select public.bind_variant_asset(:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', 1, :'asset1', 'telegram_photo');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_variant_asset_bindings) = 1, 'identical binding is idempotent (one row)');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.bind_variant_asset(%L,%L,%L,1,%L,''discord_image'')', :'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', :'asset1'),
  'CP603', 'platform mismatch is checked before the rebind');
reset role;

-- D. immutability, RLS, roles ---------------------------------------------------------------------------------------------------
select pg_temp.denied('update public.cv_image_assets set blob_ref = ''x''', '42501', 'assets are immutable');
select pg_temp.denied('delete from public.cv_image_derivatives', '42501', 'derivatives cannot be deleted');
select pg_temp.denied('truncate public.cv_variant_asset_bindings', '42501', 'bindings cannot be truncated');
select pg_temp.denied(format('insert into public.cv_image_derivatives (workspace_id, hub_id, story_id, asset_id, spec_key, derivation_key, parent_sha256, sha256, mime, width, height, bytes, blob_ref) values (%L,%L,%L,%L,''facebook_post'',%L,%L,%L,''image/jpeg'',10,10,10,''b'')',
  :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('k'), pg_temp.sha('wrong-parent'), pg_temp.sha('z')), '23503', 'derivative parent hash must equal the original''s hash');
set role authenticated;
select pg_temp.as_user(:'view_a');
select pg_temp.check_mode((select count(*) from public.cv_image_assets) = 2 and (select count(*) from public.cv_image_derivatives) = 3, 'HUB viewer reads assets and derivatives');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://i.example.test/z.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''b'',''p'')', :'ws', :'hub_a', :'st1', pg_temp.sha('zz')),
  '42501', 'API roles cannot call the engine-only RPC');
select pg_temp.denied('insert into public.cv_image_assets (workspace_id, hub_id, story_id) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid())', '42501', 'no direct write for authenticated');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) from public.cv_image_assets) = 0 and (select count(*) from public.cv_variant_asset_bindings) = 0, 'outsider sees nothing (RLS)');
reset role;
select pg_temp.check_mode(not has_table_privilege('anon', 'public.cv_image_assets', 'select') and not has_table_privilege('service_role', 'public.cv_image_derivatives', 'select'), 'anon/service_role have no table privileges');
