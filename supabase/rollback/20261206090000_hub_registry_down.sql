-- Manual recovery for CP03 (NOT in supabase/migrations: never applied automatically). Removes only the HUB registry,
-- its RPCs and the inert guards. content_projects, posts and every Football/automation record are untouched (the registry
-- never owned data). Archived HUB projects stay archived (restore them from Content Studio if wanted).
-- PREFER the non-destructive path: deploy the previous code first; the unused table is harmless.
begin;
drop trigger if exists guard_inert_hub_project on public.content_projects;
drop trigger if exists guard_inert_hub_scope on contentpilot_private.sports_automation_runs;
drop trigger if exists guard_inert_hub_scope on public.sports_news_scoring_configs;
drop trigger if exists guard_inert_hub_scope on contentpilot_private.sports_rss_sources;
drop function if exists contentpilot_private.guard_inert_hub_project();
drop function if exists contentpilot_private.guard_inert_hub_scope();
drop trigger if exists guard_inert_hub on contentpilot_private.sports_auto_publish_windows;
drop trigger if exists guard_inert_hub on contentpilot_private.sports_automation_modes;
drop function if exists contentpilot_private.guard_inert_hub();
drop function if exists public.archive_hub(uuid, uuid);
drop function if exists public.update_hub(uuid, uuid, text, text);
drop function if exists public.create_hub(uuid, text, text, text);
drop table if exists public.hubs;
commit;
