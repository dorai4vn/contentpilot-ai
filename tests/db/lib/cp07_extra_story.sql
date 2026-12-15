-- CP07 fixture include (not auto-run; \ir from 99x). Builds ONE more fully valid story + active variant on channel :chx of hub :hubc through the real CP06 surface
-- (same steps as 99u/99v, distinct seeds per :n). Needs from the includer: :ws :owner :mgr :hubc :chx :n :pv :ph and the pg_temp helpers item/png/jpg/sha/as_user.
reset role;
select format('c0000000-0000-0000-0000-00000c7b%s', lpad(:n::text, 4, '0')) as xtok, format('f_%s', lpad(:n::text, 16, '4')) as xfact,
  format('key-c07-xstory-%s', :n) as xkey, format('Gamma thang Delta %s-0', lpad(:n::text, 4, '0')) as xtitle, format('https://example.test/x%s', :n) as xurl, format('req-key-c07x%s', :n) as xreq \gset
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story(:'ws', :'hubc', :'xkey', 'event-v4', true, null, :'xurl', :'xtitle', 'Tin ngan.', pg_temp.sha('xw' || :n)) as xstory \gset
select cp06_test.pin_rights(:'ws', :'hubc', :'xstory', 1);
select cp06_test.add_story_facts(:'ws', :'hubc', :'xstory', jsonb_build_array(
  jsonb_build_object('fact_id', :'xfact', 'claim_sha256', pg_temp.sha('xc' || :n),
    'claim', jsonb_build_object('subject', 'Gamma', 'predicate', 'match_result', 'object', 'Delta', 'value', :n || '-0', 'unit', 'goals', 'polarity', 'affirmed', 'modality', 'stated'),
    'evidence', jsonb_build_array(jsonb_build_object('source_revision', 1, 'field', 'title', 'start', 0, 'end', 24, 'span_sha256', pg_temp.sha(:'xtitle'))))));
reset role;
set role authenticated; select pg_temp.as_user(:'mgr');
select public.create_variant_selection(:'ws', :'hubc', :'xstory', array[:'chx']::uuid[], :'pv', :'ph', 'qc-1', :'xreq') as xsel \gset
reset role;
set role contentpilot_cp06_engine;
select public.create_generation_batches(:'ws', :'hubc', :'xsel', jsonb_build_array(jsonb_build_object('channel_id', :'chx', 'compat_key', pg_temp.sha('xk' || :n), 'language', 'vi')), 'initial', 1);
reset role;
select id as xb from public.cv_generation_batches where selection_id = :'xsel' and chunk = 0 \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.reserve_generation_budget(:'ws', :'hubc', :'xb', pg_temp.sha('xr' || :n), 1000, 100, 1000) ->> 'result') = 'reserved', 'extra story ' || :n || ': batch reserved');
select pg_temp.check_mode(public.claim_batch_for_send(:'ws', :'hubc', :'xb', :'xtok'), 'extra story ' || :n || ': batch claimed');
reset role;
select output_id as xo from public.cv_batch_channels where batch_id = :'xb' and channel_id = :'chx' \gset
select jsonb_build_object('kind', 'mapped', 'items', jsonb_build_array(pg_temp.item(:'xo', :'xfact', 'Gamma thắng Delta ' || :n || '-0 trong trận đấu tối qua.')))::text as xres \gset
set role contentpilot_cp06_engine;
select pg_temp.check_mode((public.record_generation_result(:'ws', :'hubc', :'xb', :'xtok', 1500, pg_temp.sha('xresp' || :n), :'xres'::jsonb) ->> 'revisions') = '1', 'extra story ' || :n || ': text-passing revision via the real settlement RPC');
select (j ->> 'asset_id') as xasset from (select public.store_and_record_story_image(:'ws', :'hubc', :'xstory', 'rss', 'https://img.example.test/x' || :n || '.png', now(), '{"basis":"publisher_feed"}', '{"basis":"feed_item"}', pg_temp.png(800, 600, 'img-x' || :n), 'ipl-1.0') j) x \gset
select public.store_and_record_image_derivative(:'ws', :'hubc', :'xstory', :'xasset', 'telegram_photo', pg_temp.sha('xdk' || :n), pg_temp.jpg(800, 600, 'd-x' || :n));
reset role;
select id as xvar from public.cv_variants where story_id = :'xstory' and channel_id = :'chx' \gset
set role contentpilot_cp06_engine;
select public.bind_variant_asset(:'ws', :'hubc', :'xvar', 1, :'xasset', 'telegram_photo');
reset role;
select contentpilot_private.cv_add_outcome(:'ws', :'hubc', :'xsel', :'chx', :'xstory', 'qc_pass', null, :'xvar', 1);
select contentpilot_private.cv_diff_set_hash(:'xsel') as xdh \gset
insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (:'ws', :'hubc', :'xsel', 1, :'xdh', pg_temp.sha('c7x-fab' || :n));
insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result) values (:'ws', :'hubc', :'xsel', 1, :'chx', :'xstory', :'xvar', 1, 'pass');
select pointer_seq as xsq from public.cv_variants where id = :'xvar' \gset
set role authenticated; select pg_temp.as_user(:'owner');
select public.activate_variant_revision(:'ws', :'hubc', :'xvar', 1, :'xsq');
reset role;
select pg_temp.check_mode((select active_revision = 1 from public.cv_variants where id = :'xvar'), 'extra story ' || :n || ': variant active at revision 1');
