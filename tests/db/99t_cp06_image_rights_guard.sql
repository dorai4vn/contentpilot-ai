\set ON_ERROR_STOP on
-- CP06 DB-side source-rights guard on image persistence/binding (record_story_image / store_and_record_story_image / bind_variant_asset / get_image_rights_status, prefix c0f).
-- Disposable database only. Direct engine image RPCs cannot bypass the pinned source reuse-rights policy.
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
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
-- store+record one original for a story from a URL (engine role)
create function pg_temp.img(ws text, hub text, story text, url text, seed text) returns text language sql as $$
  select (public.store_and_record_story_image(ws::uuid, hub::uuid, story::uuid, 'rss', url, now(), '{"basis":"publisher_feed"}'::jsonb, '{"basis":"feed_item"}'::jsonb, pg_temp.png(800, 600, seed), 'ipl-1.0')->>'asset_id') $$;
\set ws 'c0f00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c0f01'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
reset role;
insert into auth.users (id, email) values (:'owner', 'c0f-1@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 img rights WS', :'owner');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C0F Hub', 'c0f-hub') as hub \gset
select public.create_channel(:'ws', :'hub', 'telegram', 'TG', '-1007000009901') as tg \gset
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_content_profile_snapshot(:'ws', :'hub', :'tg', :'pv', :'ph') as snap \gset
select public.set_cp06_hub_enabled(:'ws', :'hub', true);
reset role; set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', 'rg-story-deny', 'event-v4', true, null, 'https://example.test/d', 'T', 's', pg_temp.sha('d')) as s_deny \gset
select cp06_test.create_canonical_story(:'ws', :'hub', 'rg-story-none', 'event-v4', true, null, 'https://example.test/n', 'T', 's', pg_temp.sha('n')) as s_none \gset
select cp06_test.create_canonical_story(:'ws', :'hub', 'rg-story-host', 'event-v4', true, null, 'https://example.test/h', 'T', 's', pg_temp.sha('h')) as s_host \gset
select cp06_test.create_canonical_story(:'ws', :'hub', 'rg-story-chg', 'event-v4', true, null, 'https://example.test/c', 'T', 's', pg_temp.sha('c')) as s_chg \gset
select cp06_test.pin_rights(:'ws', :'hub', :'s_deny', 1, false, 'allowed.example.test');
select cp06_test.pin_rights(:'ws', :'hub', :'s_host', 1, true, 'allowed.example.test');
select cp06_test.pin_rights(:'ws', :'hub', :'s_chg', 1, true, 'allowed.example.test');
-- A. persistence guard -------------------------------------------------------------------------------------------------------------
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_none', 'https://allowed.example.test/a.png', 'a1'), 'CP621', 'no rights pin: image persistence refused (public RSS alone is not permission)');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_deny', 'https://allowed.example.test/a.png', 'a2'), 'CP621', 'policy with reuse_authorized=false: image persistence refused');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'https://other.example.test/a.png', 'a3'), 'CP621', 'host outside the pinned policy refused');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'https://notallowed.example.test/a.png', 'a4'), 'CP621', 'suffix lookalike host (no dot boundary) refused');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'https://allowed.example.test.evil.test/a.png', 'a5'), 'CP621', 'allowed host as a prefix of another domain refused');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'https://user@allowed.example.test/a.png', 'a6'), 'CP621', 'userinfo URL refused');
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'http://allowed.example.test/a.png', 'a7'), 'CP621', 'non-HTTPS URL refused');
select pg_temp.denied(format('select public.record_story_image(%L,%L,%L,''rss'',''https://other.example.test/a.png'',now(),''{}'',''{}'',%L,''image/png'',800,600,1000,%L,''ipl-1.0'')', :'ws', :'hub', :'s_host', pg_temp.sha('x'), 'pg:' || pg_temp.sha('x')),
  'CP621', 'the direct record_story_image RPC is guarded too (no bypass of the atomic RPC)');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_image_assets where story_id in (:'s_none', :'s_deny', :'s_host')) = 0, 'refused persistence leaves no asset row');
select pg_temp.check_mode((select count(*) from public.cv_image_blobs b where b.workspace_id = :'ws'::uuid) = 0, 'refused persistence leaves no orphan blob (atomic store+record rolled back)');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_host', 'https://cdn.allowed.example.test/ok.png', 'ok0'), 'CP621', 'subdomain of a pinned host is NOT implicitly authorized (exact host match only)');
select pg_temp.img(:'ws', :'hub', :'s_host', 'https://allowed.example.test/ok.png', 'ok1') as asset_host \gset
select pg_temp.check_mode(pg_temp.img(:'ws', :'hub', :'s_host', 'https://allowed.example.test/ok.png', 'ok1') = :'asset_host', 'authorized exact host: persisted, exact replay idempotent');
-- B. changed policy / cached asset ---------------------------------------------------------------------------------------------------
select pg_temp.img(:'ws', :'hub', :'s_chg', 'https://allowed.example.test/chg.png', 'chg1') as asset_chg \gset
reset role;
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0f00000-0000-0000-0000-0000000000a1', :'ws', :'hub', :'s_chg', 'request-key-c0f-1', pg_temp.sha('sel'), :'pv', :'ph', 'qc-1');
insert into public.cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision) values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1', :'s_chg', 1);
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1', :'s_chg', :'tg', 'telegram', :'snap');
insert into public.cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform) values ('c0f00000-0000-0000-0000-0000000000b1', :'ws', :'hub', :'s_chg', :'tg', 'telegram');
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 1, :'s_chg', :'tg', 'c0f00000-0000-0000-0000-0000000000a1', :'snap', 'Noi dung', '[]', pg_temp.sha('Noi dung'), 'qc-1'),
       (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 2, :'s_chg', :'tg', 'c0f00000-0000-0000-0000-0000000000a1', :'snap', 'Noi dung 2', '[]', pg_temp.sha('Noi dung 2'), 'qc-1');
set role contentpilot_cp06_engine;
select public.store_and_record_image_derivative(:'ws', :'hub', :'s_chg', :'asset_chg', 'telegram_photo', pg_temp.sha('dk-c0f'), pg_temp.jpg(800, 600, 'd-c0f'));
-- authorized: binds; exact re-bind is idempotent
select public.bind_variant_asset(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 1, :'asset_chg', 'telegram_photo');
select public.bind_variant_asset(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 1, :'asset_chg', 'telegram_photo');
select pg_temp.check_mode((public.get_image_rights_status(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1')->>'authorized')::boolean, 'status: cached original authorized under the pinned policy');
-- the selection's pinned revision stays authorized even when a NEWER revision of the story is denied (exact source revision, not "latest story revision")
reset role; set role contentpilot_cp06_engine;
select cp06_test.append_source_revision(:'ws', :'hub', :'s_chg', 'https://example.test/c2', 'T2', 's2', pg_temp.sha('c2')) as rev2 \gset
select cp06_test.pin_rights(:'ws', :'hub', :'s_chg', :'rev2'::integer, false, 'allowed.example.test');
select public.bind_variant_asset(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 2, :'asset_chg', 'telegram_photo');
select pg_temp.check_mode((public.get_image_rights_status(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1')->>'authorized')::boolean, 'status: selection keeps its OWN pinned revision (newer denying revision does not retroactively change it)');
-- but a persist/replay for the story now sees the newest revision (denied): refused before the idempotent replay branch
select pg_temp.denied(format('select pg_temp.img(%L,%L,%L,%L,%L)', :'ws', :'hub', :'s_chg', 'https://allowed.example.test/chg.png', 'chg1'), 'CP621', 'exact replay under a now-denying latest policy is refused (no idempotent shortcut around rights)');
-- C. bind refuses when the selection's pinned revision is not authorizing (selection #2 pinned to the denying revision)
reset role;
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0f00000-0000-0000-0000-0000000000a2', :'ws', :'hub', :'s_chg', 'request-key-c0f-2', pg_temp.sha('sel2'), :'pv', :'ph', 'qc-1');
insert into public.cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision) values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', :'s_chg', :'rev2'::integer);
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', :'s_chg', :'tg', 'telegram', :'snap');
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 3, :'s_chg', :'tg', 'c0f00000-0000-0000-0000-0000000000a2', :'snap', 'Noi dung 3', '[]', pg_temp.sha('Noi dung 3'), 'qc-1');
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.bind_variant_asset(%L,%L,%L,3,%L,''telegram_photo'')', :'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', :'asset_chg'), 'CP621', 'bind of a cached asset under a denying pinned revision is refused');
select pg_temp.check_mode((public.get_image_rights_status(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2')->>'reason') = 'source_rights_denied', 'status reports the denial reason for that selection');
select pg_temp.check_mode((public.get_image_rights_status(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2')->>'authorized')::boolean is false, 'status: authorized=false');
-- a story with NO asset reports asset=false (nothing to re-verify)
reset role;
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0f00000-0000-0000-0000-0000000000a3', :'ws', :'hub', :'s_none', 'request-key-c0f-3', pg_temp.sha('sel3'), :'pv', :'ph', 'qc-1');
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.get_image_rights_status(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a3')->>'asset')::boolean is false, 'status: no cached asset => asset=false');
select pg_temp.denied(format('select public.get_image_rights_status(%L,%L,%L)', :'ws', :'hub', gen_random_uuid()), 'CP404', 'status: unknown selection');
-- D. Off / privileges
reset role;
select pg_temp.check_mode(not has_function_privilege('anon', 'public.get_image_rights_status(uuid,uuid,uuid)', 'execute') and not has_function_privilege('authenticated', 'public.get_image_rights_status(uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('service_role', 'public.get_image_rights_status(uuid,uuid,uuid)', 'execute') and has_function_privilege('contentpilot_cp06_engine', 'public.get_image_rights_status(uuid,uuid,uuid)', 'execute'), 'get_image_rights_status is engine-only');
select pg_temp.check_mode(not has_function_privilege('contentpilot_cp06_engine', 'contentpilot_private.cp06_image_rights_reason(uuid,uuid,uuid,integer,text)', 'execute')
  and not has_function_privilege('authenticated', 'contentpilot_private.cp06_assert_image_rights(uuid,uuid,uuid,integer,text)', 'execute'), 'the private helpers are not callable by the engine/API roles');
-- E. final gates: record_differentiation_round / activate_variant_revision re-verify the exact-revision binding against the pinned policy -------------------
-- Fixture (superuser): a binding that bind_variant_asset itself would now refuse (selection a2 is pinned to the denying revision) = policy drift after binding.
reset role;
insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 3, 'c0f00000-0000-0000-0000-0000000000a2', :'s_chg', :'asset_chg', 'telegram_photo');
select contentpilot_private.cv_add_outcome(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', :'tg', :'s_chg', 'qc_text_pass', null, 'c0f00000-0000-0000-0000-0000000000b1', 3);
select contentpilot_private.cv_diff_set_hash('c0f00000-0000-0000-0000-0000000000a2') as h2 \gset
set role contentpilot_cp06_engine;
select pg_temp.denied(format('select public.record_differentiation_round(%L,%L,%L,1,%L,%L::jsonb)', :'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', :'h2', format('[{"channel_id":"%s","result":"pass"}]', :'tg')),
  'CP621', 'a pass verdict over an image binding outside the pinned policy is refused (direct round RPC)');
reset role;
select pg_temp.check_mode((select count(*) from public.cv_differentiation_rounds where selection_id = 'c0f00000-0000-0000-0000-0000000000a2') = 0, 'refused round wrote nothing');
set role contentpilot_cp06_engine;
select public.record_differentiation_round(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', 1, :'h2', format('[{"channel_id":"%s","result":"fail"}]', :'tg')::jsonb) as r_fail \gset
select pg_temp.check_mode((:'r_fail'::jsonb ->> 'failed') = '1', 'a fail verdict is still recordable (rights only gate passes)');
-- activation: fabricate the state a pass would have produced (superuser), then the manager RPC must still refuse and leave the pointer alone
reset role;
select contentpilot_private.cv_add_outcome(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', :'tg', :'s_chg', 'qc_pass', null, 'c0f00000-0000-0000-0000-0000000000b1', 3);
insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', 2, :'h2', pg_temp.sha('fab'));
insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a2', 2, :'tg', :'s_chg', 'c0f00000-0000-0000-0000-0000000000b1', 3, 'pass');
select pointer_seq as seq_b1, coalesce(active_revision, 0) as act_b1 from public.cv_variants where id = 'c0f00000-0000-0000-0000-0000000000b1' \gset
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.activate_variant_revision(%L,%L,%L,3,%L)', :'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', :'seq_b1'), 'CP621', 'activation refused when the bound image is outside the pinned policy (direct manager RPC)');
reset role;
select pg_temp.check_mode((select (pointer_seq, coalesce(active_revision, 0)) = (:'seq_b1'::bigint, :'act_b1'::integer) from public.cv_variants where id = 'c0f00000-0000-0000-0000-0000000000b1'), 'refused activation left the active pointer untouched');
select pg_temp.check_mode(not has_function_privilege('authenticated', 'contentpilot_private.cp06_assert_binding_rights(uuid,uuid,uuid,integer)', 'execute')
  and not has_function_privilege('contentpilot_cp06_engine', 'contentpilot_private.cp06_assert_binding_rights(uuid,uuid,uuid,integer)', 'execute'), 'binding-rights helper is private');
-- activation under an authorizing binding still works (revision 1 of selection a1, pinned to the authorizing revision)
select contentpilot_private.cv_add_outcome(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1', :'tg', :'s_chg', 'qc_pass', null, 'c0f00000-0000-0000-0000-0000000000b1', 1);
select contentpilot_private.cv_diff_set_hash('c0f00000-0000-0000-0000-0000000000a1') as h1 \gset
insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1', 1, :'h1', pg_temp.sha('fab1'));
insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
values (:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000a1', 1, :'tg', :'s_chg', 'c0f00000-0000-0000-0000-0000000000b1', 1, 'pass');
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.check_mode(public.activate_variant_revision(:'ws', :'hub', 'c0f00000-0000-0000-0000-0000000000b1', 1, :'seq_b1') = :'seq_b1'::bigint + 1, 'activation with an authorized exact-revision binding still moves the pointer (CAS)');
