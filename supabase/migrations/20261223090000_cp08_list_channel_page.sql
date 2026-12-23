-- CP08 Phase 7.1-C (issue #168): ONE additive, SELECT-only page RPC for Channel Automation. Every list predicate (search, platform, status, health, configured mode,
-- group membership, parent-stop) is applied in the database BEFORE the stable (name, id) order and the 50-row page (+1 lookahead row), so a filter never sees only the current page.
-- SECURITY INVOKER: the caller's own RLS on social_channels / cp08_channel_automation / cp08_stops / channel_group_members / channel_groups (HUB viewers) applies;
--   no table, index, role, RLS or grant change; no write, lock, mutation/precall/reservation call; cp08_authorize and the publishing pipeline are untouched.
-- Auth: signed-in user with public.hub_access_role(ws, hub) in ('manager','viewer'); anything else, and a group that is not in exactly (ws, hub), => uniform 42501.
--   Shape errors (page outside 1..500, unknown enum, q > 60 chars) => 22023, after the auth check.
-- Parent stop (HUB and group stops only; a channel-only stop is NOT part of it), same facts as cp08_effective_stop:
--   blocked     = HUB stop known active OR any member group stop known active (even if another scope is missing)
--   not_blocked = HUB stop known inactive AND every member group has a known inactive stop row (no membership => only the HUB counts)
--   unknown     = everything else (missing HUB row, member group without a stop row). Unknown is never treated as not blocked.
-- configured mode matches only channels that HAVE a stored config row with that mode (a missing row never matches). q is a literal, case-insensitive substring.
-- Returns up to 51 rows (page size 50 + one lookahead row the caller uses only for "has more"); minimal columns, no credential/ciphertext data.
-- Down: supabase/rollback/20261223090000_cp08_list_channel_page_down.sql (drops only this function).
begin;

create function public.cp08_list_channel_page(
  p_workspace_id uuid, p_hub_id uuid, p_page integer, p_q text default null, p_platform text default null, p_status text default null,
  p_health text default null, p_mode text default null, p_group_id uuid default null, p_parent_stop text default null)
returns table (id uuid, name text, platform text, status text, enabled boolean, credential_status text)
language plpgsql stable security invoker set search_path = '' as $$
declare v_role text; v_hub boolean; v_q text;
begin
  if (select auth.uid()) is null or p_workspace_id is null or p_hub_id is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_role := public.hub_access_role(p_workspace_id, p_hub_id);
  if v_role is null or v_role not in ('manager', 'viewer') then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_group_id is not null and not exists (select 1 from public.channel_groups g where g.workspace_id = p_workspace_id and g.hub_id = p_hub_id and g.id = p_group_id) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_page is null or p_page not between 1 and 500 or char_length(coalesce(p_q, '')) > 60
     or p_platform is not null and p_platform not in ('telegram', 'discord', 'facebook')
     or p_status is not null and p_status not in ('active', 'archived')
     or p_health is not null and p_health not in ('unknown', 'ok', 'degraded', 'failing')
     or p_mode is not null and p_mode not in ('off', 'semi', 'auto')
     or p_parent_stop is not null and p_parent_stop not in ('blocked', 'not_blocked', 'unknown') then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  v_q := nullif(replace(replace(replace(coalesce(p_q, ''), '\', '\\'), '%', '\%'), '_', '\_'), '');
  select s.active into v_hub from public.cp08_stops s where s.workspace_id = p_workspace_id and s.hub_id = p_hub_id and s.scope_kind = 'hub' and s.scope_id = p_hub_id;

  return query
  select c.id, c.name, c.platform, c.status, c.enabled, c.credential_status
    from public.social_channels c
   where c.workspace_id = p_workspace_id and c.hub_id = p_hub_id
     and (v_q is null or c.name ilike '%' || v_q || '%')
     and (p_platform is null or c.platform = p_platform)
     and (p_status is null or c.status = p_status)
     and (p_health is null or c.health_status = p_health)
     and (p_mode is null or exists (select 1 from public.cp08_channel_automation a where a.workspace_id = p_workspace_id and a.hub_id = p_hub_id and a.channel_id = c.id and a.configured_mode = p_mode))
     and (p_group_id is null or exists (select 1 from public.channel_group_members m where m.workspace_id = p_workspace_id and m.hub_id = p_hub_id and m.group_id = p_group_id and m.channel_id = c.id))
     and (p_parent_stop is null or case p_parent_stop
       when 'blocked' then v_hub is true or exists (
         select 1 from public.channel_group_members m join public.cp08_stops s on s.workspace_id = m.workspace_id and s.hub_id = m.hub_id and s.scope_kind = 'group' and s.scope_id = m.group_id
          where m.workspace_id = p_workspace_id and m.hub_id = p_hub_id and m.channel_id = c.id and s.active)
       when 'not_blocked' then v_hub is false and not exists (
         select 1 from public.channel_group_members m
          where m.workspace_id = p_workspace_id and m.hub_id = p_hub_id and m.channel_id = c.id
            and not exists (select 1 from public.cp08_stops s where s.workspace_id = m.workspace_id and s.hub_id = m.hub_id and s.scope_kind = 'group' and s.scope_id = m.group_id and s.active = false))
       else not (v_hub is true or exists (
         select 1 from public.channel_group_members m join public.cp08_stops s on s.workspace_id = m.workspace_id and s.hub_id = m.hub_id and s.scope_kind = 'group' and s.scope_id = m.group_id
          where m.workspace_id = p_workspace_id and m.hub_id = p_hub_id and m.channel_id = c.id and s.active))
         and not (v_hub is false and not exists (
         select 1 from public.channel_group_members m
          where m.workspace_id = p_workspace_id and m.hub_id = p_hub_id and m.channel_id = c.id
            and not exists (select 1 from public.cp08_stops s where s.workspace_id = m.workspace_id and s.hub_id = m.hub_id and s.scope_kind = 'group' and s.scope_id = m.group_id and s.active = false)))
       end)
   order by c.name, c.id
   offset (p_page - 1) * 50 limit 51;
end $$;

revoke all on function public.cp08_list_channel_page(uuid, uuid, integer, text, text, text, text, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.cp08_list_channel_page(uuid, uuid, integer, text, text, text, text, text, uuid, text) to authenticated;

commit;
