\set ON_ERROR_STOP on
-- CP07 phase 1 (prefix c07): queue schema, RLS, Off switch, D-3 registries, state-edge guards, CP08 DENY stubs. Fixture reuses the real CP06 pipeline (as 99q). Disposable database only.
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
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
-- one engine-validated item: a body segment linked to `claim`, with a qc verdict
create function pg_temp.item(oid text, claim text, txt text default 'Gamma thắng Delta 1-0 ở vòng này.', qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', txt, 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', case when qc_outcome = 'qc_fail' then 'fail' else 'pass' end, 'reason_code', null))))
$$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
\set tok 'c0000000-0000-0000-0000-0000000c7aa1'
\set fact 'f_3333333333333333'
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;
insert into auth.users (id, email) select u::uuid, 'c7a-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'viewer', 3)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP06 regression WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'viewer', 'member');
set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C07 Hub', 'c7a-hub') as hub \gset
select public.grant_hub_member(:'ws', :'hub', :'mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub', :'viewer', 'viewer');
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel(:'ws', :'hub', 'telegram', 'W1', '-1006300000001');
select public.create_channel(:'ws', :'hub', 'telegram', 'W2', '-1006300000002');
select public.store_channel_credential(:'ws', :'hub', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hub';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hub';
select array_agg(id order by name)::text as arr from public.social_channels where hub_id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha('kw'), 'language', 'vi'))::text as pl from public.social_channels where hub_id = :'hub' \gset
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub', true); reset role;
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', 'key-c07-story-1', 'event-v4', true, null, 'https://example.test/w', 'Gamma thang Delta 1-0', 'Tin ngan.', pg_temp.sha('w1')) as story \gset
select cp06_test.pin_rights(:'ws', :'hub', :'story', 1);
select cp06_test.add_story_facts(:'ws', :'hub', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cw'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', '1-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta 1-0'))))));
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hub', :'story', :'arr'::uuid[], :'pv', :'ph', 'qc-1', 'req-key-c071') as sel \gset
reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub', 20000, 90); reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub', :'sel', :'pl'::jsonb, 'initial', 1);
reset role;
select id as b0 from public.cv_generation_batches where selection_id = :'sel' and chunk = 0 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hub', :'b0', pg_temp.sha('rw'), 1000, 100, 1000) ->> 'result') = 'reserved', 'batch reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hub', :'b0', :'tok'), 'batch claimed');
reset role;
select output_id as o1 from public.cv_batch_channels where batch_id = :'b0' and channel_id = :'ch1' \gset
select output_id as o2 from public.cv_batch_channels where batch_id = :'b0' and channel_id = :'ch2' \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o1', :'fact', 'Gamma thắng Delta 1-0 trong trận đấu tối qua.'), pg_temp.item(:'o2', :'fact', 'Tối qua Gamma đã hạ Delta với tỷ số 1-0.')))::text as res \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hub', :'b0', :'tok', 1500, pg_temp.sha('resp-w'), :'res'::jsonb) ->> 'revisions') = '2', 'two text-passing revisions via the real settlement RPC');
select (j ->> 'asset_id') as asset1 from (select public.store_and_record_story_image(:'ws', :'hub', :'story', 'rss', 'https://img.example.test/w1.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-w1'), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hub', :'story', :'asset1', 'telegram_photo', pg_temp.sha('dk-w1'), pg_temp.jpg(800, 600, 'd-w1'));
reset role;
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hub', :'var1', 1, :'asset1', 'telegram_photo');
select public.bind_variant_asset(:'ws', :'hub', :'var2', 1, :'asset1', 'telegram_photo');
reset role;
-- ---------------------------------------------------------------------------
-- CP07 fixtures: second HUB, extra principals, helpers
-- ---------------------------------------------------------------------------
create function pg_temp.denied_in(stmt text, expected text[], message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if not (sqlstate = any (expected)) then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.ik(w text, h text, s text, c text, e integer) returns text language sql as $$
  select encode(sha256(convert_to(w || '|' || h || '|' || s || '|' || c || '|' || e::text, 'UTF8')), 'hex') $$;
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set gw '00000000-0000-0000-0000-0000000c7a12'
\set nw '00000000-0000-0000-0000-0000000c7a13'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
insert into auth.users (id, email) select u::uuid, 'c7a-w' || n || '@example.test' from (values (:'dw', 1), (:'gw', 2), (:'nw', 3), (:'stranger', 4)) v(u, n);
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'dw', 'member'), (:'ws', :'gw', 'member'), (:'ws', :'nw', 'member');
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C07 Hub B', 'c7a-hub-b') as hubb \gset
reset role;
select workspace_id as snap_ws, snapshot_id as snap1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snap2 from public.cv_variant_revisions where variant_id = :'var2' and revision = 1 \gset
select pg_temp.check_mode(:'snap1' <> :'snap2', 'fixture: one snapshot per channel');

-- A. Off by default, Owner-only, audited, independent of CP06 ---------------------------------------------------------------------------------
select pg_temp.denied('select contentpilot_private.pq_assert_enabled(''' || :'ws' || ''',''' || :'hub' || ''')', 'CP701', 'A1 absent row = Off (feature_disabled)');
select pg_temp.check_mode((select enabled from contentpilot_private.cp06_hub_settings where (workspace_id, hub_id) = (:'ws', :'hub')), 'A2 fixture: CP06 is On while CP07 stays Off (independent switches)');
set role authenticated; select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.set_pq_hub_enabled(%L,%L,true)', :'ws', :'hub'), '42501', 'A3 HUB manager cannot flip the CP07 switch');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.set_pq_hub_enabled(%L,%L,true)', :'ws', :'hub'), '42501', 'A4 non-member cannot flip the CP07 switch');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.set_pq_hub_enabled(%L,%L,true)', :'ws', '00000000-0000-0000-0000-00000000dead'), 'CP404', 'A5 Owner on an unknown HUB: not found');
select pg_temp.check_mode(public.set_pq_hub_enabled(:'ws', :'hub', true) is true, 'A6 Owner enables');
reset role;
select pg_temp.check_mode((select enabled from contentpilot_private.pq_hub_settings where (workspace_id, hub_id) = (:'ws', :'hub')), 'A7 switch stored');
select contentpilot_private.pq_assert_enabled(:'ws', :'hub');
select pg_temp.denied('select contentpilot_private.pq_assert_enabled(''' || :'ws' || ''',''' || :'hubb' || ''')', 'CP701', 'A8 per-HUB: HUB B still Off');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode(public.set_pq_hub_enabled(:'ws', :'hub', false) is false, 'A9 Owner disables (both directions)');
reset role;
select pg_temp.denied('select contentpilot_private.pq_assert_enabled(''' || :'ws' || ''',''' || :'hub' || ''')', 'CP701', 'A10 Off again => feature_disabled');
select pg_temp.check_mode((select count(*) = 2 from contentpilot_private.pq_audit_log where action = 'set_pq_hub_enabled'), 'A11 both flips audited');
select pg_temp.check_mode((select enabled from contentpilot_private.cp06_hub_settings where (workspace_id, hub_id) = (:'ws', :'hub')), 'A12 CP06 switch untouched by CP07 toggles');
select pg_temp.denied('update contentpilot_private.pq_audit_log set action = ''x''', '42501', 'A13 audit log is append-only');
select pg_temp.denied('delete from contentpilot_private.pq_audit_log', '42501', 'A14 audit log cannot be deleted');

-- B. CP08 hooks are DENY stubs, not callable by API roles -------------------------------------------------------------------------------------
select pg_temp.check_mode(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed', 'B1 send authorization stub denies');
select pg_temp.check_mode(contentpilot_private.pq_release_authorization(gen_random_uuid()) = 'deny:cp08_not_installed', 'B2 release authorization stub denies');
select pg_temp.check_mode((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace, unnest(array['anon', 'authenticated', 'service_role']) r
  where n.nspname = 'contentpilot_private' and (p.proname like 'pq\_%' or p.proname like 'can_run_%worker') and p.proname <> 'can_run_news' and has_function_privilege(r, p.oid, 'execute')),
  'B3 no API role can execute any private pq_* / can_run_*_worker function');
select pg_temp.check_mode((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like '%pq\_%' and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute')
    or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0))),
  'B4 public pq RPCs: no PUBLIC/anon/service_role execute');
select pg_temp.check_mode((select array_agg(p.proname::text order by p.proname) = array['pq_begin_generation', 'pq_begin_send', 'pq_cancel', 'pq_claim_deliveries', 'pq_claim_generation', 'pq_enqueue_delivery', 'pq_enqueue_generation', 'pq_expire_generation', 'pq_expire_leases', 'pq_finish_delivery', 'pq_finish_generation', 'pq_heartbeat', 'pq_reconcile_delivery', 'pq_requeue_dead', 'pq_retention_cleanup', 'pq_supersede_revision', 'pq_sweep_needs_manual', 'set_pq_hub_enabled'] from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like '%pq\_%' and p.proname not in ('pq_release', 'pq_abort_before_call') /* CP08 phases 2, 5 */ and has_function_privilege('authenticated', p.oid, 'execute')), 'B5 authenticated may execute exactly the CP07 RPC set (phase 2: delivery + generation worker RPCs, pq_cancel, set_pq_hub_enabled)');
select pg_temp.check_mode((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'contentpilot_private') and p.proname like '%pq\_%' and pg_get_functiondef(p.oid) ~* 'service_role'), 'B6 no pq function body mentions service_role');

-- C. D-3 dedicated principals ------------------------------------------------------------------------------------------------------------------
insert into contentpilot_private.pq_delivery_workers (workspace_id, user_id) values (:'ws', :'dw');
insert into contentpilot_private.pq_generation_workers (workspace_id, user_id) values (:'ws', :'gw');
select pg_temp.denied(format('insert into contentpilot_private.pq_generation_workers (workspace_id, user_id) values (%L,%L)', :'ws', :'dw'), 'CP705', 'C1 a delivery worker cannot also be registered as a generation worker');
select pg_temp.denied(format('update contentpilot_private.pq_generation_workers set user_id = %L', :'dw'), 'CP705', 'C2 re-pointing a registry to another worker principal is refused');
insert into contentpilot_private.sports_news_workers (workspace_id, user_id) values (:'ws', :'nw') on conflict do nothing;
select pg_temp.denied(format('insert into contentpilot_private.pq_delivery_workers (workspace_id, user_id) values (%L,%L)', '00000000-0000-0000-0000-00000000dead', :'nw'), 'CP705', 'C4 the FN12 news worker cannot be a CP07 worker');
select pg_temp.as_user(:'dw');
select pg_temp.check_mode(contentpilot_private.can_run_delivery_worker(:'ws') and not contentpilot_private.can_run_generation_worker(:'ws') and not contentpilot_private.can_run_news(:'ws'), 'C5 delivery worker: delivery only');
select pg_temp.as_user(:'gw');
select pg_temp.check_mode(contentpilot_private.can_run_generation_worker(:'ws') and not contentpilot_private.can_run_delivery_worker(:'ws') and not contentpilot_private.can_run_news(:'ws'), 'C6 generation worker: generation only');
select pg_temp.as_user(:'nw');
select pg_temp.check_mode(contentpilot_private.can_run_news(:'ws') and not contentpilot_private.can_run_delivery_worker(:'ws') and not contentpilot_private.can_run_generation_worker(:'ws'), 'C7 news worker (FN12): neither CP07 power');
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode(not contentpilot_private.can_run_delivery_worker(:'ws') and not contentpilot_private.can_run_generation_worker(:'ws'), 'C8 an ordinary manager has no worker power');
select pg_temp.as_user(:'stranger');
select pg_temp.check_mode(not contentpilot_private.can_run_delivery_worker(:'ws'), 'C9 an unregistered non-member has none');
-- fail-closed if the delivery worker principal is later added to the FN12 registry (that table has no CP07 guard; one row per workspace, so swap the row)
delete from contentpilot_private.sports_news_workers where workspace_id = :'ws';
insert into contentpilot_private.sports_news_workers (workspace_id, user_id) values (:'ws', :'dw');
select pg_temp.as_user(:'dw');
select pg_temp.check_mode(not contentpilot_private.can_run_delivery_worker(:'ws'), 'C10 a principal that is also an FN12 news worker loses delivery power (fail-closed)');
delete from contentpilot_private.sports_news_workers where workspace_id = :'ws';
select pg_temp.check_mode(contentpilot_private.can_run_delivery_worker(:'ws'), 'C11 power returns once the overlap is removed');
-- D-3 grants: no API role reaches the registries or the lease secrets
select pg_temp.as_user(:'owner');
set role authenticated;
select pg_temp.denied('select * from contentpilot_private.pq_delivery_workers', '42501', 'C12 authenticated cannot read the worker registry');
select pg_temp.denied('select lease_token from contentpilot_private.pq_leases', '42501', 'C13 authenticated cannot read lease tokens');
select pg_temp.denied('select * from contentpilot_private.pq_dedup_tombstones', '42501', 'C14 authenticated cannot read tombstones');
select pg_temp.denied('select * from contentpilot_private.pq_hub_settings', '42501', 'C15 authenticated cannot read the Off switch table');
select pg_temp.denied(format('select contentpilot_private.can_run_delivery_worker(%L)', :'ws'), '42501', 'C16 authenticated cannot call the worker gate directly');
reset role;
select pg_temp.check_mode((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace, unnest(array['anon', 'authenticated', 'service_role']) r
  where n.nspname = 'contentpilot_private' and c.relname like 'pq\_%' and c.relkind = 'r' and has_table_privilege(r, c.oid, 'select, insert, update, delete, truncate, references, trigger')),
  'C17 no API role has any privilege on a private pq table');
select pg_temp.check_mode((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace, unnest(array['anon', 'service_role']) r
  where n.nspname = 'public' and c.relname like 'pq\_%' and c.relkind = 'r' and has_table_privilege(r, c.oid, 'select, insert, update, delete, truncate, references, trigger')),
  'C18 anon/service_role have no privilege on public pq tables');
select pg_temp.check_mode((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relname like 'pq\_%' and c.relkind = 'r' and has_table_privilege('authenticated', c.oid, 'insert, update, delete, truncate')),
  'C19 authenticated has no write privilege on public pq tables');
select pg_temp.check_mode((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'contentpilot_private') and c.relname like 'pq\_%' and c.relkind = 'r' and not c.relrowsecurity), 'C20 RLS enabled on every pq table');

-- D. Configuration hard caps ---------------------------------------------------------------------------------------------------------------------
reset role;
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'claim_batch', 6), (:'ws', 'lease_sending_s', 300), (:'ws', 'provider_429_rejects_telegram', 0);
select pg_temp.check_mode((select count(*) = 3 from contentpilot_private.pq_config), 'D1 values at or below the hard cap are accepted');
select pg_temp.denied(format('insert into contentpilot_private.pq_config values (%L, ''claim_batch_x'', 1)', :'ws'), 'CP706', 'D2 unknown key refused');
select pg_temp.denied(format('update contentpilot_private.pq_config set value = 11 where key = ''claim_batch'''), 'CP706', 'D3 claim_batch above its hard cap (10) refused');
select pg_temp.denied(format('update contentpilot_private.pq_config set value = 301 where key = ''lease_sending_s'''), 'CP706', 'D4 lease_sending_s above its hard cap (300) refused');
select pg_temp.denied(format('update contentpilot_private.pq_config set value = 0 where key = ''claim_batch'''), 'CP706', 'D5 zero refused for a positive parameter');
select pg_temp.denied(format('update contentpilot_private.pq_config set value = 2 where key = ''provider_429_rejects_telegram'''), 'CP706', 'D6 provider_429_rejects is a 0/1 flag');

-- E. Deliveries: held-only start, composite FKs, stable idempotency, state edges ------------------------------------------------------------------
create function pg_temp.mk(s text, c text, v text, e integer, snap text, rev integer default 1, spec text default 'telegram_photo', st text default 'held') returns text language plpgsql as $$
begin
  execute format('insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, state, idempotency_key)
    values (%L,%L,%L,%L,''telegram'',%L,%s,%s,%L,%L,%L,1,%L,%L)', 'c7a00000-0000-0000-0000-000000000001', current_setting('c07.hub'), s, c, v, e, rev, snap, current_setting('c07.asset'), spec, st,
    pg_temp.ik('c7a00000-0000-0000-0000-000000000001', current_setting('c07.hub'), s, c, e));
  return 'ok';
end $$;
select set_config('c07.hub', :'hub', false), set_config('c07.asset', :'asset1', false);
select pg_temp.check_mode(pg_temp.mk(:'story', :'ch1', :'var1', 0, :'snap1') = 'ok', 'E1 delivery inserted held for a real variant revision + derivative + snapshot');
select id as d1 from public.pq_deliveries where variant_id = :'var1' and repost_epoch = 0 \gset
select pg_temp.check_mode((select (state, attempt_count, external_post_id, completed_at) is not distinct from ('held', 0, null, null) from public.pq_deliveries where id = :'d1'), 'E2 stored as held / 0 attempts');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,0,%L)', :'story', :'ch1', :'var1', :'snap1'), '23505', 'E3 same logical key (ws,hub,story,channel,epoch) twice: unique (AC10 dedup)');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,1,%L,1,''telegram_photo'',''queued'')', :'story', :'ch1', :'var1', :'snap1'), 'CP703', 'E4 a delivery can only start held');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,2,%L,9)', :'story', :'ch1', :'var1', :'snap1'), '23503', 'E5 unknown revision refused (FK to cv_variant_revisions)');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,2,%L)', :'story', :'ch1', :'var2', :'snap1'), '23503', 'E6 variant of another channel refused (owner-key FK)');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,2,%L)', :'story', :'ch1', :'var1', :'snap2'), '23503', 'E7 snapshot of another channel refused');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,2,%L,1,''discord_image'')', :'story', :'ch1', :'var1', :'snap1'), '23503', 'E8 derivative that does not exist (other spec) refused');
select pg_temp.denied(format('select pg_temp.mk(%L,%L,%L,2,%L)', '00000000-0000-0000-0000-0000000000f1', :'ch1', :'var1', :'snap1'), '23503', 'E9 variant bound to another story refused');
select pg_temp.denied(format($q$update public.pq_deliveries set idempotency_key = %L where id = %L$q$, repeat('a', 64), :'d1'), '42501', 'E10 idempotency key immutable');
select pg_temp.denied(format($q$insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (%L,%L,%L,%L,'telegram',%L,5,1,%L,%L,'telegram_photo',1,%L)$q$, :'ws', :'hub', :'story', :'ch1', :'var1', :'snap1', :'asset1', repeat('b', 64)), '23514', 'E11 idempotency key must be sha256 of the logical key (no revision inside)');
-- idempotency independent of revision: the key we stored equals the key for the same logical key whatever the revision
select pg_temp.check_mode((select idempotency_key = pg_temp.ik(:'ws', :'hub', :'story', :'ch1', 0) from public.pq_deliveries where id = :'d1'), 'E12 idempotency key = sha256(ws|hub|story|channel|epoch)');
select pg_temp.denied(format($q$update public.pq_deliveries set story_id = %L where id = %L$q$, '00000000-0000-0000-0000-0000000000f1', :'d1'), '42501', 'E13 identity columns immutable');
select pg_temp.denied(format($q$update public.pq_deliveries set repost_epoch = 3 where id = %L$q$, :'d1'), '42501', 'E14 repost_epoch is not editable here');
-- edges
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'sent', external_post_id = 'x', completed_at = now() where id = %L$q$, :'d1'), 'CP703', 'E15 held -> sent not an edge');
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'leased' where id = %L$q$, :'d1'), 'CP703', 'E16 held -> leased not an edge (release first)');
update public.pq_deliveries set state = 'queued' where id = :'d1';
update public.pq_deliveries set state = 'leased' where id = :'d1';
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'sent' where id = %L$q$, :'d1'), 'CP703', 'E17 leased -> sent not an edge (begin_send first)');
update public.pq_deliveries set state = 'sending', attempt_count = 1 where id = :'d1';
select pg_temp.denied(format($q$update public.pq_deliveries set attempt_count = 0 where id = %L$q$, :'d1'), '42501', 'E18 attempt_count cannot decrease');
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'cancelled', completed_at = now() where id = %L$q$, :'d1'), 'CP703', 'E19 sending -> cancelled not an edge (cancel only before sending)');
select pg_temp.denied(format($q$update public.pq_deliveries set external_post_id = 'p1' where id = %L$q$, :'d1'), '23514', 'E20 external_post_id only with sent/reconciled_sent');
update public.pq_deliveries set state = 'outcome_unknown' where id = :'d1';
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'dead' where id = %L$q$, :'d1'), 'CP703', 'E21 outcome_unknown -> dead not an edge');
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'cancelled', completed_at = now() where id = %L$q$, :'d1'), 'CP703', 'E22 outcome_unknown -> cancelled not an edge');
update public.pq_deliveries set state = 'needs_manual' where id = :'d1';
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'dead' where id = %L$q$, :'d1'), 'CP703', 'E23 needs_manual -> dead not an edge');
update public.pq_deliveries set state = 'reconciled_sent', external_post_id = 'post-1', completed_at = now() where id = :'d1';
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'queued', completed_at = null where id = %L$q$, :'d1'), 'CP703', 'E24 reconciled_sent is terminal: no way back to queued');
select pg_temp.denied(format($q$update public.pq_deliveries set state = 'held', completed_at = null where id = %L$q$, :'d1'), 'CP703', 'E25 terminal: no way back to held');
select pg_temp.denied(format($q$update public.pq_deliveries set completed_at = null where id = %L$q$, :'d1'), '23514', 'E26 completed_at <=> terminal state');
-- second row for pure edge checks
select pg_temp.check_mode(pg_temp.mk(:'story', :'ch2', :'var2', 0, :'snap2') = 'ok', 'E27 second channel delivery held');
select id as d2 from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0 \gset
update public.pq_deliveries set state = 'queued' where id = :'d2';
update public.pq_deliveries set state = 'held', held_reason = 'h1_stale' where id = :'d2';
select pg_temp.check_mode((select state = 'held' and held_reason = 'h1_stale' from public.pq_deliveries where id = :'d2'), 'E28 queued -> held (h1_stale) allowed');
select pg_temp.denied(format($q$update public.pq_deliveries set held_reason = 'Bad Reason!' where id = %L$q$, :'d2'), '23514', 'E29 held_reason is an internal code only');
select pg_temp.check_mode(contentpilot_private.pq_delivery_edge_ok('sending', 'queued') and not contentpilot_private.pq_delivery_edge_ok('sent', 'queued')
  and not contentpilot_private.pq_delivery_edge_ok('reconciled_sent', 'queued') and not contentpilot_private.pq_delivery_edge_ok('cancelled', 'queued')
  and not contentpilot_private.pq_delivery_edge_ok('held', 'sending') and not contentpilot_private.pq_delivery_edge_ok('held', 'sent'), 'E30 edge table spot checks (held->reconciled_sent is added by CP08 phase 5, asserted in 99zg)');

-- F. RLS visibility -------------------------------------------------------------------------------------------------------------------------------
reset role; set role authenticated; select pg_temp.as_user(:'viewer');
select pg_temp.check_mode((select count(*) = 2 from public.pq_deliveries), 'F1 HUB viewer reads the HUB deliveries');
select pg_temp.denied('select idempotency_key from public.pq_deliveries', '42501', 'F2 idempotency key column not readable');
select pg_temp.denied('insert into public.pq_deliveries (id) values (gen_random_uuid())', '42501', 'F3 no API insert');
select pg_temp.denied('update public.pq_deliveries set state = ''queued''', '42501', 'F4 no API update');
select pg_temp.denied('delete from public.pq_deliveries', '42501', 'F5 no API delete');
select pg_temp.as_user(:'dw');
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries) and (select count(*) = 0 from public.pq_delivery_attempts), 'F6 workspace member without a HUB grant sees nothing (RLS)');
reset role; set role anon;
select pg_temp.denied('select count(*) from public.pq_deliveries', '42501', 'F7 anon has no access');
reset role;

-- G. Attempts, fences, leases ---------------------------------------------------------------------------------------------------------------------
select pg_temp.denied(format($q$insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (%L,%L,%L,1,%L,1)$q$, :'ws', :'hub', :'d1', :'var2'), 'CP703', 'G1 attempt must carry the delivery''s variant');
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (:'ws', :'hub', :'d1', 1, :'var1', 1);
select pg_temp.denied(format($q$insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (%L,%L,%L,1,%L,1)$q$, :'ws', :'hub', :'d1', :'var1'), '23505', 'G2 attempt_no unique per delivery');
select pg_temp.denied_in(format($q$insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (%L,%L,%L,2,%L,1)$q$, :'ws', :'hubb', :'d1', :'var1'), array['23503', 'CP703'], 'G3 attempt with a different HUB than its delivery refused (composite FK)');
select pg_temp.denied(format($q$update public.pq_delivery_attempts set outcome = 'sent', external_post_id = 'x', error_code = 'Bad Code' where delivery_id = %L$q$, :'d1'), '23514', 'G4 error_code is an internal code only (no provider text)');
select pg_temp.denied(format($q$update public.pq_delivery_attempts set outcome = 'unknown', external_post_id = 'x' where delivery_id = %L$q$, :'d1'), '23514', 'G5 external id only for sent/late_report');
update public.pq_delivery_attempts set ended_at = now(), outcome = 'late_report', external_post_id = 'post-1' where delivery_id = :'d1';
select pg_temp.denied(format($q$update public.pq_delivery_attempts set outcome = 'rejected' where delivery_id = %L$q$, :'d1'), '42501', 'G6 a settled attempt is frozen');
select pg_temp.denied(format($q$update public.pq_delivery_attempts set revision = 2 where delivery_id = %L$q$, :'d1'), '42501', 'G7 attempt identity immutable');
insert into contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash) values (:'d1', 1, 3, pg_temp.sha('token-not-real'));
select pg_temp.denied(format($q$update contentpilot_private.pq_attempt_fences set fence = 4 where delivery_id = %L$q$, :'d1'), '42501', 'G8 attempt fences are write-once');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_attempt_fences values (%L, 1, 0, %L)$q$, :'d1', pg_temp.sha('x')), '23514', 'G9 fence >= 1');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_attempt_fences values (%L, 7, 1, %L)$q$, :'d1', pg_temp.sha('x')), '23503', 'G10 fence rows need an attempt');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_attempt_fences values (%L, 1, 1, 'plain-token')$q$, :'d1'), '23514', 'G11 only a hash of the lease token is stored');
insert into contentpilot_private.pq_leases (delivery_id, fence) values (:'d2', 3);
update contentpilot_private.pq_leases set fence = 4, lease_token = gen_random_uuid(), worker_id = :'dw', lease_expires_at = now() + interval '30 seconds' where delivery_id = :'d2';
select pg_temp.denied(format($q$update contentpilot_private.pq_leases set fence = 3 where delivery_id = %L$q$, :'d2'), '42501', 'G12 the fence never decreases');
select pg_temp.denied(format($q$update contentpilot_private.pq_leases set lease_token = null where delivery_id = %L$q$, :'d2'), '23514', 'G13 lease token/worker/expiry are set or cleared together');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_leases (delivery_id) values (%L)$q$, :'d2'), '23505', 'G14 one lease row per delivery');
select pg_temp.denied('insert into contentpilot_private.pq_leases (fence) values (1)', '23514', 'G15 a lease belongs to exactly one job');
-- restrict FKs into CP06 (N-14)
select pg_temp.denied_in(format($q$delete from public.cv_variant_revisions where variant_id = %L and revision = 1$q$, :'var1'), array['23503', '42501'], 'G16 a referenced variant revision cannot be deleted (restrict / immutable)');
select pg_temp.denied_in(format($q$delete from public.cv_variants where id = %L$q$, :'var1'), array['23503', '42501'], 'G17 a referenced variant cannot be deleted');
select pg_temp.denied('drop table public.cv_variant_revisions', '2BP01', 'G18 CP06 revisions cannot be dropped while CP07 depends on them (CP07 down first)');
select pg_temp.denied_in(format($q$delete from public.pq_deliveries where id = %L$q$, :'d1'), array['23503', '23001'], 'G19 a delivery with attempts cannot be deleted (restrict)');

-- H. Dead letters + generation jobs --------------------------------------------------------------------------------------------------------------
select pg_temp.denied(format($q$insert into public.pq_dead_letters (workspace_id, hub_id, reason_code) values (%L,%L,'x')$q$, :'ws', :'hub'), '23514', 'H1 a dead letter belongs to a delivery XOR a job');
select pg_temp.denied(format($q$insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state) values (%L,%L,%L,'rejected','{"lease_token":"x"}')$q$, :'ws', :'hub', :'d2'), '23514', 'H2 no secrets in the DLQ snapshot');
select pg_temp.denied(format($q$insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state) values (%L,%L,%L,'rejected',jsonb_build_object('pad', repeat('x', 3000)))$q$, :'ws', :'hub', :'d2'), '23514', 'H3 DLQ snapshot bounded to 2KB');
select pg_temp.denied(format($q$insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code) values (%L,%L,%L,'rejected')$q$, :'ws', :'hubb', :'d2'), '23503', 'H4 DLQ row must match its delivery HUB (composite FK)');
insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state) values (:'ws', :'hub', :'d2', 'rejected', '{"state":"dead"}');
select pg_temp.denied(format($q$update public.pq_dead_letters set reason_code = 'other' where delivery_id = %L$q$, :'d2'), '42501', 'H5 DLQ record is immutable apart from resolution');
update public.pq_dead_letters set resolved_by = :'owner', resolution = 'abandoned' where delivery_id = :'d2';
select pg_temp.denied_in(format($q$delete from public.pq_deliveries where id = %L$q$, :'d2'), array['23503', '23001'], 'H6 a delivery with a DLQ row cannot be deleted (restrict)');
select id as b0 from public.cv_generation_batches where selection_id = :'sel' and chunk = 0 \gset
insert into public.pq_generation_jobs (workspace_id, hub_id, selection_id, batch_id) values (:'ws', :'hub', :'sel', :'b0');
select id as j1 from public.pq_generation_jobs where batch_id = :'b0' \gset
select pg_temp.denied(format($q$insert into public.pq_generation_jobs (workspace_id, hub_id, selection_id, batch_id) values (%L,%L,%L,%L)$q$, :'ws', :'hub', :'sel', :'b0'), '23505', 'H7 one job per CP06 batch');
select pg_temp.denied(format($q$insert into public.pq_generation_jobs (workspace_id, hub_id, selection_id, batch_id) values (%L,%L,%L,%L)$q$, :'ws', :'hubb', :'sel', :'b0'), '23503', 'H8 job must match the batch HUB');
select pg_temp.denied(format($q$update public.pq_generation_jobs set state = 'running' where id = %L$q$, :'j1'), 'CP703', 'H9 queued -> running not an edge');
update public.pq_generation_jobs set state = 'leased' where id = :'j1';
update public.pq_generation_jobs set state = 'running', attempt_count = 1 where id = :'j1';
update public.pq_generation_jobs set state = 'outcome_unknown' where id = :'j1';
select pg_temp.denied(format($q$update public.pq_generation_jobs set state = 'queued' where id = %L$q$, :'j1'), 'CP703', 'H10 outcome_unknown -> queued refused (no blind LLM re-call)');
select pg_temp.denied(format($q$update public.pq_generation_jobs set state = 'running' where id = %L$q$, :'j1'), 'CP703', 'H11 outcome_unknown -> running refused');
select pg_temp.denied(format($q$update public.pq_generation_jobs set selection_id = gen_random_uuid() where id = %L$q$, :'j1'), '42501', 'H12 job identity immutable');
update public.pq_generation_jobs set state = 'succeeded', completed_at = now() where id = :'j1';
select pg_temp.check_mode((select state = 'succeeded' from public.pq_generation_jobs where id = :'j1'), 'H13 outcome_unknown exits only to succeeded/dead (settled via CP06 reconcile)');
select pg_temp.denied(format($q$update public.pq_generation_jobs set state = 'queued', completed_at = null where id = %L$q$, :'j1'), 'CP703', 'H14 succeeded is terminal');

-- I. Tombstones, buckets, fair state ------------------------------------------------------------------------------------------------------------
insert into contentpilot_private.pq_dedup_tombstones (workspace_id, hub_id, story_id, channel_id, repost_epoch, idempotency_key, external_post_id_hash)
  values (:'ws', :'hub', :'story', :'ch1', 0, pg_temp.ik(:'ws', :'hub', :'story', :'ch1', 0), pg_temp.sha('post-1'));
select pg_temp.denied(format($q$insert into contentpilot_private.pq_dedup_tombstones (workspace_id, hub_id, story_id, channel_id, repost_epoch, idempotency_key) values (%L,%L,%L,%L,0,%L)$q$, :'ws', :'hub', :'story', :'ch1', pg_temp.sha('zz')), '23505', 'I1 one tombstone per logical key');
select pg_temp.denied('update contentpilot_private.pq_dedup_tombstones set sent_at = now()', '42501', 'I2 tombstones cannot be updated');
select pg_temp.denied('delete from contentpilot_private.pq_dedup_tombstones', '42501', 'I3 tombstones cannot be deleted (no resend of the same epoch)');
select pg_temp.denied('truncate contentpilot_private.pq_dedup_tombstones', '42501', 'I4 tombstones cannot be truncated');
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) values (:'ws', 'channel', 'ch-1', 2, 2, 0.333);
select pg_temp.denied(format($q$insert into contentpilot_private.pq_rate_buckets values (%L, 'channel', 'ch-2', 5, 2, 1)$q$, :'ws'), '23514', 'I5 tokens cannot exceed capacity');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_rate_buckets values (%L, 'galaxy', 'x', 1, 2, 1)$q$, :'ws'), '23514', 'I6 scope kind is platform/bot/channel');
insert into contentpilot_private.pq_fair_state (workspace_id, hub_id) values (:'ws', :'hub');
select pg_temp.denied(format($q$insert into contentpilot_private.pq_fair_state (workspace_id, hub_id) values (%L, '00000000-0000-0000-0000-00000000dead')$q$, :'ws'), '23503', 'I7 fair state needs a real HUB');
insert into contentpilot_private.pq_channel_fair_state (workspace_id, hub_id, channel_id) select :'ws', hub_id, id from public.social_channels where hub_id = :'hub' limit 1;
select pg_temp.denied(format($q$insert into contentpilot_private.pq_channel_fair_state (workspace_id, hub_id, channel_id) values (%L, %L, '00000000-0000-0000-0000-00000000dead')$q$, :'ws', :'hub'), '23503', 'I7b channel clock needs a real channel of that HUB');
select pg_temp.check_mode((select relrowsecurity from pg_class where oid = 'contentpilot_private.pq_channel_fair_state'::regclass) and not has_table_privilege('authenticated', 'contentpilot_private.pq_channel_fair_state', 'select') and not has_table_privilege('anon', 'contentpilot_private.pq_channel_fair_state', 'select'), 'I7c channel clock: RLS on, no grants');
delete from contentpilot_private.pq_channel_fair_state where workspace_id = :'ws';
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries d where d.state in ('sent', 'reconciled_sent') and d.external_post_id is null), 'I8 sent rows always carry the external id');
\echo CP07 phase 1 schema tests passed
