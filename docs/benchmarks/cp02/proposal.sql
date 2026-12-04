-- CP02 PROPOSAL ONLY — NOT in supabase/migrations. Additive indexes; apply to Production only after Owner approval.
-- Newest-first page for a workspace (deterministic tail = primary key columns; matches listNewsroom ORDER BY).
create index sports_news_items_ws_recent
  on public.sports_news_items (workspace_id, created_at desc, project_id desc, source_url desc);
-- Highest-score-first page.
create index sports_news_items_ws_score
  on public.sports_news_items (workspace_id, score desc, created_at desc, project_id desc, source_url desc);
-- Dedup history batch lookups (currently only (project_id, ...) indexes exist).
create index sports_news_event_matches_ws_matched
  on public.sports_news_event_matches (workspace_id, matched_event_key) where matched_event_key is not null;
create index sports_news_event_matches_ws_source
  on public.sports_news_event_matches (workspace_id, source_url);
-- Publication-state batch lookups by post.
create index content_publish_requests_post_idx on public.content_publish_requests (post_id);
create index publish_deliveries_post_idx on public.publish_deliveries (post_id);
analyze;
