\set ON_ERROR_STOP on
-- CP05: Content Profiles. Self-contained fixtures (prefix c05). Covers role/scope denial matrix, immutable revisions, expected-revision
-- conflict, Owner-only editorial toggles, system-vs-editorial separation (policy registry), deterministic ancestors, immutable snapshots.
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
-- like denied(), for statements refused earlier by an FK reference when a later migration (CP06) adds one: either code is a refusal.
create function pg_temp.denied_either(stmt text, a text, b text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate not in (a, b) then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;

\set ws 'c0500000-0000-0000-0000-000000000001'
\set ws2 'c0500000-0000-0000-0000-000000000002'
\set project 'c0500000-0000-0000-0000-0000000000a1'
\set owner '00000000-0000-0000-0000-0000000c0501'
\set adm_mgr '00000000-0000-0000-0000-0000000c0502'
\set adm_view '00000000-0000-0000-0000-0000000c0503'
\set adm_none '00000000-0000-0000-0000-0000000c0504'
\set mem_view '00000000-0000-0000-0000-0000000c0505'
\set mem_none '00000000-0000-0000-0000-0000000c0506'
\set outsider '00000000-0000-0000-0000-0000000c0507'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'

reset role;
insert into auth.users (id, email) select u::uuid, 'c05-' || n || '@example.test'
from (values (:'owner', 1), (:'adm_mgr', 2), (:'adm_view', 3), (:'adm_none', 4), (:'mem_view', 5), (:'mem_none', 6), (:'outsider', 7)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP05 WS', :'owner'), (:'ws2', 'CP05 other WS', :'outsider');
insert into public.workspace_members (workspace_id, user_id, role) values
  (:'ws', :'adm_mgr', 'admin'), (:'ws', :'adm_view', 'admin'), (:'ws', :'adm_none', 'admin'), (:'ws', :'mem_view', 'member'), (:'ws', :'mem_none', 'member');
select pg_temp.as_user(:'owner');
insert into public.content_projects (id, workspace_id, name) values (:'project', :'ws', 'Football');

set role authenticated;
select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C05 Hub A', 'c05-hub-a') as hub_a \gset
select public.create_hub(:'ws', 'C05 Hub B', 'c05-hub-b') as hub_b \gset
select public.grant_hub_member(:'ws', :'hub_a', :'adm_mgr', 'manager');
select public.grant_hub_member(:'ws', :'hub_a', :'adm_view', 'viewer');
select public.grant_hub_member(:'ws', :'hub_a', :'mem_view', 'viewer');
select public.create_channel(:'ws', :'hub_a', 'telegram', 'TG A', '-1005000000001') as tg_a \gset
select public.create_channel(:'ws', :'hub_a', 'discord', 'DC A', '5000000002') as dc_a \gset
select public.create_channel(:'ws', :'hub_b', 'telegram', 'TG B', '-1005000000003') as tg_b \gset

-- A. creation + presets + denial matrix --------------------------------------------------------------------------------------
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'telegram', null, null, 'Telegram preset') as p_tg \gset
select pg_temp.check_mode((select current_revision from public.content_profiles where id = :'p_tg') = 1
  and (select rules #>> '{fields,tone,value}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 1) = 'direct'
  and not exists (select 1 from public.content_profile_revisions r, jsonb_each(r.rules -> 'fields') f where r.profile_id = :'p_tg' and (f.value ->> 'mandatory')::boolean),
  'Owner creates a platform profile from the preset (revision 1, nothing mandatory)');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''telegram'',null,null,''dup'',true)', :'ws', :'hub_a'), '23505', 'one profile per platform target (no ambiguity)');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''telegram'',''brand'',null,''bad'',true)', :'ws', :'hub_a'), '22023', 'mismatched scope arguments rejected (platform+brand)');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''channel'',null,null,%L,''x'',true)', :'ws', :'hub_a', :'tg_b'), '22023', 'cross-HUB channel binding is refused');
select public.create_content_profile(:'ws', :'hub_a', 'channel', null, null, :'tg_a', 'TG A profile', false) as p_ch \gset
select pg_temp.check_mode((select platform from public.content_profiles where id = :'p_ch') = 'telegram', 'channel profile takes the channel''s own platform');
select public.create_content_profile(:'ws', :'hub_a', 'brand', null, 'acme', null, 'Acme brand', false) as p_br \gset

select pg_temp.as_user(:'adm_mgr');
select public.create_content_profile(:'ws', :'hub_a', 'platform', 'discord', null, null, 'Discord preset', true) as p_dc \gset
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''hub'',null,null,null,''HUB'',false)', :'ws', :'hub_a'), '42501', 'Admin cannot create the HUB profile (Owner-only)');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''facebook'',null,null,''x'',true)', :'ws', :'hub_b'), '42501', 'Admin manager of A cannot write HUB B');
select pg_temp.as_user(:'adm_view');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''facebook'',null,null,''x'',true)', :'ws', :'hub_a'), '42501', 'Admin viewer cannot create');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''acme'')', :'ws', :'hub_a', :'tg_a'), '42501', 'Admin viewer cannot assign a brand');
select pg_temp.check_mode((select count(*) from public.content_profiles) = 4, 'Admin viewer reads profiles of the granted HUB');
select pg_temp.as_user(:'adm_none');
select pg_temp.check_mode((select count(*) from public.content_profiles) = 0 and (select count(*) from public.content_profile_revisions) = 0, 'Admin without grant reads nothing');
select pg_temp.denied(format('select * from public.get_channel_profile_ancestors(%L,%L,%L)', :'ws', :'hub_a', :'tg_a'), '42501', 'Admin without grant: ancestors denied');
select pg_temp.as_user(:'mem_view');
select pg_temp.check_mode((select count(*) from public.content_profiles) = 4, 'Member with grant reads (read-only)');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''facebook'',null,null,''x'',true)', :'ws', :'hub_a'), '42501', 'Member cannot create');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,1,''{"schema":1,"fields":{}}'')', :'ws', :'hub_a', :'p_tg'), '42501', 'Member cannot edit (direct RPC)');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,%L,%L)', :'ws', :'hub_a', :'tg_a', :'pv', :'ph'), '42501', 'Member cannot create snapshots');
select pg_temp.as_user(:'mem_none');
select pg_temp.check_mode((select count(*) from public.content_profiles) = 0, 'Member without grant reads nothing');
select pg_temp.as_user(:'outsider');
select pg_temp.check_mode((select count(*) from public.content_profiles) = 0, 'Outsider reads nothing');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''facebook'',null,null,''x'',true)', :'ws', :'hub_a'), '42501', 'Outsider denied');
reset role; set role anon; select set_config('request.jwt.claim.sub', '', false);
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''facebook'',null,null,''x'',true)', :'ws', :'hub_a'), '42501', 'anon cannot execute the RPC');
select pg_temp.denied('select count(*) from public.content_profiles', '42501', 'anon has no table access');

-- B. direct writes / immutability ----------------------------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('insert into public.content_profile_revisions (workspace_id,hub_id,profile_id,revision,kind,rules,rules_hash) values (%L,%L,%L,9,''edit'',''{}'',repeat(''a'',64))', :'ws', :'hub_a', :'p_tg'), '42501', 'Owner cannot insert a revision directly');
select pg_temp.denied(format('update public.content_profile_revisions set kind = ''edit'' where profile_id = %L', :'p_tg'), '42501', 'Owner cannot update a revision through the API');
select pg_temp.denied(format('delete from public.content_profile_revisions where profile_id = %L', :'p_tg'), '42501', 'Owner cannot delete a revision through the API');
select pg_temp.denied(format('update public.content_profiles set current_revision = 9 where id = %L', :'p_tg'), '42501', 'Owner cannot move the revision pointer directly');
reset role;
select pg_temp.denied(format('update public.content_profile_revisions set rules = ''{}'' where profile_id = %L', :'p_tg'), '42501', 'even a superuser UPDATE is refused by trigger');
select pg_temp.denied(format('delete from public.content_profile_revisions where profile_id = %L', :'p_tg'), '42501', 'even a superuser DELETE is refused by trigger');
select pg_temp.denied('truncate public.content_profile_revisions', '0A000', 'TRUNCATE of revisions is refused (FK-referenced by snapshots; trigger as second line)');
select pg_temp.denied_either('truncate public.content_profile_snapshots', '42501', '0A000', 'TRUNCATE of snapshots is refused (trigger, or FK from CP06 selection channels when present)');
select pg_temp.denied('update public.content_policy_versions set policy_hash = repeat(''b'',64)', '42501', 'policy registry rows are immutable');

-- C. ordinary edits, bounds, concurrency ---------------------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'adm_mgr');
select public.save_content_profile_revision(:'ws', :'hub_a', :'p_tg', 1, '{"schema":1,"fields":{"tone":{"value":"energetic"},"target_length":{"value":500},"avoided_terms":{"value":["spoiler"]}}}') as rev \gset
select pg_temp.check_mode(:rev = 2, 'Admin manager edits ordinary values (new revision 2, defaults normalised)');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,1,''{"schema":1,"fields":{}}'')', :'ws', :'hub_a', :'p_tg'), '40001', 'stale expected revision => conflict');
select pg_temp.check_mode(public.save_content_profile_revision(:'ws', :'hub_a', :'p_tg', 2, '{"schema":1,"fields":{"tone":{"value":"energetic"},"target_length":{"value":500},"avoided_terms":{"value":["spoiler"]}}}') = 2, 'identical content creates no empty revision');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"tone":{"value":"shouting"}}}'')', :'ws', :'hub_a', :'p_tg'), '22023', 'unknown enum value rejected');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"target_length":{"value":99999}}}'')', :'ws', :'hub_a', :'p_tg'), '22023', 'out-of-bounds number rejected');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"secret_token":{"value":"x"}}}'')', :'ws', :'hub_a', :'p_tg'), '22023', 'unknown field (free-form data) rejected');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"audience":{"value":"a\u0007b"}}}'')', :'ws', :'hub_a', :'p_tg'), '22023', 'control characters rejected');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"editorial_disabled":true,"fields":{}}'')', :'ws', :'hub_a', :'p_tg'), '22023', 'editorial_disabled only valid on the HUB profile');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"tone":{"value":"direct","enabled":false}}}'')', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot disable a rule');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{"tone":{"value":"direct","mandatory":true}}}'')', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot make a rule mandatory');

-- D. Owner-only editorial controls ---------------------------------------------------------------------------------------------
select pg_temp.denied(format('select public.set_content_profile_rule_mandatory(%L,%L,%L,2,''tone'',true)', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot lock a rule (direct RPC)');
select pg_temp.denied(format('select public.set_content_profile_rule_enabled(%L,%L,%L,2,''tone'',false)', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot disable a rule (direct RPC)');
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,0,true)', :'ws', :'hub_a'), '42501', 'Admin cannot disable ALL editorial rules');
select pg_temp.denied(format('select public.restore_content_profile_defaults(%L,%L,%L,2)', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot restore defaults');
select pg_temp.as_user(:'mem_view');
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,0,true)', :'ws', :'hub_a'), '42501', 'Member cannot disable ALL editorial rules');
select pg_temp.as_user(:'owner');
select public.set_content_profile_rule_mandatory(:'ws', :'hub_a', :'p_tg', 2, 'tone', true) as rev \gset
select pg_temp.check_mode(:rev = 3 and (select rules #>> '{fields,tone,mandatory}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 3) = 'true', 'Owner sets a mandatory editorial rule (new revision)');
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,3,''{"schema":1,"fields":{"tone":{"value":"neutral","mandatory":true},"target_length":{"value":500},"avoided_terms":{"value":["spoiler"]}}}'')', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot change a mandatory value');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,3,''{"schema":1,"fields":{"target_length":{"value":500},"avoided_terms":{"value":["spoiler"]}}}'')', :'ws', :'hub_a', :'p_tg'), '42501', 'Admin cannot delete a mandatory rule');
select pg_temp.check_mode(public.save_content_profile_revision(:'ws', :'hub_a', :'p_tg', 3, '{"schema":1,"fields":{"tone":{"value":"energetic","mandatory":true},"target_length":{"value":450},"avoided_terms":{"value":["spoiler"]}}}') = 4, 'Admin may still edit ordinary fields next to a mandatory one');
select pg_temp.as_user(:'owner');
select public.set_content_profile_rule_enabled(:'ws', :'hub_a', :'p_tg', 4, 'target_length', false) as rev \gset
select pg_temp.check_mode(:rev = 5 and (select rules #>> '{fields,target_length,value}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 5) = '450', 'Owner disables ONE rule; its value is kept');
select pg_temp.check_mode(public.set_content_profile_rule_enabled(:'ws', :'hub_a', :'p_tg', 5, 'target_length', false) = 5, 'repeating the same toggle is a no-op');
select pg_temp.denied(format('select public.set_content_profile_rule_enabled(%L,%L,%L,5,''nonexistent'',false)', :'ws', :'hub_a', :'p_tg'), '22023', 'unknown rule field rejected');
select pg_temp.denied(format('select public.set_content_profile_rule_enabled(%L,%L,%L,4,''tone'',false)', :'ws', :'hub_a', :'p_tg'), '40001', 'stale Owner toggle => conflict');
select public.set_hub_editorial_disabled(:'ws', :'hub_a', 0, true) as rev \gset
select public.set_hub_editorial_disabled(:'ws', :'hub_a', 1, false) as rev2 \gset
select pg_temp.check_mode(:rev = 1 and :rev2 = 2, 'Owner disables then re-enables ALL editorial rules (HUB profile created on demand)');
select public.set_hub_editorial_disabled(:'ws', :'hub_a', 2, true) \gset
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,0,true)', :'ws', :'hub_a'), '40001', 'HUB switch honours expected revision');
select pg_temp.check_mode((select count(*) from public.content_profile_revisions r join public.content_profiles p on p.id = r.profile_id where p.scope = 'hub' and p.hub_id = :'hub_a'::uuid) = 3
  and (select rules from public.content_profile_revisions r join public.content_profiles p on p.id = r.profile_id where p.scope = 'hub' and r.revision = 3) = '{"schema":1,"fields":{},"editorial_disabled":true}'::jsonb,
  'global switch is stored on the HUB profile; per-rule states are not rewritten');
select public.set_hub_editorial_disabled(:'ws', :'hub_a', 3, false) \gset
select public.restore_content_profile_defaults(:'ws', :'hub_a', :'p_tg', 5) as rev \gset
select pg_temp.check_mode(:rev = 6 and (select rules #>> '{fields,tone,value}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 6) = 'direct'
  and (select rules #>> '{fields,tone,mandatory}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 6) = 'false'
  and (select rules #>> '{fields,tone,value}' from public.content_profile_revisions where profile_id = :'p_tg' and revision = 3) = 'energetic',
  'restore defaults = new revision with presets; history untouched');
select pg_temp.check_mode((select count(*) from public.hub_audit_events where hub_id = :'hub_a'::uuid and action in ('profile_create','profile_edit','profile_rule_lock','profile_rule_off','profile_all_off','profile_all_on','profile_restore')) >= 8
  and not exists (select 1 from public.hub_audit_events where action like 'profile%' and (detail ~ 'spoiler|energetic' )), 'audit records actor/action/revision for profile changes and carries no rule values');

-- E. brand, ancestors, archived/ambiguous bindings -----------------------------------------------------------------------------
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''other'')', :'ws', :'hub_a', :'tg_a'), '22023', 'a brand must have an active brand profile in this HUB (no free-text brand)');
select pg_temp.as_user(:'owner');
select public.create_content_profile(:'ws', :'hub_a', 'brand', null, 'other', null, 'Other brand', false) as p_br2 \gset
select pg_temp.as_user(:'adm_mgr');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'acme');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'other');
select pg_temp.check_mode((select count(*) from public.channel_brand_assignments where channel_id = :'tg_a') = 1 and (select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'other',
  'a channel has exactly one brand (reassignment replaces, never two)');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'acme');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''acme'')', :'ws', :'hub_a', :'tg_b'), 'CP404', 'cross-HUB channel cannot be assigned');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''Bad Brand!'')', :'ws', :'hub_a', :'tg_a'), '22023', 'brand key format enforced');
select pg_temp.check_mode((select array_agg(scope order by scope) from public.get_channel_profile_ancestors(:'ws', :'hub_a', :'tg_a')) = array['brand','channel','hub','platform'],
  'channel ancestors = HUB + Platform + Brand + Channel (explicit bindings only)');
select pg_temp.check_mode((select count(*) from public.get_channel_profile_ancestors(:'ws', :'hub_a', :'dc_a')) = 2, 'discord channel: HUB + Discord platform only (no brand inferred, no tg leakage)');
select pg_temp.as_user(:'mem_view');
select pg_temp.check_mode((select count(*) from public.get_channel_profile_ancestors(:'ws', :'hub_a', :'tg_a')) = 4, 'Member may read ancestors');

-- F. snapshots ----------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,%L,repeat(''c'',64))', :'ws', :'hub_a', :'tg_a', :'pv'), '22023', 'unregistered policy hash rejected');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,''cp99-unknown'',%L)', :'ws', :'hub_a', :'tg_a', :'ph'), '22023', 'unregistered policy version rejected');
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg_a', :'pv', :'ph') as snap1 \gset
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg_a', :'pv', :'ph') as snap1b \gset
select pg_temp.check_mode(:'snap1' = :'snap1b', 'snapshot is idempotent for the same ancestry');
select pg_temp.check_mode((select hub_revision is not null and platform_revision = 6 and brand_revision = 1 and channel_revision = 1 and brand_key = 'acme' from public.content_profile_snapshots where id = :'snap1'),
  'snapshot references EVERY ancestor revision + brand');
select public.save_content_profile_revision(:'ws', :'hub_a', :'p_br', 1, '{"schema":1,"fields":{"tone":{"value":"careful"}}}') as brand_rev \gset
select public.create_content_profile_snapshot(:'ws', :'hub_a', :'tg_a', :'pv', :'ph') as snap2 \gset
select pg_temp.check_mode(:'snap1' <> :'snap2' and (select brand_revision from public.content_profile_snapshots where id = :'snap1') = 1 and (select brand_revision from public.content_profile_snapshots where id = :'snap2') = 2,
  'ancestor edit yields a NEW snapshot; the old one still points at the old revision (historical reproducibility)');
select pg_temp.check_mode((select rules #>> '{fields,tone,value}' from public.content_profile_revisions where profile_id = :'p_br' and revision = 1) is null, 'old brand revision content is unchanged');
reset role;
select pg_temp.denied(format('update public.content_profile_snapshots set policy_version = ''x'' where id = %L', :'snap1'), '42501', 'snapshots are immutable');
select pg_temp.denied(format('delete from public.content_profile_snapshots where id = %L', :'snap1'), '42501', 'snapshots cannot be deleted');
set role authenticated; select pg_temp.as_user(:'adm_mgr');
select pg_temp.check_mode((select count(*) from public.content_profile_snapshots) = 2, 'viewers+ read snapshots');

-- G. archived bindings fail closed (no silent fallback) -------------------------------------------------------------------------
select public.set_content_profile_status(:'ws', :'hub_a', :'p_br', 'archived');
select pg_temp.denied(format('select * from public.get_channel_profile_ancestors(%L,%L,%L)', :'ws', :'hub_a', :'tg_a'), '22023', 'archived ancestor makes resolution fail');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,%L,%L)', :'ws', :'hub_a', :'tg_a', :'pv', :'ph'), '22023', 'archived ancestor: no snapshot');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,2,''{"schema":1,"fields":{}}'')', :'ws', :'hub_a', :'p_br'), '22023', 'archived profile cannot be edited');
select pg_temp.denied(format('select public.set_content_profile_status(%L,%L,%L,''archived'')', :'ws', :'hub_a', (select id from public.content_profiles where scope = 'hub' and hub_id = :'hub_a'::uuid)), '42501', 'Admin cannot archive the HUB profile');
select public.set_content_profile_status(:'ws', :'hub_a', :'p_br', 'active');
select pg_temp.as_user(:'owner');
select public.set_channels_status(:'ws', :'hub_a', array[:'tg_a'::uuid], 'archived');
select pg_temp.denied(format('select * from public.get_channel_profile_ancestors(%L,%L,%L)', :'ws', :'hub_a', :'tg_a'), 'CP404', 'archived channel: no resolution');
select public.set_channels_status(:'ws', :'hub_a', array[:'tg_a'::uuid], 'active');

-- J. expected revision: NULL and stale rejected on EVERY revision RPC (direct RPC) ------------------------------------------------
select public.create_hub(:'ws', 'C05 Hub C', 'c05-hub-c') as hub_c \gset
select public.create_channel(:'ws', :'hub_c', 'telegram', 'TG C', '-1005000000004') as tg_c \gset
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,null,true)', :'ws', :'hub_c'), '22023', 'NULL expected revision rejected on the initial HUB toggle');
select pg_temp.check_mode(not exists (select 1 from public.content_profiles where hub_id = :'hub_c'::uuid), 'rejected initial toggle created no HUB profile');
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,5,true)', :'ws', :'hub_c'), '40001', 'stale (non-zero) expected revision rejected on the initial HUB toggle');
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,null,true)', :'ws', :'hub_a'), '22023', 'NULL expected revision rejected on an existing HUB profile');
select pg_temp.denied(format('select public.set_hub_editorial_disabled(%L,%L,99,true)', :'ws', :'hub_a'), '40001', 'stale expected revision rejected on the HUB toggle');
select pg_temp.denied(format('select public.set_content_profile_rule_enabled(%L,%L,%L,null,''tone'',false)', :'ws', :'hub_a', :'p_dc'), '22023', 'NULL expected revision rejected: rule enabled');
select pg_temp.denied(format('select public.set_content_profile_rule_enabled(%L,%L,%L,99,''tone'',false)', :'ws', :'hub_a', :'p_dc'), '40001', 'stale expected revision rejected: rule enabled');
select pg_temp.denied(format('select public.set_content_profile_rule_mandatory(%L,%L,%L,null,''tone'',true)', :'ws', :'hub_a', :'p_dc'), '22023', 'NULL expected revision rejected: rule mandatory');
select pg_temp.denied(format('select public.set_content_profile_rule_mandatory(%L,%L,%L,99,''tone'',true)', :'ws', :'hub_a', :'p_dc'), '40001', 'stale expected revision rejected: rule mandatory');
select pg_temp.denied(format('select public.restore_content_profile_defaults(%L,%L,%L,null)', :'ws', :'hub_a', :'p_dc'), '22023', 'NULL expected revision rejected: restore defaults');
select pg_temp.denied(format('select public.restore_content_profile_defaults(%L,%L,%L,99)', :'ws', :'hub_a', :'p_dc'), '40001', 'stale expected revision rejected: restore defaults');
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,null,''{"schema":1,"fields":{}}'')', :'ws', :'hub_a', :'p_dc'), '22023', 'NULL expected revision rejected: save');
select pg_temp.denied(format('select public.save_content_profile_revision(%L,%L,%L,99,''{"schema":1,"fields":{}}'')', :'ws', :'hub_a', :'p_dc'), '40001', 'stale expected revision rejected: save');
select pg_temp.check_mode((select current_revision from public.content_profiles where id = :'p_dc') = 1, 'rejected writes created no revision');

-- K. brand assignment: valid target, same HUB, active; Owner-controlled brand rules cannot be bypassed ------------------------------
select pg_temp.as_user(:'owner');
select public.create_content_profile(:'ws', :'hub_c', 'brand', null, 'hubc-only', null, 'HUB C brand', false);
select public.create_content_profile(:'ws', :'hub_a', 'brand', null, 'zeta', null, 'Zeta (archived)', false) as p_zeta \gset
select public.set_content_profile_status(:'ws', :'hub_a', :'p_zeta', 'archived');
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''ghost'')', :'ws', :'hub_a', :'tg_a'), '22023', 'nonexistent brand rejected');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''hubc-only'')', :'ws', :'hub_a', :'tg_a'), '22023', 'brand of ANOTHER HUB rejected (no cross-HUB inheritance)');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''zeta'')', :'ws', :'hub_a', :'tg_a'), '22023', 'archived brand profile rejected as a target');
select pg_temp.check_mode((select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'acme', 'rejected assignments left the assignment unchanged');
-- Owner makes the Acme tone mandatory; the Admin can no longer move the channel away from it, clear it, or archive the brand profile.
select pg_temp.as_user(:'owner');
select current_revision as br_rev from public.content_profiles where id = :'p_br' \gset
select public.set_content_profile_rule_mandatory(:'ws', :'hub_a', :'p_br', :br_rev, 'tone', true);
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,''other'')', :'ws', :'hub_a', :'tg_a'), '42501', 'Admin cannot reassign away from a brand with a mandatory rule');
select pg_temp.denied(format('select public.assign_channel_brand(%L,%L,%L,null)', :'ws', :'hub_a', :'tg_a'), '42501', 'Admin cannot clear the assignment of a brand with a mandatory rule');
select pg_temp.denied(format('select public.set_content_profile_status(%L,%L,%L,''archived'')', :'ws', :'hub_a', :'p_br'), '42501', 'Admin cannot archive a profile with a mandatory rule');
select pg_temp.check_mode((select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'acme', 'assignment still on the mandatory brand');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'acme');
select pg_temp.check_mode((select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'acme', 'idempotent same-brand assignment is a no-op for the Admin');
select pg_temp.as_user(:'owner');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'other');
select pg_temp.check_mode((select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'other', 'Owner may reassign');
select pg_temp.as_user(:'adm_mgr');
select public.assign_channel_brand(:'ws', :'hub_a', :'tg_a', 'acme');
select pg_temp.check_mode((select brand_key from public.channel_brand_assignments where channel_id = :'tg_a') = 'acme', 'Admin may move INTO a brand (leaving an ordinary brand)');
-- Disabled rule (not only mandatory) also makes archive/restore Owner-only.
select pg_temp.as_user(:'owner');
select public.set_content_profile_rule_enabled(:'ws', :'hub_a', :'p_dc', 1, 'tone', false);
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.set_content_profile_status(%L,%L,%L,''archived'')', :'ws', :'hub_a', :'p_dc'), '42501', 'Admin cannot archive a profile with a disabled rule');
select pg_temp.as_user(:'owner');
select public.set_content_profile_status(:'ws', :'hub_a', :'p_dc', 'archived');
select pg_temp.as_user(:'adm_mgr');
select pg_temp.denied(format('select public.set_content_profile_status(%L,%L,%L,''active'')', :'ws', :'hub_a', :'p_dc'), '42501', 'Admin cannot restore an Owner-archived profile with Owner controls');
select pg_temp.as_user(:'owner');
select public.set_content_profile_status(:'ws', :'hub_a', :'p_dc', 'active');
-- Fail closed: no profile / dangling assignment => same 22023 for preview and snapshot.
select pg_temp.denied(format('select * from public.get_channel_profile_ancestors(%L,%L,%L)', :'ws', :'hub_c', :'tg_c'), '22023', 'channel with no applicable profile: preview fails closed');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,%L,%L)', :'ws', :'hub_c', :'tg_c', :'pv', :'ph'), '22023', 'channel with no applicable profile: snapshot fails closed');
reset role;
insert into public.channel_brand_assignments (workspace_id, hub_id, channel_id, brand_key) values (:'ws', :'hub_a', :'dc_a', 'ghost');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select * from public.get_channel_profile_ancestors(%L,%L,%L)', :'ws', :'hub_a', :'dc_a'), '22023', 'dangling brand assignment: preview fails closed');
select pg_temp.denied(format('select public.create_content_profile_snapshot(%L,%L,%L,%L,%L)', :'ws', :'hub_a', :'dc_a', :'pv', :'ph'), '22023', 'dangling brand assignment: snapshot fails closed');
reset role;
delete from public.channel_brand_assignments where channel_id = :'dc_a';
set role authenticated; select pg_temp.as_user(:'owner');

-- H. archived HUB denies everybody ---------------------------------------------------------------------------------------------
select public.archive_hub(:'ws', :'hub_b');
select pg_temp.denied(format('select public.create_content_profile(%L,%L,''platform'',''telegram'',null,null,''x'',true)', :'ws', :'hub_b'), 'CP404', 'Owner on an archived HUB: not found');
select pg_temp.check_mode((select count(*) from public.content_profiles where hub_id = :'hub_b'::uuid) = 0, 'archived HUB exposes no profiles');

-- I. legacy untouched ---------------------------------------------------------------------------------------------------------------
reset role;
select pg_temp.check_mode(not exists (select 1 from public.publishing_destinations where workspace_id = :'ws' and (kind <> 'internal' or channel_id is not null)) and (select count(*) from public.social_channels where enabled) = 0,
  'profiles create no destination and enable no channel (configuration only)');
