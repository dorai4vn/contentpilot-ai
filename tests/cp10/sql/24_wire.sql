-- CP08 wiring, hub level. Needs :ws :owner :hub :proj :hubcap :platcap :fn12 :mode :nocap (1 = leave the cp08_quota_caps rows ABSENT: fault F6). Output dest.
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
-- S2/S3 (setup DML): send switch + hub not inert (disposable cluster, NOT activation); S4: quota caps (hub + telegram platform)
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', true) on conflict do nothing;
update contentpilot_private.cp08_hub_settings set send_enabled = true where hub_id = :'hub';
update public.hubs set inert = false where id = :'hub';
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, :hubcap where :nocap = 0
  union all select :'ws'::uuid, :'hub'::uuid, 'platform', 'telegram', :platcap where :nocap = 0;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_sports_automation_mode(:'ws', :'proj', :'dest', :'mode', :fn12); reset role;
