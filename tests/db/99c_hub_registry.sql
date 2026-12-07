\set ON_ERROR_STOP on
-- CP03: HUB registry. Reuses the 60_/90_ fixtures (owner 6c1, admin 6c2, member 6c3, outsider 6c4 = owner of workspace ...09).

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

\set ws '6c000000-0000-0000-0000-000000000001'
\set other_ws '6c000000-0000-0000-0000-000000000009'
\set football_project '6c100000-0000-0000-0000-000000000001'
\set channel '60000000-0000-4000-8000-000000000080'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set admin '00000000-0000-0000-0000-0000000006c2'
\set member '00000000-0000-0000-0000-0000000006c3'
\set outsider '00000000-0000-0000-0000-0000000006c4'

reset role;
-- 1. Backfill (data seeded by tests/db/hooks/before_20261206090000_hub_registry.sql)
select pg_temp.check_mode((select count(*) = 1 from public.hubs where workspace_id = 'c3000000-0000-0000-0000-000000000001'), 'backfill registers only the project with sports data');
select pg_temp.check_mode(exists (select 1 from public.hubs where project_id = 'c3100000-0000-0000-0000-000000000001' and slug = 'football' and status = 'active' and not inert), 'existing Football project is an active, non-inert HUB');
select pg_temp.check_mode(not exists (select 1 from public.hubs where project_id = 'c3100000-0000-0000-0000-000000000002'), 'plain Content Studio project is not turned into a HUB');

-- 2. Grants / RLS
select pg_temp.check_mode((select relrowsecurity from pg_class where oid = 'public.hubs'::regclass), 'hubs has RLS enabled');
select pg_temp.check_mode(not has_table_privilege('anon', 'public.hubs', 'select')
  and not has_table_privilege('authenticated', 'public.hubs', 'insert')
  and not has_table_privilege('authenticated', 'public.hubs', 'update')
  and not has_table_privilege('authenticated', 'public.hubs', 'delete')
  and has_table_privilege('authenticated', 'public.hubs', 'select'), 'API roles can only select hubs (no direct writes, no delete, no anon)');
select pg_temp.check_mode(not has_function_privilege('anon', 'public.create_hub(uuid,text,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.archive_hub(uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.update_hub(uuid,uuid,text,text)', 'execute'), 'anon cannot call HUB RPCs');

create temp table cp03_before as select
  (select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'football_project') gate,
  (select count(*) from contentpilot_private.sports_automation_modes) modes,
  (select count(*) from public.publishing_destinations) destinations;
grant select on cp03_before to authenticated;

set role authenticated;
-- 3. Authorization: only Owner/Admin write
select set_config('request.jwt.claim.sub', :'member', false);
select pg_temp.denied(format('select public.create_hub(%L,''Tennis'',''tennis'')', :'ws'), '42501', 'a member cannot create a HUB');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.denied(format('select public.create_hub(%L,''Tennis'',''tennis'')', :'ws'), '42501', 'an outsider cannot create a HUB in another workspace');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('insert into public.hubs (workspace_id, project_id, name, slug) values (%L, %L, ''X'', ''x'')', :'ws', :'football_project'), '42501', 'no direct insert into hubs');
select pg_temp.denied(format('select public.create_hub(%L,''  '',''blank'')', :'ws'), '22023', 'blank name rejected');
select pg_temp.denied(format('select public.create_hub(%L,''Ok'',''Bad Slug!'')', :'ws'), '22023', 'invalid slug rejected');

-- 4. Create (owner) and (admin)
select public.create_hub(:'ws', 'Tennis HUB', 'tennis', 'Tin quần vợt') as hub_a \gset
select set_config('request.jwt.claim.sub', :'admin', false);
select public.create_hub(:'ws', 'Basketball', 'basketball') as hub_b \gset
select pg_temp.denied(format('select public.create_hub(%L,''Dup'',''tennis'')', :'ws'), '23505', 'slug is unique per workspace');

reset role;
select h.project_id as proj_a from public.hubs h where h.id = :'hub_a' \gset
select pg_temp.check_mode((select inert and status = 'active' and archived_at is null and (workspace_id, slug) = (:'ws'::uuid, 'tennis')
  from public.hubs where id = :'hub_a'), 'new HUB is active and inert');
select pg_temp.check_mode(exists (select 1 from public.content_projects where (workspace_id, id) = (:'ws'::uuid, :'proj_a'::uuid) and archived_at is null), 'HUB maps 1-1 to a project of the same workspace');
select pg_temp.check_mode(
  (select count(*) from contentpilot_private.sports_automation_modes where project_id = :'proj_a') = 0
  and (select count(*) from contentpilot_private.sports_auto_publish_windows where project_id = :'proj_a') = 0
  and (select count(*) from public.sports_news_items where project_id = :'proj_a') = 0
  and (select count(*) from contentpilot_private.sports_rss_sources where project_id = :'proj_a') = 0
  and (select count(*) from public.publishing_destinations) = (select destinations from cp03_before),
  'new HUB has no mode row (Off), no window, no RSS data, no source, and inherits/creates no destination or credential');
select pg_temp.check_mode((select count(*) from contentpilot_private.sports_automation_modes) = (select modes from cp03_before), 'creating HUBs adds no automation rows');

-- 5. Visibility (RLS)
set role authenticated;
select set_config('request.jwt.claim.sub', :'member', false);
select pg_temp.check_mode((select count(*) = 2 from public.hubs where workspace_id = :'ws'), 'a member sees the workspace active HUBs');
select set_config('request.jwt.claim.sub', :'outsider', false);
select pg_temp.check_mode((select count(*) = 0 from public.hubs where workspace_id = :'ws'), 'an outsider sees no HUB of another workspace');

-- 6. Cross-workspace / cross-HUB isolation
reset role;
insert into public.workspaces (id, name, created_by) values (:'other_ws', 'CP03 other WS', :'outsider') on conflict (id) do nothing;
insert into public.workspace_members (workspace_id, user_id, role) values (:'other_ws', :'outsider', 'owner') on conflict do nothing;
insert into public.content_projects (id, workspace_id, name) values ('6c100000-0000-0000-0000-0000000000c9', :'other_ws', 'Other hub');
insert into public.hubs (id, workspace_id, project_id, name, slug) values ('6c300000-0000-0000-0000-0000000000c9', :'other_ws', '6c100000-0000-0000-0000-0000000000c9', 'Other hub', 'other');
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.update_hub(%L,%L,''Hijack'')', :'other_ws', '6c300000-0000-0000-0000-0000000000c9'), '42501', 'owner of workspace A cannot edit a HUB of workspace B');
select pg_temp.denied(format('select public.archive_hub(%L,%L)', :'other_ws', '6c300000-0000-0000-0000-0000000000c9'), '42501', 'owner of workspace A cannot archive a HUB of workspace B');
select pg_temp.denied(format('select public.update_hub(%L,%L,''Hijack'')', :'ws', '6c300000-0000-0000-0000-0000000000c9'), 'CP404', 'a HUB id of workspace B is not found under workspace A');
select pg_temp.denied(format('select public.archive_hub(%L,%L)', :'ws', '6c300000-0000-0000-0000-0000000000c9'), 'CP404', 'archive with mismatched workspace/hub is not found');
select pg_temp.check_mode((select count(*) = 0 from public.hubs where id = '6c300000-0000-0000-0000-0000000000c9'), 'the HUB of workspace B is invisible to workspace A owner');

-- 7. Edit
select set_config('request.jwt.claim.sub', :'admin', false);
select public.update_hub(:'ws', :'hub_a', 'Tennis Pro', null);
select set_config('request.jwt.claim.sub', :'member', false);
select pg_temp.denied(format('select public.update_hub(%L,%L,''X'')', :'ws', :'hub_a'), '42501', 'a member cannot edit a HUB');
select pg_temp.denied(format('select public.archive_hub(%L,%L)', :'ws', :'hub_a'), '42501', 'a member cannot archive a HUB');
reset role;
select pg_temp.check_mode((select name = 'Tennis Pro' and description is null and slug = 'tennis' from public.hubs where id = :'hub_a')
  and (select name = 'Tennis Pro' from public.content_projects where id = :'proj_a'), 'edit changes name/description only (slug stable) and keeps the project in sync');

-- 8. Inert guard: the existing automation RPCs cannot switch an inert HUB on
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,%L,''semi'',40)', :'ws', :'proj_a', :'channel'), '42501', 'inert HUB cannot be set to Semi');
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,%L,''auto'',40)', :'ws', :'proj_a', :'channel'), '42501', 'inert HUB cannot be set to Auto');
reset role;
select pg_temp.check_mode(not exists (select 1 from contentpilot_private.sports_automation_modes where project_id = :'proj_a')
  and not exists (select 1 from contentpilot_private.sports_auto_publish_windows where project_id = :'proj_a'), 'refused attempts left no mode row and no auto window');
select pg_temp.denied(format('insert into contentpilot_private.sports_auto_publish_windows (workspace_id,project_id,destination_id,starts_at,ends_at) values (%L,%L,%L,now(),now()+interval ''1 hour'')', :'ws', :'proj_a', :'channel'), '42501', 'inert HUB cannot get an auto-publish window');
select pg_temp.check_mode(not exists (select 1 from public.sports_news_items where project_id = :'proj_a'), 'no news items for an inert HUB');

-- 9. Archive keeps data, blocks new operations
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select public.archive_hub(:'ws', :'hub_b');
select public.archive_hub(:'ws', :'hub_b');
select pg_temp.denied(format('select public.update_hub(%L,%L,''Again'')', :'ws', :'hub_b'), '22023', 'archived HUB cannot be edited');
select pg_temp.check_mode((select count(*) = 1 from public.hubs where id = :'hub_b' and status = 'archived'), 'owner/admin still see the archived HUB');
select set_config('request.jwt.claim.sub', :'member', false);
select pg_temp.check_mode((select count(*) = 0 from public.hubs where id = :'hub_b'), 'a member no longer sees the archived HUB');
reset role;
select pg_temp.check_mode(exists (select 1 from public.content_projects p join public.hubs h on (h.workspace_id, h.project_id) = (p.workspace_id, p.id)
  where h.id = :'hub_b' and p.archived_at is not null), 'archive keeps the HUB and project rows (archived, not deleted)');
select h.project_id as proj_b from public.hubs h where h.id = :'hub_b' \gset
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.set_sports_automation_mode(%L,%L,%L,''off'',40)', :'ws', :'proj_b', :'channel'), '22023', 'archived HUB refuses new operations through the existing guard');
select pg_temp.denied(format('insert into public.content_posts (workspace_id, project_id, title) values (%L,%L,''x'')', :'ws', :'proj_b'), '42501', 'archived HUB project refuses new posts');
select pg_temp.denied(format('delete from public.hubs where id = %L', :'hub_b'), '42501', 'HUBs cannot be deleted');

-- 10. Existing Football HUB is protected and unchanged
reset role;
select pg_temp.check_mode(exists (select 1 from public.hubs where project_id = 'c3100000-0000-0000-0000-000000000001'), 'fixture: legacy Football HUB present');
select h.id as football_hub from public.hubs h where h.project_id = 'c3100000-0000-0000-0000-000000000001' \gset
select pg_temp.check_mode(true, 'football hub id resolved');
select pg_temp.check_mode(not exists (select 1 from public.hubs where status = 'archived' and not inert), 'no live HUB can be archived (constraint)');
select pg_temp.denied(format('update public.hubs set status = ''archived'', archived_at = now() where id = %L', :'football_hub'), '23514', 'constraint refuses archiving a non-inert HUB');
select pg_temp.check_mode((select to_jsonb(m) - 'updated_at' from contentpilot_private.sports_automation_modes m where project_id = :'football_project') is not distinct from (select gate from cp03_before), 'Football gate row is untouched by CP03');

-- 11. The existing Football HUB cannot be archived through the RPC either
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003c1', false);
select pg_temp.denied(format('select public.archive_hub(%L,%L)', 'c3000000-0000-0000-0000-000000000001', :'football_hub'), '22023', 'the existing Football HUB cannot be archived (RPC)');
reset role;

-- 12. Inert guard beyond modes/windows: legacy RSS / scoring / run writers and project archive state (CP03 follow-up)
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.add_sports_rss_source(%L,%L,''Feed'',''Sec'',''https://example.test/rss'',''476e956d'')', :'ws', :'proj_a'), '42501', 'legacy RSS RPC cannot add a source to an inert HUB');
select pg_temp.denied(format('select public.set_sports_news_scoring_config(%L,%L,7.0,30,25,25,20,''highest'')', :'ws', :'proj_a'), '42501', 'legacy scoring RPC cannot configure an inert HUB');
select pg_temp.denied(format('update public.content_projects set archived_at = null where id = %L', :'proj_b'), '42501', 'archived HUB project cannot be restored by a direct project update');
select pg_temp.denied(format('update public.content_projects set archived_at = now() where id = %L', :'proj_a'), '42501', 'active HUB project cannot be archived by a direct project update');
reset role;
select pg_temp.denied(format('insert into contentpilot_private.sports_automation_runs (workspace_id, project_id, kind, configured_mode, stage) values (%L,%L,''scan'',''off'',''started'')', :'ws', :'proj_a'), '42501', 'worker run cannot target an inert HUB');
select pg_temp.check_mode(not exists (select 1 from contentpilot_private.sports_rss_sources where project_id in (:'proj_a', :'proj_b'))
  and not exists (select 1 from public.sports_news_scoring_configs where project_id in (:'proj_a', :'proj_b'))
  and not exists (select 1 from contentpilot_private.sports_automation_runs where project_id in (:'proj_a', :'proj_b'))
  and (select archived_at is null from public.content_projects where id = :'proj_a')
  and (select archived_at is not null from public.content_projects where id = :'proj_b'), 'refused attempts left no RSS/scoring/run rows and project archive state intact');
-- 12b. Legacy Football HUB project: archive state stays consistent with its active, protected HUB (follow-up migration)
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003c1', false);
select pg_temp.denied(format('update public.content_projects set archived_at = now() where id = %L', 'c3100000-0000-0000-0000-000000000001'), '42501', 'Football HUB project cannot be archived directly (would silently stop it)');
reset role;
select pg_temp.check_mode((select archived_at is null from public.content_projects where id = 'c3100000-0000-0000-0000-000000000001')
  and exists (select 1 from public.hubs where project_id = 'c3100000-0000-0000-0000-000000000001' and status = 'active' and not inert), 'refused attempt left the Football project and its HUB active');
-- Pre-existing archived project registered as an active Football HUB (the migration never mutates it): explicit handling.
-- The existing BEFORE INSERT trigger always resets archived_at to NULL; archive before registering the HUB.
insert into public.content_projects (id, workspace_id, name) values ('c3100000-0000-0000-0000-0000000000a1', 'c3000000-0000-0000-0000-000000000001', 'Legacy archived football');
update public.content_projects set archived_at = now() where id = 'c3100000-0000-0000-0000-0000000000a1';
select pg_temp.check_mode((select archived_at is not null from public.content_projects where id = 'c3100000-0000-0000-0000-0000000000a1'), 'fixture: legacy project is archived before HUB registration');
insert into public.hubs (workspace_id, project_id, name, slug, inert) values ('c3000000-0000-0000-0000-000000000001', 'c3100000-0000-0000-0000-0000000000a1', 'Legacy archived football', 'football-legacy-archived', false);
update public.content_projects set name = 'Legacy archived football 2' where id = 'c3100000-0000-0000-0000-0000000000a1';
select pg_temp.check_mode((select archived_at is not null from public.content_projects where id = 'c3100000-0000-0000-0000-0000000000a1'), 'unrelated edits leave a pre-existing archived Football project untouched');
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003c1', false);
update public.content_projects set archived_at = null where id = 'c3100000-0000-0000-0000-0000000000a1';
select pg_temp.denied(format('update public.content_projects set archived_at = now() where id = %L', 'c3100000-0000-0000-0000-0000000000a1'), '42501', 'a restored Football project cannot be archived again directly');
reset role;
select pg_temp.check_mode((select archived_at is null from public.content_projects where id = 'c3100000-0000-0000-0000-0000000000a1'), 'Owner/Admin can restore a pre-existing archived Football project (consistent with its active HUB)');
-- Football (non-inert) behaviour is unchanged: the same writers still work for it.
insert into contentpilot_private.sports_rss_sources (workspace_id, project_id, kind, feed_key, name, section, url, status)
values ('c3000000-0000-0000-0000-000000000001', 'c3100000-0000-0000-0000-000000000001', 'custom', 'fc2d4c4a', 'Feed', 'Sec', 'https://example.test/football', 'active');
select pg_temp.check_mode(true, 'Football HUB project can still own RSS sources');
update public.content_projects set archived_at = now() where id = 'c3100000-0000-0000-0000-000000000002';
update public.content_projects set archived_at = null where id = 'c3100000-0000-0000-0000-000000000002';
select pg_temp.check_mode(true, 'projects without a HUB can still be archived/restored directly (legacy Content Studio unchanged)');

-- 13. Workspace-level cap (50) is enforced under the owner role
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
do $$ begin
  for i in 1..48 loop perform public.create_hub('6c000000-0000-0000-0000-000000000001', 'Cap ' || i, 'cap-' || i); end loop;
end $$;
select pg_temp.denied(format('select public.create_hub(%L,''One too many'',''too-many'')', :'ws'), '54000', 'the 51st HUB of a workspace is refused');
reset role;
