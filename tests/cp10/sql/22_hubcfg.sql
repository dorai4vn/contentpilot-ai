-- CP06 hub switch + generation config + budget (after the first channel). Needs :ws :owner :hub. S1 = setup DML as 99u.
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_cp06_hub_enabled(:'ws', :'hub', true); reset role;
insert into contentpilot_private.cp06_generation_config values (:'ws', :'hub', 500);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_generation_budget(:'ws', :'hub', 1000000000, 500); reset role;
