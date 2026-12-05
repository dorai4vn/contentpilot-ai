-- CP02.1: RSS Source Management (owner-approved; additive only).
--  * The 11 built-in feeds stay in code (src/lib/sports-news/sources.ts) and are scanned exactly as before.
--    A row of kind 'builtin' exists ONLY to disable/re-enable one built-in feed (identified by its feed_key); built-ins
--    can never be edited or archived. A row of kind 'custom' is an owner/admin-added feed (https only, bounded count).
--  * Archive keeps the row (and every historical run/news record that references the feed_key). Nothing is deleted.
--  * The scan gate, cadence, quota, per-scan cap, Off default and Emergency Stop are NOT touched: no existing function is
--    replaced. Sources are read by the existing worker at scan time, so a change applies to the next auto scan only.
--  * Total feeds per scan <= 20 (the FN12 run-feed table allows feed_index 0..19): 11 built-in + at most 9 custom
--    (non-archived) sources.
--  * Access: private table (RLS on, no grants); writes only through SECURITY DEFINER RPCs that check Owner/Admin;
--    reads through a member-only RPC (the worker is a workspace member). Cross-tenant access is rejected.
-- Rollback (nothing else depends on it): see supabase/rollback/20261205090000_rss_source_management_down.sql.
begin;

create table contentpilot_private.sports_rss_sources (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  project_id uuid not null,
  kind text not null check (kind in ('builtin', 'custom')),
  feed_key text not null check (feed_key ~ '^[a-f0-9]{8}$'),
  name text check (name is null or (char_length(name) between 1 and 60 and name = btrim(name))),
  section text check (section is null or (char_length(section) between 1 and 60 and section = btrim(section))),
  url text check (url is null or (char_length(url) <= 200 and url ~ '^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(/[!-~]*)?$' and url !~ '[#@]')),
  status text not null check (status in ('active', 'disabled', 'archived')),
  version integer not null default 1,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  archived_at timestamptz,
  check ((kind = 'custom' and name is not null and url is not null and status in ('active','disabled','archived'))
      or (kind = 'builtin' and name is null and section is null and url is null and status in ('active','disabled'))),
  check ((status = 'archived') = (archived_at is not null))
);
create unique index sports_rss_sources_key on contentpilot_private.sports_rss_sources(workspace_id, project_id, feed_key) where status <> 'archived';
create unique index sports_rss_sources_url on contentpilot_private.sports_rss_sources(workspace_id, project_id, url) where status <> 'archived' and url is not null;
create index sports_rss_sources_scope on contentpilot_private.sports_rss_sources(workspace_id, project_id);

alter table contentpilot_private.sports_rss_sources enable row level security;
revoke all on contentpilot_private.sports_rss_sources from public, anon, authenticated, service_role;

-- Same FNV-1a 32-bit as feedKey() in src/lib/sports-news/sources.ts. The database derives the key itself, so a direct RPC
-- call can never forge a feed_key that differs from the URL it identifies (URLs are ASCII-only: see the url check).
create function contentpilot_private.rss_feed_key(p_url text)
returns text language plpgsql immutable set search_path = '' as $$
declare h bigint := 2166136261; b bytea := convert_to(p_url, 'UTF8'); i integer;
begin
  for i in 0 .. length(b) - 1 loop
    h := ((h # get_byte(b, i)::bigint) * 16777619) & 4294967295;
  end loop;
  return lpad(to_hex(h), 8, '0');
end
$$;

-- The 11 built-in feed URLs, mirrored from sportsFeeds in src/lib/sports-news/sources.ts (a unit test asserts parity).
-- The database derives built-in keys from these itself and never trusts a caller-supplied list.
create function contentpilot_private.rss_builtin_urls()
returns text[] language sql immutable set search_path = '' as $$
  select array[
    'https://bongda24h.vn/RSS/488.rss',
    'https://bongda24h.vn/RSS/172.rss',
    'https://bongda24h.vn/RSS/168.rss',
    'https://bongda24h.vn/RSS/1.rss',
    'https://bongda.com.vn/feed.rss',
    'https://thethao247.vn/ngoai-hang-anh-c8.rss',
    'https://thethao247.vn/cup-c1-c13.rss',
    'https://thethao247.vn/bong-da-quoc-te-c2.rss',
    'https://thethao247.vn/bong-da-viet-nam-c1.rss',
    'https://tuoitre.vn/rss/the-thao.rss',
    'https://thanhnien.vn/rss/the-thao.rss'
  ]::text[]
$$;

create function contentpilot_private.rss_builtin_keys()
returns text[] language sql immutable set search_path = '' as $$
  select array_agg(k order by k) from (select contentpilot_private.rss_feed_key(u) k from unnest(contentpilot_private.rss_builtin_urls()) u) q
$$;

-- Canonical form for collision checks: lower-case, query stripped, trailing slashes removed.
create function contentpilot_private.rss_canonical_url(p_url text)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(lower(split_part(p_url, '?', 1)), '/+$', '')
$$;

create function contentpilot_private.assert_not_builtin_url(p_url text)
returns void language plpgsql immutable set search_path = '' as $$
begin
  if contentpilot_private.rss_feed_key(p_url) = any(contentpilot_private.rss_builtin_keys())
     or contentpilot_private.rss_canonical_url(p_url) = any(select contentpilot_private.rss_canonical_url(u) from unnest(contentpilot_private.rss_builtin_urls()) u) then
    raise exception 'URL is already a built-in source' using errcode = '23505';
  end if;
end
$$;

create function public.list_sports_rss_sources(p_workspace_id uuid, p_project_id uuid)
returns table(kind text, feed_key text, name text, section text, url text, status text, version integer, updated_at timestamptz)
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_workspace_member(p_workspace_id) then
    raise exception 'Workspace access denied' using errcode = '42501';
  end if;
  return query select s.kind, s.feed_key, s.name, s.section, s.url, s.status, s.version, s.updated_at
    from contentpilot_private.sports_rss_sources s
    where (s.workspace_id, s.project_id) = (p_workspace_id, p_project_id)
    -- non-archived rows (<= 20 by construction) always come first, so archived history can never crowd them out of the limit
    order by (s.status = 'archived'), s.created_at, s.id limit 100;
end
$$;

create function contentpilot_private.assert_rss_manager(p_workspace_id uuid, p_project_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_workspace_role(p_workspace_id, array['owner','admin']::public.workspace_role[]) then
    raise exception 'Only Owner/Admin can manage RSS sources' using errcode = '42501';
  end if;
  if not exists (select 1 from public.content_projects p where p.id = p_project_id and p.workspace_id = p_workspace_id) then
    raise exception 'Project not found' using errcode = '42501';
  end if;
end
$$;

create function public.add_sports_rss_source(p_workspace_id uuid, p_project_id uuid, p_name text, p_section text, p_url text, p_feed_key text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform contentpilot_private.assert_rss_manager(p_workspace_id, p_project_id);
  if p_feed_key is distinct from contentpilot_private.rss_feed_key(p_url) then raise exception 'Invalid source key' using errcode = '22023'; end if;
  perform contentpilot_private.assert_not_builtin_url(p_url);
  -- serialise per scope so the count limit cannot be raced
  perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || p_project_id::text || 'rss', 0));
  if (select count(*) from contentpilot_private.sports_rss_sources s
        where (s.workspace_id, s.project_id) = (p_workspace_id, p_project_id) and s.kind = 'custom' and s.status <> 'archived') >= 9 then
    raise exception 'Source limit reached' using errcode = '54000';
  end if;
  insert into contentpilot_private.sports_rss_sources(workspace_id, project_id, kind, feed_key, name, section, url, status, created_by)
    values (p_workspace_id, p_project_id, 'custom', p_feed_key, p_name, nullif(p_section, ''), p_url, 'active', (select auth.uid()))
    returning id into v_id;
  return v_id;
end
$$;

-- Edit name/section/URL of a custom source (optimistic version check). A new URL gets a new feed_key; history of the old key stays.
create function public.update_sports_rss_source(p_workspace_id uuid, p_project_id uuid, p_feed_key text, p_expected_version integer,
  p_name text, p_section text, p_url text, p_new_feed_key text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_version integer;
begin
  perform contentpilot_private.assert_rss_manager(p_workspace_id, p_project_id);
  if p_new_feed_key is distinct from contentpilot_private.rss_feed_key(p_url) then raise exception 'Invalid source key' using errcode = '22023'; end if;
  perform contentpilot_private.assert_not_builtin_url(p_url);
  perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || p_project_id::text || 'rss', 0));
  update contentpilot_private.sports_rss_sources s
     set name = p_name, section = nullif(p_section, ''), url = p_url, feed_key = p_new_feed_key,
         version = s.version + 1, updated_at = clock_timestamp()
   where (s.workspace_id, s.project_id, s.feed_key) = (p_workspace_id, p_project_id, p_feed_key)
     and s.kind = 'custom' and s.status <> 'archived' and s.version = p_expected_version
   returning s.version into v_version;
  if v_version is null then raise exception 'Source not found or changed' using errcode = '40001'; end if;
  return v_version;
end
$$;

-- enable/disable (custom or built-in) and archive (custom only). p_kind says which catalogue the key belongs to.
create function public.set_sports_rss_source_status(p_workspace_id uuid, p_project_id uuid, p_kind text, p_feed_key text, p_status text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_version integer;
begin
  perform contentpilot_private.assert_rss_manager(p_workspace_id, p_project_id);
  if p_kind not in ('builtin','custom') or p_status not in ('active','disabled','archived') or (p_kind = 'builtin' and p_status = 'archived') then
    raise exception 'Invalid source change' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || p_project_id::text || 'rss', 0));
  if p_kind = 'builtin' then
    -- only keys derived from the 11 catalogue URLs are accepted: an arbitrary key can never occupy a slot (no junk rows)
    if p_feed_key is null or not (p_feed_key = any(contentpilot_private.rss_builtin_keys())) then
      raise exception 'Unknown built-in source' using errcode = '22023';
    end if;
    insert into contentpilot_private.sports_rss_sources(workspace_id, project_id, kind, feed_key, status, created_by)
      values (p_workspace_id, p_project_id, 'builtin', p_feed_key, p_status, (select auth.uid()))
      on conflict (workspace_id, project_id, feed_key) where status <> 'archived'
      do update set status = excluded.status, version = contentpilot_private.sports_rss_sources.version + 1, updated_at = clock_timestamp()
        where contentpilot_private.sports_rss_sources.kind = 'builtin'
      returning version into v_version;
  else
    update contentpilot_private.sports_rss_sources s
       set status = p_status, version = s.version + 1, updated_at = clock_timestamp(),
           archived_at = case when p_status = 'archived' then clock_timestamp() end
     where (s.workspace_id, s.project_id, s.feed_key) = (p_workspace_id, p_project_id, p_feed_key)
       and s.kind = 'custom' and s.status <> 'archived'
     returning s.version into v_version;
  end if;
  if v_version is null then raise exception 'Source not found' using errcode = '40001'; end if;
  return v_version;
end
$$;

revoke all on function contentpilot_private.assert_rss_manager(uuid,uuid) from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.rss_builtin_urls() from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.rss_builtin_keys() from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.rss_canonical_url(text) from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.assert_not_builtin_url(text) from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.rss_feed_key(text) from public, anon, authenticated, service_role;
revoke all on function public.list_sports_rss_sources(uuid,uuid) from public, anon, authenticated, service_role;
revoke all on function public.add_sports_rss_source(uuid,uuid,text,text,text,text) from public, anon, authenticated, service_role;
revoke all on function public.update_sports_rss_source(uuid,uuid,text,integer,text,text,text,text) from public, anon, authenticated, service_role;
revoke all on function public.set_sports_rss_source_status(uuid,uuid,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.list_sports_rss_sources(uuid,uuid) to authenticated;
grant execute on function public.add_sports_rss_source(uuid,uuid,text,text,text,text) to authenticated;
grant execute on function public.update_sports_rss_source(uuid,uuid,text,integer,text,text,text,text) to authenticated;
grant execute on function public.set_sports_rss_source_status(uuid,uuid,text,text,text) to authenticated;

commit;
