-- per-channel CP06 chain (story -> selection -> one passing revision -> asset -> activation), real RPCs only. Needs :ws :owner :mgr :hub :proj :ch :n :pv :ph :mode.
select jsonb_agg(jsonb_build_object('channel_id', id, 'compat_key', pg_temp.sha('kw' || :'n'), 'language', 'vi'))::text as pl from public.social_channels where id = :'ch' \gset
select format('f_%s', lpad(:'n', 16, '3')) as fact, 'c0000000-0000-0000-0000-000000c1' || lpad(to_hex(:'n'::int), 4, '0') as tok, format('key-c10-story-%s', :'n') as skey, format('req-key-c10-%s', :'n') as sreq \gset
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hub', :'skey', 'event-v4', true, null, 'https://example.test/c10-' || :'n', 'Gamma thang Delta ' || :'n' || '-0', 'Tin ngan.', pg_temp.sha('w' || :'n')) as story \gset
select cp06_test.pin_rights(:'ws', :'hub', :'story', 1);
select cp06_test.add_story_facts(:'ws', :'hub', :'story', jsonb_build_array(
  jsonb_build_object('fact_id', :'fact', 'claim_sha256', pg_temp.sha('cw' || :'n'),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', :'n' || '-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', length('Gamma thang Delta ' || :'n' || '-0'), 'span_sha256', pg_temp.sha('Gamma thang Delta ' || :'n' || '-0'))))));
reset role;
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
select pg_temp.ok((public.record_generation_result(:'ws', :'hub', :'b0', :'tok', 1500, pg_temp.sha('resp' || :'n'), :'res'::jsonb) ->> 'revisions') = '1', 'fixture ' || :'n' || ': one text-passing revision');
select (j ->> 'asset_id') as asset1 from (select public.store_and_record_story_image(:'ws', :'hub', :'story', 'rss', 'https://img.example.test/c10-' || :'n' || '.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-c10-' || :'n'), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hub', :'story', :'asset1', 'telegram_photo', pg_temp.sha('dk' || :'n'), pg_temp.jpg(800, 600, 'd-c10-' || :'n'));
reset role;
select id as var from public.cv_variants where channel_id = :'ch' \gset
set role contentpilot_cp06_engine; select public.bind_variant_asset(:'ws', :'hub', :'var', 1, :'asset1', 'telegram_photo'); reset role;
select contentpilot_private.cv_diff_set_hash(:'sel') as dh \gset
select jsonb_build_array(jsonb_build_object('channel_id', :'ch', 'result', 'pass'))::text as dv \gset
set role contentpilot_cp06_engine;
select pg_temp.ok((public.record_differentiation_round(:'ws', :'hub', :'sel', 1, :'dh', :'dv'::jsonb) ->> 'passed') = '1', 'fixture ' || :'n' || ': differentiation pass recorded');
reset role;
select pointer_seq as sq from public.cv_variants where id = :'var' \gset
set role authenticated; select pg_temp.as_user(:'mgr'); select public.activate_variant_revision(:'ws', :'hub', :'var', 1, :'sq'); reset role;
select pg_temp.ok((select active_revision = 1 from public.cv_variants where id = :'var'), 'fixture ' || :'n' || ': active_revision = 1');
insert into items (n, ws, hub, proj, ch, var, mode) values (:'n', :'ws', :'hub', :'proj', :'ch', :'var', :'mode');
