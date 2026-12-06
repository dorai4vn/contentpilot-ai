-- CP03: data that exists BEFORE the HUB registry migration. A project with sports automation data (the Football HUB) and a
-- plain Content Studio project. Only the former must be backfilled as a (non-inert) HUB.
\set ON_ERROR_STOP on
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000003c1', 'cp03-owner@example.test');
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003c1', false);
insert into public.workspaces (id, name) values ('c3000000-0000-0000-0000-000000000001', 'CP03 WS');
insert into public.content_projects (id, workspace_id, name) values
  ('c3100000-0000-0000-0000-000000000001', 'c3000000-0000-0000-0000-000000000001', 'Football legacy'),
  ('c3100000-0000-0000-0000-000000000002', 'c3000000-0000-0000-0000-000000000001', 'Studio only');
reset role;
-- bypass the Off-gate trigger for the fixture only (a legacy row that pre-dates it)
set session_replication_role = replica;
insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score)
values ('c3000000-0000-0000-0000-000000000001', 'c3100000-0000-0000-0000-000000000001', 'https://example.test/a', repeat('a', 64), 7.0);
set session_replication_role = origin;
