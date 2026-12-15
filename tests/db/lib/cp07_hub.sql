-- CP07 fixture: one more HUB with :cnt enabled telegram channels, CP06 gates/config/budget/qc rule (psql -v hname -v hslug -v cnt -v tgbase; prints the new hub id).
-- Stories/variants are added per channel with lib/cp07_one_channel.sql (real CP06 pipeline). Disposable database only.
\set ON_ERROR_STOP on
\o /dev/null
\ir cp07_helpers.sql
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', :'hname', :'hslug') as hube \gset
select public.grant_hub_member(:'ws', :'hube', :'mgr', 'manager');
select public.create_content_profile(:'ws', :'hube', 'platform', 'telegram', null, null, 'TG preset ' || :'hslug', true);
select public.create_channel(:'ws', :'hube', 'telegram', 'ch' || lpad(g::text, 4, '0'), '-100' || (:tgbase + g)) from generate_series(1, :cnt) g;
select public.store_channel_credential(:'ws', :'hube', id, 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40))) from public.social_channels where hub_id = :'hube';
reset role;
-- disposable fixture only: enabling a channel is a dynamic-route concern (CP04.1); the guard is restored right after
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = :'hube';
alter table public.social_channels enable trigger social_channels_enabled_guard;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hube', true); reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hube', 90);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hube', 2000000000, 90); reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;
\o
select :'hube';
