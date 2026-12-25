-- CP10 Stage C fixture include (not auto-run; \ir from 99zl). Builds ONE hub + project + enabled Telegram channel + one active, QC-passed variant (revision 1)
-- through the REAL CP04/CP06 RPCs, then the real CP08 mode wiring. Needs: :ws :owner :mgr :worker :pv :ph :hn :hslug :tg :n :mode (auto|semi) and the pg_temp helpers of 99zl.
-- Outputs (\gset): hub proj ch var dest. Setup-only DML in here is exactly the list in the PR body (S1..S6).
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', :'hn', :'hslug') as hub \gset
select public.grant_hub_member(:'ws', :'hub', :'mgr', 'manager');
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset ' || :'hslug', true);
select public.create_channel(:'ws', :'hub', 'telegram', 'C10 ' || :'hslug', :'tg');
reset role;
select id as ch from public.social_channels where hub_id = :'hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
set role authenticated; select pg_temp.as_user(:'owner');
select public.store_channel_credential(:'ws', :'hub', :'ch', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40)));
-- real route RPC: selects the channel and derives channel.enabled (no guard bypass)
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'ch');
select public.set_cp06_hub_enabled(:'ws', :'hub', true);
reset role;
-- S1 (setup DML): CP06 generation config row for the c10 hub, exactly as 99u does
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub', 20000, 90); reset role;
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha('kw' || :'n'), 'language', 'vi'))::text as pl from public.social_channels where hub_id = :'hub' \gset
select format('f_%s', lpad(:'n', 16, '3')) as fact, format('c0000000-0000-0000-0000-0000000c10a%s', :'n') as tok, format('key-c10-story-%s', :'n') as skey, format('req-key-c10-%s', :'n') as sreq \gset
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', :'skey', 'event-v4', true, null, 'https://example.test/c10-' || :'n', 'Gamma thang Delta ' || :'n' || '-0', 'Tin ngan.', pg_temp.sha('w' || :'n')) as story \gset
select cp06_test.pin_rights(:'ws', :'hub', :'story', 1);
select cp06_test.add_story_facts(:'ws', :'hub', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cw' || :'n'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', :'n' || '-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 21, 'span_sha256', pg_temp.sha('Gamma thang Delta ' || :'n' || '-0'))))));
reset role;
-- the selection is requested by the OWNER so the approver (manager) is a different principal than the revision author
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_variant_selection(:'ws', :'hub', :'story', array[:'ch']::uuid[], :'pv', :'ph', 'qc-1', :'sreq') as sel \gset
reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hub', :'sel', :'pl'::jsonb, 'initial', 1);
reset role;
select id as b0 from public.cv_generation_batches where selection_id = :'sel' and chunk = 0 \gset
set role contentpilot_cp06_engine;
select pg_temp.ok((public.reserve_generation_budget(:'ws', :'hub', :'b0', pg_temp.sha('rw' || :'n'), 1000, 100, 1000) ->> 'result') = 'reserved', 'fixture ' || :'n' || ': batch reserved');
select pg_temp.ok(public.claim_batch_for_send(:'ws', :'hub', :'b0', :'tok'), 'fixture ' || :'n' || ': batch claimed');
reset role;
select output_id as o1 from public.cv_batch_channels where batch_id = :'b0' and channel_id = :'ch' \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'o1', :'fact', 'Gamma thắng Delta ' || :'n' || '-0 trong trận đấu tối qua.')))::text as res \gset
set role contentpilot_cp06_engine;
select pg_temp.ok((public.record_generation_result(:'ws', :'hub', :'b0', :'tok', 1500, pg_temp.sha('resp' || :'n'), :'res'::jsonb) ->> 'revisions') = '1', 'fixture ' || :'n' || ': one text-passing revision via the real settlement RPC');
select (j ->> 'asset_id') as asset1 from (select public.store_and_record_story_image(:'ws', :'hub', :'story', 'rss', 'https://img.example.test/c10-' || :'n' || '.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-c10-' || :'n'), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hub', :'story', :'asset1', 'telegram_photo', pg_temp.sha('dk' || :'n'), pg_temp.jpg(800, 600, 'd-c10-' || :'n'));
reset role;
select id as var from public.cv_variants where channel_id = :'ch' \gset
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hub', :'var', 1, :'asset1', 'telegram_photo');
reset role;
-- activate revision 1 through the real CP06 surface (same chain as 99m/99v): differentiation pass (writes the qc_pass outcome) by the engine, then the manager's CAS activation
select contentpilot_private.cv_diff_set_hash(:'sel') as dh \gset
select jsonb_build_array(jsonb_build_object('channel_id', :'ch', 'result', 'pass'))::text as dv \gset
set role contentpilot_cp06_engine;
select pg_temp.ok((public.record_differentiation_round(:'ws', :'hub', :'sel', 1, :'dh', :'dv'::jsonb) ->> 'passed') = '1', 'fixture ' || :'n' || ': differentiation pass recorded');
reset role;
select pointer_seq as sq from public.cv_variants where id = :'var' \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select public.activate_variant_revision(:'ws', :'hub', :'var', 1, :'sq');
reset role;
select pg_temp.ok((select count(*) = 1 from public.cv_variants where channel_id = :'ch') and (select active_revision = 1 from public.cv_variants where id = :'var'), 'fixture ' || :'n' || ': exactly one variant for the channel, active_revision = 1');
select pg_temp.ok(exists (select 1 from public.cv_variant_revisions where variant_id = :'var' and revision = 1) and exists (select 1 from public.cv_variant_asset_bindings where variant_id = :'var' and revision = 1), 'fixture ' || :'n' || ': revision 1 row and asset binding exist');
-- CP08 wiring through the real RPCs (owner: Hub/queue switch, project mode, channel Auto entry; manager: Semi config)
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', true);
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
-- S2/S3 (setup DML, c10 hub only, disposable CI cluster, NOT activation; precedent 99zf/99zg/99zh): send switch + hub not inert
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', true) on conflict do nothing;
update contentpilot_private.cp08_hub_settings set send_enabled = true where hub_id = :'hub';
update public.hubs set inert = false where id = :'hub';
-- S4 (setup DML): quota caps for the c10 hub = 1 (hub scope + telegram platform scope)
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 1 union all select :'ws'::uuid, :'hub'::uuid, 'platform', 'telegram', 1;
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_automation_mode(:'ws', :'proj', :'dest', :'mode', 1);
-- entering Auto is an Owner act (OD-1, 42501 for a manager); Semi is configured by the manager
select pg_temp.as_user(case when :'mode' = 'auto' then :'owner' else :'mgr' end);
select public.cp08_set_channel_automation(:'ch', null,
  case when :'mode' = 'auto'
    then '{"participates":true,"configured_mode":"auto","auto_persistent_opt_in":true,"window_start_min":0,"window_end_min":1440,"days_mask":127,"daily_quota":1}'::jsonb
    else '{"participates":true,"configured_mode":"semi","daily_quota":1}'::jsonb end);
reset role;
