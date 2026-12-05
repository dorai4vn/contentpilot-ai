-- Manual recovery for CP02.1 (NOT in supabase/migrations: never applied automatically). Run only on the DB where the
-- up migration was applied. Effect: custom sources and built-in disable flags are lost (history of scans/news is
-- untouched: it never references this table). PREFER the non-destructive path: deploy the previous code first and keep the
-- table (custom configs preserved). The worker falls back to the 11 built-in feeds ONLY when the RPC is explicitly missing
-- (PGRST202/42883, i.e. after this script); any other read error aborts the scan (fail closed).
begin;
drop function if exists public.set_sports_rss_source_status(uuid,uuid,text,text,text);
drop function if exists public.update_sports_rss_source(uuid,uuid,text,integer,text,text,text,text);
drop function if exists public.add_sports_rss_source(uuid,uuid,text,text,text,text);
drop function if exists public.list_sports_rss_sources(uuid,uuid);
drop function if exists contentpilot_private.assert_rss_manager(uuid,uuid);
drop function if exists contentpilot_private.assert_not_builtin_url(text);
drop function if exists contentpilot_private.rss_canonical_url(text);
drop function if exists contentpilot_private.rss_builtin_keys();
drop function if exists contentpilot_private.rss_builtin_urls();
drop function if exists contentpilot_private.rss_feed_key(text);
drop table if exists contentpilot_private.sports_rss_sources;
commit;
