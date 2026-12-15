\set ON_ERROR_STOP on
-- CP07 fixture for the per-channel back-pressure race (ns c7a, runs after 99w): a third HUB with ONE channel and THREE distinct, fully valid stories/variants built through
-- the real CP06 pipeline (tests/db/lib/cp07_extra_story.sql; no FK/trigger bypass). The race itself runs in tests/db/concurrency/cp07_queue.sh (section 1c). Disposable database only.
\ir lib/cp07_helpers.sql
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C07 Hub C', 'c7a-hub-c') as hubc \gset
select public.grant_hub_member(:'ws', :'hubc', :'mgr', 'manager');
select public.create_content_profile(:'ws', :'hubc', 'platform', 'telegram', null, null, 'TG preset C', true);
select public.create_channel(:'ws', :'hubc', 'telegram', 'X1', '-1006300000003');
select public.store_channel_credential(:'ws', :'hubc', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hubc';
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hubc';
alter table public.social_channels enable trigger social_channels_enabled_guard; -- restored at once: enabling stays a dynamic-route concern for every later suite
select id as chx from public.social_channels where hub_id = :'hubc' \gset
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hubc', true); reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hubc', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hubc', 60000, 90); reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;

\set n 1
\ir lib/cp07_extra_story.sql
\set n 2
\ir lib/cp07_extra_story.sql
\set n 3
\ir lib/cp07_extra_story.sql

select pg_temp.check_mode((select count(distinct v.story_id) = 3 and count(distinct v.channel_id) = 1 and bool_and(v.active_revision = 1) from public.cv_variants v where v.hub_id = :'hubc'),
  'X1 three distinct valid stories, one channel, all variants active');
\echo CP07 channel-cap fixture ready
