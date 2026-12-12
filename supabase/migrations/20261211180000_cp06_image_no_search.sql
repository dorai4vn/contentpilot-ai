-- CP06: owner decision 2026-12-11 removed the Internet Search Fallback. Originals come only from the publisher RSS item or the original article.
-- Additive tightening (engine-only, default-Off table): no cv_image_assets row may carry source_kind 'search'.
-- Rollback: supabase/rollback/20261211180000_cp06_image_no_search_down.sql
begin;
alter table public.cv_image_assets add constraint cv_image_assets_no_search check (source_kind in ('rss', 'article'));
commit;
