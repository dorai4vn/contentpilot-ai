-- CP02 v3 PROPOSAL ONLY — NOT in supabase/migrations. The ONE additive index needed for the score sort (exact, deterministic, RLS unchanged).
-- Matches listNewsroom: project_id = <configured Football HUB project> ORDER BY score DESC, created_at DESC, project_id DESC, source_url DESC
-- (project_id is pinned by equality, so its ORDER BY term adds nothing and the index order satisfies the sort without a Sort node).
create index sports_news_items_project_score
  on public.sports_news_items (project_id, score desc, created_at desc, source_url desc);
analyze public.sports_news_items;
