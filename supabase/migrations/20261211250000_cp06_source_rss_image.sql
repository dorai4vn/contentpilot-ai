-- CP06: RSS image URL pinned to the immutable source revision (write-once side table; cv_source_revisions and every existing RPC signature stay untouched).
--  pin_source_rss_image : engine-only, Off-gated. Same (revision, url) = idempotent retry; a different url (or NULL vs url) for that revision = CP602 conflict.
--  get_source_rss_image : engine-only read for the selection's LATEST pinned source revision (the same revision get_image_completion_inputs returns).
-- No row = "not pinned" (acquisition then tries the original article only); a row with NULL = the feed item had no image. The URL still passes the TS host
-- policy and full decode in acquireStoryOriginal; the original article URL is cv_source_revisions.source_url. Rollback: supabase/rollback/20261211250000_cp06_source_rss_image_down.sql
begin;

create table public.cv_source_images (
  workspace_id  uuid not null,
  hub_id        uuid not null,
  story_id      uuid not null,
  revision      integer not null,
  rss_image_url text check (rss_image_url ~ '^https://[^/@[:space:]]+(/[^[:space:]]*)?$' and char_length(rss_image_url) <= 2048),
  created_at    timestamptz not null default now(),
  primary key (story_id, revision),
  constraint cv_source_images_revision_fkey foreign key (workspace_id, hub_id, story_id, revision)
    references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict
);
create trigger cv_source_images_immutable before update or delete on public.cv_source_images for each row execute function contentpilot_private.refuse_change();
create trigger cv_source_images_no_truncate before truncate on public.cv_source_images for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_source_images enable row level security;
revoke all on table public.cv_source_images from public, anon, authenticated, service_role;
grant select on table public.cv_source_images to authenticated;
create policy "HUB viewers read cv_source_images" on public.cv_source_images for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

create function public.pin_source_rss_image(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_revision integer, p_rss_image_url text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_url text; v_found boolean;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0)); -- same lock as append_source_revision
  if not exists (select 1 from public.cv_source_revisions r where (r.workspace_id, r.hub_id, r.story_id, r.revision) = (p_workspace_id, p_hub_id, p_story_id, p_revision)) then
    raise exception 'Source revision not found' using errcode = 'CP404';
  end if;
  select i.rss_image_url, true into v_url, v_found from public.cv_source_images i where (i.story_id, i.revision) = (p_story_id, p_revision);
  if v_found then
    if v_url is distinct from p_rss_image_url then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
    return;
  end if;
  insert into public.cv_source_images (workspace_id, hub_id, story_id, revision, rss_image_url) values (p_workspace_id, p_hub_id, p_story_id, p_revision, p_rss_image_url);
end $$;

create function public.get_source_rss_image(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.cv_selections; v_rev integer;
begin
  select * into s from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  select ss.source_revision into v_rev from public.cv_selection_sources ss where ss.selection_id = s.id order by ss.source_revision desc limit 1;
  return jsonb_build_object('revision', v_rev,
    'pinned', exists (select 1 from public.cv_source_images i where (i.story_id, i.revision) = (s.story_id, v_rev)),
    'rss_image_url', (select i.rss_image_url from public.cv_source_images i where (i.story_id, i.revision) = (s.story_id, v_rev)));
end $$;

revoke all on function public.pin_source_rss_image(uuid, uuid, uuid, integer, text), public.get_source_rss_image(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.pin_source_rss_image(uuid, uuid, uuid, integer, text), public.get_source_rss_image(uuid, uuid, uuid) to contentpilot_cp06_engine;
commit;
