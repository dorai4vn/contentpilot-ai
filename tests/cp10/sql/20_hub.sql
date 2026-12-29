-- hub head. Needs :ws :owner :mgr :hn :hslug. Outputs hub, proj.
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', :'hn', :'hslug') as hub \gset
select public.grant_hub_member(:'ws', :'hub', :'mgr', 'manager');
select public.create_content_profile(:'ws', :'hub', 'platform', 'telegram', null, null, 'TG preset ' || :'hslug', true);
reset role;
select project_id as proj from public.hubs where id = :'hub' \gset
