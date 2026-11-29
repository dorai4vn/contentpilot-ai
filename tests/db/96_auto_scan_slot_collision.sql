\set ON_ERROR_STOP on
-- FN11 hotfix: the persistent per-scan cap must count only deliveries of PERSISTENT windows. Legacy temporary windows
-- number their 2h slots 0..3; a small scan_seq used to collide with them and silently block every Auto claim.

create function pg_temp.check_slot(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.draft(p_url text) returns uuid language plpgsql as $$
declare v uuid;
begin
  select public.record_sports_news_assessment('6c000000-0000-0000-0000-000000000001', '6c100000-0000-0000-0000-000000000001',
    p_url, encode(sha256(convert_to('fn11hf' || p_url, 'UTF8')), 'hex'), 9, 'Tin ' || p_url, 'Caption', 'aW1hZ2U=', 'Test', array['60000000-0000-4000-8000-000000000080'::uuid],
    jsonb_build_object('publishedAt', clock_timestamp(), 'rubricVersion', 'sports-v2', 'decision', 'threshold_met')) into v;
  perform public.attest_sports_image('6c000000-0000-0000-0000-000000000001', v, 1, 'fn11-a3e.1', (select sha256(decode(i.image_base64,'base64')) from public.sports_news_items i where i.post_id = v));
  return v;
end $$;
grant execute on function pg_temp.draft(text) to public;
create function pg_temp.claim(p_post uuid) returns integer language sql as $$
  select count(*)::integer from public.claim_sports_auto_publish('6c000000-0000-0000-0000-000000000001', '6c100000-0000-0000-0000-000000000001', '60000000-0000-4000-8000-000000000080', p_post)
$$;
grant execute on function pg_temp.claim(uuid) to public;

\set ws '6c000000-0000-0000-0000-000000000001'
\set project '6c100000-0000-0000-0000-000000000001'
\set worker '00000000-0000-0000-0000-0000000006c3'
\set owner '00000000-0000-0000-0000-0000000006c1'
\set channel '60000000-0000-4000-8000-000000000080'

reset role;
update contentpilot_private.sports_auto_publish_deliveries set slot = slot + 1000000;
select count(*) as before_count from contentpilot_private.sports_auto_publish_deliveries d
  where (d.started_at at time zone 'Asia/Dubai')::date = (clock_timestamp() at time zone 'Asia/Dubai')::date \gset
select (:before_count + 10) as quota \gset
set role authenticated;
select set_config('request.jwt.claim.sub', :'owner', false);
select public.set_sports_automation_mode(:'ws', :'project', :'channel', 'auto', :quota) as v \gset
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.draft('https://tuoitre.vn/hf-old-1.htm') as old1 \gset
select pg_temp.draft('https://tuoitre.vn/hf-old-2.htm') as old2 \gset
select pg_temp.draft('https://tuoitre.vn/hf-new.htm') as newer \gset

reset role;
-- A legacy temporary window (non-persistent) that already delivered 2 posts in its slot 0, and a young scan_seq = 0.
insert into contentpilot_private.sports_auto_publish_windows(id, workspace_id, project_id, destination_id, starts_at, ends_at, persistent, max_per_slot, max_per_window, max_per_day)
  values ('f0000000-0000-4000-8000-0000000000aa', :'ws', :'project', :'channel', clock_timestamp() - interval '5 hours', clock_timestamp() - interval '1 hour', false, 3, 10, 10);
insert into contentpilot_private.sports_auto_publish_deliveries(window_id, request_id, slot, state, started_at)
  select 'f0000000-0000-4000-8000-0000000000aa', r.id, 0, 'succeeded', clock_timestamp() - interval '2 days'
  from public.content_publish_requests r where r.post_id in (:'old1', :'old2');
update contentpilot_private.sports_automation_modes set scan_seq = 0 where project_id = :'project';
update public.sports_news_items set manual_review_reason = 'unresolved_identity' where post_id = :'newer';

set role authenticated;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.check_slot(pg_temp.claim(:'newer') = 1,
  'a legacy temporary-window delivery in the same numeric slot never blocks a persistent Auto claim (unresolved_identity)');
