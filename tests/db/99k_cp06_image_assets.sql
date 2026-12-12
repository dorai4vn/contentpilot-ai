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

create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;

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
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'img-story-1', 'event-v4', true, null, 'https://example.test/1', 'Alpha thang Beta', 's', pg_temp.sha('s1')) as st1 \gset
select cp06_test.pin_rights(:'ws', :'hub_a', :'st1', 1);
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'img-story-2', 'event-v4', true, null, 'https://example.test/2', 'Gamma thang Delta', 's', pg_temp.sha('s2')) as st2 \gset
select cp06_test.pin_rights(:'ws', :'hub_a', :'st2', 1);
reset role;
-- variant + revision fixture (superuser)
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0700000-0000-0000-0000-0000000000a1', :'ws', :'hub_a', :'st1', 'request-key-1', pg_temp.sha('sel'), :'pv', :'ph', 'qc-1');
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000a1', :'st1', :'tg', 'telegram', :'snap');
insert into public.cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform) values ('c0700000-0000-0000-0000-0000000000b1', :'ws', :'hub_a', :'st1', :'tg', 'telegram');
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
values (:'ws', :'hub_a', 'c0700000-0000-0000-0000-0000000000b1', 1, :'st1', :'tg', 'c0700000-0000-0000-0000-0000000000a1', :'snap', 'Noi dung', '[]', pg_temp.sha('Noi dung'), 'qc-1');

-- A. originals (real bytes: the DB derives sha256 / MIME / dimensions / length itself) -------------------------------------------
set role contentpilot_cp06_engine;
select j->>'sha256' as a_sha, (j->>'bytes')::int as a_len from (select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(800, 600, 'img-a')) j) x \gset
select pg_temp.check_mode((select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(800, 600, 'img-a'))->>'sha256') = :'a_sha', 'storing identical bytes twice is idempotent');
select pg_temp.denied(format('select public.store_image_blob(%L, %L, ''original'', pg_temp.png(6000, 4500, ''mp''))', :'ws', :'hub_a'),
  '23514', 'original > 25 MP refused by the DB (design bound)');
select pg_temp.denied(format('select public.store_image_blob(%L, %L, ''original'', pg_temp.png(3000, 800, ''asp''))', :'ws', :'hub_a'),
  '23514', 'original with aspect ratio > 3:1 refused by the DB');
select pg_temp.check_mode((select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(2400, 800, 'asp-ok'))->>'width') = '2400', 'original at exactly 3:1 is accepted');
select public.record_story_image(:'ws', :'hub_a', :'st1', 'rss', 'https://img.example.test/a.png', now(), '{}', '{}', :'a_sha', 'image/png', 800, 600, :'a_len', 'pg:' || :'a_sha', 'ipl-1.0') as asset1 \gset
select pg_temp.check_mode(public.record_story_image(:'ws', :'hub_a', :'st1', 'rss', 'https://img.example.test/a.png', now(), '{}', '{}', :'a_sha', 'image/png', 800, 600, :'a_len', 'pg:' || :'a_sha', 'ipl-1.0') = :'asset1'::uuid,
  'same story + same bytes = idempotent (same id)');
select j->>'sha256' as b_sha, (j->>'bytes')::int as b_len from (select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(800, 600, 'img-b')) j) x \gset
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/b.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st1', :'b_sha', :'b_len', 'pg:' || :'b_sha'),
  'CP602', 'a second, different original for the same story = conflict (one original per story)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''article'',''https://img.example.test/c.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'a_sha', :'a_len', 'pg:' || :'a_sha'),
  'CP602', 'same bytes already bound to another story = cross-story reuse refused');
select j->>'sha256' as s_sha, (j->>'bytes')::int as s_len from (select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(800, 600, 'img-s')) j) x \gset
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''search'',''https://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s_sha', :'s_len', 'pg:' || :'s_sha'),
  '23514', 'search source kind is refused (owner decision 2026-12-11: no search fallback)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''http://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s_sha', :'s_len', 'pg:' || :'s_sha'),
  'CP621', 'non-HTTPS source URL is refused (rights guard, before the CHECK)');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',pg_temp.png(800,600,''big'') || decode(repeat(''00'', 2000001), ''hex''))', :'ws', :'hub_a'),
  'CP604', 'original over the 2 000 000 byte cap is refused (actual bytes)');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',pg_temp.png(300,300,''small''))', :'ws', :'hub_a'),
  '23514', 'original below 400 px is refused (dimensions read from the bytes)');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',decode(repeat(''41'', 64), ''hex''))', :'ws', :'hub_a'),
  'CP604', 'bytes that are not PNG/JPEG/WebP are refused (MIME from magic bytes)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/png'',900,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s_sha', :'s_len', 'pg:' || :'s_sha'),
  'CP604', 'forged width (metadata != stored bytes) is refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s_sha', :'s_len', 'pg:' || :'s_sha'),
  'CP604', 'forged MIME (metadata != stored bytes) is refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', pg_temp.sha('no-blob'), :'s_len', 'pg:' || pg_temp.sha('no-blob')),
  'CP604', 'metadata without stored bytes is refused (no blob_ref-only assets)');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://img.example.test/s.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,%s,''blob://x'',''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s_sha', :'s_len'),
  'CP604', 'blob_ref must be pg:<sha256>');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',pg_temp.png(800,600,''img-t''))', :'ws', :'hub_b'),
  'CP601', 'HUB B is Off: no new image work');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',pg_temp.png(800,600,''img-t''))', :'ws', :'hub_b'),
  'CP601', 'wrong HUB for the workspace data is refused before touching data');
select j->>'sha256' as s2_sha, (j->>'bytes')::int as s2_len from (select public.store_image_blob(:'ws', :'hub_a', 'original', pg_temp.png(900, 700, 'img-s2')) j) x \gset
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''search'',''https://club.example.test/p'',now(),''{"licence":"CC-BY-4.0","pageVerified":true}'',''{"entities":["Gamma","Delta"],"dateDelta":0}'',%L,''image/png'',900,700,%s,%L,''ipl-1.0'')', :'ws', :'hub_a', :'st2', :'s2_sha', :'s2_len', 'pg:' || :'s2_sha'),
  '23514', 'search original is refused even with verified-rights-shaped evidence');
select public.record_story_image(:'ws', :'hub_a', :'st2', 'rss', 'https://img.example.test/s2.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}',
  :'s2_sha', 'image/png', 900, 700, :'s2_len', 'pg:' || :'s2_sha', 'ipl-1.0') as asset2 \gset
select pg_temp.check_mode(true, 'rss original (publisher feed) is stored');

-- B. derivatives ----------------------------------------------------------------------------------------------------------------
select j->>'sha256' as d1_sha, (j->>'bytes')::int as d1_len from (select public.store_image_blob(:'ws', :'hub_a', 'derivative', pg_temp.jpg(800, 600, 'd-tg')) j) x \gset
select public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'telegram_photo', pg_temp.sha('dk-tg'), :'d1_sha', 800, 600, :'d1_len', 'pg:' || :'d1_sha') as der1 \gset
select pg_temp.check_mode(public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'telegram_photo', pg_temp.sha('dk-tg'), :'d1_sha', 800, 600, :'d1_len', 'pg:' || :'d1_sha') = :'der1'::uuid,
  'same (asset, spec) + same bytes = shared/idempotent');
select j->>'sha256' as d2_sha, (j->>'bytes')::int as d2_len from (select public.store_image_blob(:'ws', :'hub_a', 'derivative', pg_temp.jpg(800, 600, 'other')) j) x \gset
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,%L,800,600,%s,%L)', :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('dk-tg'), :'d2_sha', :'d2_len', 'pg:' || :'d2_sha'),
  'CP602', 'same (asset, spec) with different bytes = conflict');
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,%L,800,600,%s,%L)', :'ws', :'hub_a', :'st2', :'asset1', pg_temp.sha('dk'), :'d2_sha', :'d2_len', 'pg:' || :'d2_sha'),
  'CP404', 'another story''s asset cannot take a derivative');
select pg_temp.denied(format('select public.record_image_derivative(%L,%L,%L,%L,''instagram'',%L,%L,800,600,%s,%L)', :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('dk'), :'d2_sha', :'d2_len', 'pg:' || :'d2_sha'),
  '23514', 'unknown spec key is refused');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''derivative'',pg_temp.jpg(800,600,''big'') || decode(repeat(''00'', 524288), ''hex''))', :'ws', :'hub_a'),
  'CP604', 'derivative over 512 KiB is refused (actual bytes)');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''derivative'',pg_temp.png(800,600,''notjpeg''))', :'ws', :'hub_a'),
  '23514', 'derivative must be JPEG (MIME from the bytes)');
select j->>'sha256' as d3_sha, (j->>'bytes')::int as d3_len from (select public.store_image_blob(:'ws', :'hub_a', 'derivative', pg_temp.jpg(800, 600, 'd-tg2')) j) x \gset
select public.record_image_derivative(:'ws', :'hub_a', :'st2', :'asset2', 'telegram_photo', pg_temp.sha('dk-tg2'), :'d3_sha', 800, 600, :'d3_len', 'pg:' || :'d3_sha');
select j->>'sha256' as d4_sha, (j->>'bytes')::int as d4_len from (select public.store_image_blob(:'ws', :'hub_a', 'derivative', pg_temp.jpg(800, 600, 'd-dc')) j) x \gset
select public.record_image_derivative(:'ws', :'hub_a', :'st1', :'asset1', 'discord_image', pg_temp.sha('dk-dc'), :'d4_sha', 800, 600, :'d4_len', 'pg:' || :'d4_sha');
select j->>'sha256' as z_sha from (select public.store_image_blob(:'ws', :'hub_a', 'derivative', pg_temp.jpg(640, 480, 'z')) j) x \gset
reset role;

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
select pg_temp.denied(format('insert into public.cv_image_derivatives (workspace_id, hub_id, story_id, asset_id, spec_key, derivation_key, parent_sha256, sha256, mime, width, height, bytes, blob_ref) select %L,%L,%L,%L,''facebook_post'',%L,%L,b.sha256,b.mime,b.width,b.height,b.bytes,''pg:'' || b.sha256 from public.cv_image_blobs b where b.sha256 = %L',
  :'ws', :'hub_a', :'st1', :'asset1', pg_temp.sha('k'), pg_temp.sha('wrong-parent'), :'z_sha'), '23503', 'derivative parent hash must equal the original''s hash');
select pg_temp.denied(format('update public.cv_image_blobs set kind = ''derivative'' where sha256 = %L', :'a_sha'), '42501', 'blobs are immutable');
set role authenticated;
select pg_temp.as_user(:'view_a');
select pg_temp.check_mode((select count(*) from public.cv_image_assets) = 2 and (select count(*) from public.cv_image_derivatives) = 3, 'HUB viewer reads assets and derivatives');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://i.example.test/z.jpg'',now(),''{}'',''{}'',%L,''image/jpeg'',800,600,1000,''b'',''p'')', :'ws', :'hub_a', :'st1', pg_temp.sha('zz')),
  '42501', 'API roles cannot call the engine-only RPC');
select pg_temp.denied('insert into public.cv_image_assets (workspace_id, hub_id, story_id) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid())', '42501', 'no direct write for authenticated');
select pg_temp.check_mode(octet_length(public.get_image_blob(:'ws', :'hub_a', :'a_sha')) = :'a_len'::int, 'HUB viewer reads the stored original bytes');
select pg_temp.denied(format('select public.get_image_blob(%L,%L,%L)', :'ws', :'hub_a', :'z_sha'), 'CP404', 'unreferenced blob is not readable');
select pg_temp.denied(format('select public.get_image_blob(%L,%L,%L)', :'ws', :'hub_b', :'a_sha'), 'CP404', 'bytes are not readable through another HUB');
select pg_temp.denied('select count(*) from public.cv_image_blobs', '42501', 'bytes table has no direct read for API roles');
select pg_temp.denied(format('select public.store_image_blob(%L,%L,''original'',pg_temp.png(800,600,''x''))', :'ws', :'hub_a'), '42501', 'API roles cannot store blobs');
select pg_temp.as_user(:'outsider');
select pg_temp.denied(format('select public.get_image_blob(%L,%L,%L)', :'ws', :'hub_a', :'a_sha'), 'CP404', 'outsider cannot read bytes');
select pg_temp.check_mode((select count(*) from public.cv_image_assets) = 0 and (select count(*) from public.cv_variant_asset_bindings) = 0, 'outsider sees nothing (RLS)');
reset role;
select pg_temp.check_mode(not has_table_privilege('anon', 'public.cv_image_assets', 'select') and not has_table_privilege('service_role', 'public.cv_image_derivatives', 'select'), 'anon/service_role have no table privileges');
-- E. atomic store + record (step 3d): bytes and row commit together; a predictable conflict leaves NO orphan blob -------------------
select count(*) as blobs0 from public.cv_image_blobs \gset
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub_a', 'img-story-3', 'event-v4', true, null, 'https://example.test/3', 'Eps thang Zeta', 's', pg_temp.sha('s3')) as st3 \gset
select cp06_test.pin_rights(:'ws', :'hub_a', :'st3', 1);
select (j->>'asset_id') as asset3, j->>'sha256' as e_sha from (select public.store_and_record_story_image(:'ws', :'hub_a', :'st3', 'rss', 'https://img.example.test/e.png', now(), '{"basis":"publisher_feed"}', '{}', pg_temp.png(800, 600, 'img-e'), 'ipl-1.0') j) x \gset
select pg_temp.check_mode(public.store_and_record_story_image(:'ws', :'hub_a', :'st3', 'rss', 'https://img.example.test/e.png', now(), '{}', '{}', pg_temp.png(800, 600, 'img-e'), 'ipl-1.0')->>'asset_id' = :'asset3', 'atomic original: replay = same asset id');
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''rss'',''https://img.example.test/f.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-f''),''ipl-1.0'')', :'ws', :'hub_a', :'st3'),
  'CP602', 'atomic original: a second, different original for the story = conflict');
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''rss'',''https://img.example.test/e.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-e''),''ipl-1.0'')', :'ws', :'hub_a', :'st2'),
  'CP602', 'atomic original: same bytes for another story = cross-story reuse refused');
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''rss'',''https://img.example.test/g.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-g''),''ipl-1.0'')', :'ws', :'hub_a', gen_random_uuid()),
  'CP404', 'atomic original: unknown story');
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''search'',''https://img.example.test/h.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-h''),''ipl-1.0'')', :'ws', :'hub_a', :'st1'),
  'CP602', 'atomic original: story with an original already refuses another source kind/bytes');
select (j->>'sha256') as ed_sha, j->>'derivative_id' as der3 from (select public.store_and_record_image_derivative(:'ws', :'hub_a', :'st3', :'asset3', 'telegram_photo', pg_temp.sha('dk-e'), pg_temp.jpg(800, 600, 'd-e')) j) x \gset
select pg_temp.check_mode(public.store_and_record_image_derivative(:'ws', :'hub_a', :'st3', :'asset3', 'telegram_photo', pg_temp.sha('dk-e'), pg_temp.jpg(800, 600, 'd-e'))->>'derivative_id' = :'der3', 'atomic derivative: replay = same derivative id (shared)');
select pg_temp.denied(format('select public.store_and_record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,pg_temp.jpg(800,600,''d-other''))', :'ws', :'hub_a', :'st3', :'asset3', pg_temp.sha('dk-e')),
  'CP602', 'atomic derivative: same (asset, spec) with different bytes = conflict');
select pg_temp.denied(format('select public.store_and_record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,pg_temp.jpg(800,600,''d-x''))', :'ws', :'hub_a', :'st2', :'asset3', pg_temp.sha('dk-x')),
  'CP404', 'atomic derivative: asset of another story is not found in this story scope');
select pg_temp.denied(format('select public.store_and_record_image_derivative(%L,%L,%L,%L,''facebook_post'',%L,pg_temp.png(800,600,''e''))', :'ws', :'hub_a', :'st3', :'asset3', pg_temp.sha('dk-e2')),
  '23514', 'atomic derivative: a non-JPEG derivative is refused');
select pg_temp.denied(format('select public.store_and_record_image_derivative(%L,%L,%L,%L,''facebook_post'',%L,pg_temp.png(800,600,''img-e''))', :'ws', :'hub_a', :'st3', :'asset3', pg_temp.sha('dk-e3')),
  'CP602', 'atomic derivative: bytes identical to the original are refused (blob kind conflict)');
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''rss'',''https://img.example.test/e.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-e''),''ipl-1.0'')', :'ws', :'hub_b', :'st3'),
  'CP601', 'atomic original: HUB Off / wrong HUB refused');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_image_blobs) = :'blobs0'::int + 2, 'only the two successful atomic calls created blobs (original + derivative); every refused call left no orphan blob');
set role authenticated;
select pg_temp.denied(format('select public.store_and_record_story_image(%L,%L,%L,''rss'',''https://img.example.test/e.png'',now(),''{}'',''{}'',pg_temp.png(800,600,''img-e''),''ipl-1.0'')', :'ws', :'hub_a', :'st3'), '42501', 'API roles cannot call the atomic original RPC');
select pg_temp.denied(format('select public.store_and_record_image_derivative(%L,%L,%L,%L,''telegram_photo'',%L,pg_temp.jpg(800,600,''d-e''))', :'ws', :'hub_a', :'st3', :'asset3', pg_temp.sha('dk-e')), '42501', 'API roles cannot call the atomic derivative RPC');
reset role;
select pg_temp.check_mode(not has_function_privilege('service_role', 'public.store_and_record_story_image(uuid,uuid,uuid,text,text,timestamptz,jsonb,jsonb,bytea,text)', 'execute')
  and not has_function_privilege('anon', 'public.store_and_record_image_derivative(uuid,uuid,uuid,uuid,text,text,bytea)', 'execute'), 'service_role/anon cannot execute the atomic RPCs');
