-- Manual recovery for CP02.1 (NOT in supabase/migrations: never applied automatically). Run only on the DB where the
-- up migration was applied. Effect: custom sources and built-in disable flags are lost (history of scans/news is
-- untouched: it never references this table). Deploy code that falls back to the 11 built-in feeds (it does on RPC error).
begin;
drop function if exists public.set_sports_rss_source_status(uuid,uuid,text,text,text);
drop function if exists public.update_sports_rss_source(uuid,uuid,text,integer,text,text,text,text);
drop function if exists public.add_sports_rss_source(uuid,uuid,text,text,text,text);
drop function if exists public.list_sports_rss_sources(uuid,uuid);
drop function if exists contentpilot_private.assert_rss_manager(uuid,uuid);
drop function if exists contentpilot_private.rss_feed_key(text);
drop table if exists contentpilot_private.sports_rss_sources;
commit;
