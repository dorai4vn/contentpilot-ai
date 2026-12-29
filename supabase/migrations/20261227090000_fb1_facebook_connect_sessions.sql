-- Facebook Connect FB1 (#203, design docs/architecture/FACEBOOK_CONNECT_DESIGN.md §3.3): pending "pick your Pages" session
-- between the OAuth callback and "Thêm vào HUB". Holds the Page list (no secrets) and the Page tokens ENCRYPTED by the app
-- (crypto.ts, its own AAD prefix). No direct table access for any API role; only the three SECURITY DEFINER RPCs below.
--  * create_facebook_connect_session (HUB manager): validates the Page list, drops the caller's earlier session for the HUB
--    and every expired session of the HUB, then stores a new one (30 min).
--  * read_facebook_connect_session (HUB manager, creator only, not expired): Page list + ciphertext.
--  * consume_facebook_connect_session (HUB manager, creator only): deletes it; true when a row was deleted.
-- The DB enforces the Page-list SHAPE only; that `name` holds a Page name and never a token is the app's job (FB2, unit-tested).
-- Expired sessions are purged per HUB on the next create; at most one live row per user and HUB, so leftovers stay bounded.
begin;

create table contentpilot_private.facebook_connect_sessions (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  hub_id       uuid not null,
  created_by   uuid not null references auth.users (id) on delete cascade,
  -- [{page_id, name, eligible, reason}] only: never a token
  pages        jsonb not null check (jsonb_typeof(pages) = 'array' and jsonb_array_length(pages) <= 100),
  key_id       text not null check (key_id ~ '^[a-z0-9]{4,32}$'),
  ciphertext   text not null check (char_length(ciphertext) between 40 and 262144),
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '30 minutes',
  constraint facebook_connect_sessions_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete cascade
);
create index facebook_connect_sessions_hub_idx on contentpilot_private.facebook_connect_sessions (workspace_id, hub_id, created_by);
alter table contentpilot_private.facebook_connect_sessions enable row level security;
revoke all on table contentpilot_private.facebook_connect_sessions from public, anon, authenticated, service_role;

create function public.create_facebook_connect_session(p_workspace_id uuid, p_hub_id uuid, p_pages jsonb, p_key_id text, p_ciphertext text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_key_id is null or p_key_id !~ '^[a-z0-9]{4,32}$' or p_ciphertext is null or char_length(p_ciphertext) not between 40 and 262144
     or jsonb_typeof(p_pages) is distinct from 'array' then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  -- Each element: exactly {page_id, name, eligible, reason}; eligible=true <=> reason is JSON null. CASE fixes the evaluation
  -- order (no array/object function on a non-object) and coalesce turns any NULL comparison into a refusal.
  if jsonb_array_length(p_pages) > 100
     or exists (select 1 from jsonb_array_elements(p_pages) e(p)
                 where case when jsonb_typeof(e.p) is distinct from 'object' then true
                       else not coalesce(
                         (select array_agg(k order by k) from jsonb_object_keys(e.p) k) = array['eligible', 'name', 'page_id', 'reason']
                         and jsonb_typeof(e.p -> 'page_id') = 'string' and (e.p ->> 'page_id') ~ '^[0-9]{5,25}$'
                         and jsonb_typeof(e.p -> 'name') = 'string' and char_length(e.p ->> 'name') between 1 and 200
                         and jsonb_typeof(e.p -> 'eligible') = 'boolean'
                         and case when (e.p -> 'eligible') = 'true'::jsonb then (e.p -> 'reason') = 'null'::jsonb
                                  else jsonb_typeof(e.p -> 'reason') = 'string'
                                       and (e.p ->> 'reason') in ('token_invalid', 'scope_missing', 'page_task_missing') end,
                         false) end)
     or (select count(distinct e.p ->> 'page_id') from jsonb_array_elements(p_pages) e(p)) <> jsonb_array_length(p_pages) then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  delete from contentpilot_private.facebook_connect_sessions s
   where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) and (s.created_by = (select auth.uid()) or s.expires_at <= now());
  insert into contentpilot_private.facebook_connect_sessions (workspace_id, hub_id, created_by, pages, key_id, ciphertext)
  values (p_workspace_id, p_hub_id, (select auth.uid()), p_pages, p_key_id, p_ciphertext) returning id into v_id;
  return v_id;
end $$;

create function public.read_facebook_connect_session(p_workspace_id uuid, p_hub_id uuid, p_session_id uuid)
returns table (pages jsonb, key_id text, ciphertext text, expires_at timestamptz) language plpgsql stable security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  return query select s.pages, s.key_id, s.ciphertext, s.expires_at from contentpilot_private.facebook_connect_sessions s
   where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_session_id)
     and s.created_by = (select auth.uid()) and s.expires_at > now();
end $$;

create function public.consume_facebook_connect_session(p_workspace_id uuid, p_hub_id uuid, p_session_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  delete from contentpilot_private.facebook_connect_sessions s
   where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_session_id) and s.created_by = (select auth.uid());
  return found;
end $$;

revoke all on function public.create_facebook_connect_session(uuid, uuid, jsonb, text, text),
  public.read_facebook_connect_session(uuid, uuid, uuid), public.consume_facebook_connect_session(uuid, uuid, uuid)
  from public, anon, service_role;
grant execute on function public.create_facebook_connect_session(uuid, uuid, jsonb, text, text),
  public.read_facebook_connect_session(uuid, uuid, uuid), public.consume_facebook_connect_session(uuid, uuid, uuid)
  to authenticated;
commit;
