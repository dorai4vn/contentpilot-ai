-- Synthetic, deterministic-shape data (disposable DB only). Triggers/FKs bypassed for speed (replica role, postgres superuser).
set session_replication_role = replica;
-- v4: minutes between consecutive rows (default 7 = sparse, ~58 days for 12k rows; use 3 for the dense ~25-day variant).
\if :{?step}
\else
\set step 7
\endif
\set ws '7c000000-0000-0000-0000-000000000001'
\set ws2 '7c000000-0000-0000-0000-000000000002'
\set user '7c000000-0000-0000-0000-0000000000a1'
\set p1 '7c100000-0000-0000-0000-000000000001'
\set p2 '7c100000-0000-0000-0000-000000000002'
\set p3 '7c100000-0000-0000-0000-000000000003'
insert into auth.users (id, email) values (:'user', 'bench@example.test'), ('7c000000-0000-0000-0000-0000000000a2', 'other@example.test');
insert into public.workspaces (id, name, created_by) values (:'ws', 'Bench', :'user'), (:'ws2', 'Other', '7c000000-0000-0000-0000-0000000000a2');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'user', 'owner');
insert into public.content_projects (id, workspace_id, name) values (:'p1', :'ws', 'Football HUB'), (:'p2', :'ws', 'Second'), (:'p3', :'ws2', 'Other HUB');

-- ~24 KB incompressible base64 pool standing in for stored original photos (production allows up to 2 MB each).
create temp table photo_pool as
  select g as n, (select string_agg(md5(random()::text || g::text || k::text), '') from generate_series(1, 750) k) as b64 from generate_series(1, 20) g;

-- 12,000 rows in the benchmark workspace (+2,000 in another tenant). Spread over 60 days, scores 3.0-9.9.
create temp table src as
  select g,
         case when g <= 12000 then :'ws'::uuid else :'ws2'::uuid end as ws,
         case when g > 12000 then :'p3'::uuid when g % 10 = 0 then :'p2'::uuid else :'p1'::uuid end as project,
         (array['https://bongda24h.vn','https://bongda.com.vn','https://thethao247.vn','https://tuoitre.vn','https://thanhnien.vn'])[1 + g % 5] as origin,
         gen_random_uuid() as post_id,
         now() - (g * :step * interval '1 minute') - (random() * interval '5 minutes') as created_at,
         round((3 + random() * 6.9)::numeric, 1) as score,
         (g % 10 < 6) as with_image
  from generate_series(1, 14000) g;

insert into public.content_posts (id, workspace_id, project_id, title, body)
  select post_id, ws, project, 'Bài ' || g, '' from src;

insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score, post_id, image_base64, assessment, event_key, cluster_key, created_at)
  select ws, project, origin || '/tin-' || g || '.htm', md5('h' || g) || md5('k' || g), score, post_id,
         case when with_image then (select b64 from photo_pool where n = 1 + g % 20) end,
         jsonb_build_object('title', 'Tin bóng đá số ' || g || case when g % 7 = 0 then ' Nam Định gặp CAHN' else '' end,
           'reason', 'Tổng hợp', 'rubricVersion', 'sports-v2', 'decision', 'threshold_met', 'threshold', 7,
           'components', jsonb_build_object('playerPopularity', 6, 'eventImportance', 7, 'reach', 6, 'freshness', 5.5)),
         case when g % 4 = 0 then md5('e' || (g / 2)) || md5('f' || (g / 2)) end,
         md5('c' || (g / 3)) || md5('d' || (g / 3)), created_at
  from src;

-- Publication records for ~40% of posts: a request per post; deliveries for the approved ones.
insert into public.publishing_destinations (id, workspace_id, kind, name, target_ref)
  values ('7c200000-0000-0000-0000-000000000001', :'ws', 'telegram', 'Bench', '-100123456789');
insert into public.content_publish_requests (id, workspace_id, post_id, post_version, status, request_source, requested_at, expires_at, decided_at, destination_id)
  select gen_random_uuid(), ws, post_id, 1,
         (array['pending','approved','approved','rejected'])[1 + g % 4]::public.publish_request_status, 'user'::public.content_change_source,
         created_at, created_at + interval '7 days', case when g % 4 = 0 then null else created_at + interval '1 minute' end,
         '7c200000-0000-0000-0000-000000000001'
  from src where ws = :'ws' and g % 5 < 2;
insert into public.publish_deliveries (workspace_id, request_id, destination_id, post_id, post_version, status, idempotency_key, completed_at)
  select r.workspace_id, r.id, r.destination_id, r.post_id, 1, case when random() < .1 then 'failed' else 'succeeded' end, 'bench-' || r.id, now()
  from public.content_publish_requests r where r.status = 'approved';

-- Dedup history: ~4,000 decisions.
insert into public.sports_news_event_matches (workspace_id, project_id, source_url, headline_key, decision, event_key, matched_event_key, reasons, evidence, created_at)
  select :'ws', :'p1', 'https://dup.example/' || g, md5('dh' || g) || md5('dk' || g), case when g % 3 = 0 then 'follow_up' else 'duplicate' end,
         md5('x' || g) || md5('y' || g), (select i.event_key from public.sports_news_items i where i.event_key is not null and i.workspace_id = :'ws' order by i.created_at desc offset (g % 2000) limit 1),
         '[{"code":"same_team_pair"}]', '{"matchedTitle":"x"}', now() - g * interval '3 minutes'
  from generate_series(1, 4000) g;
analyze;
