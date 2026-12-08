-- CP04.1 checkpoint 13: minimal, Owner-only identity listing for the HUB access screen.
-- Returns (user_id, display_name, email) ONLY for members of the given workspace and ONLY when the caller is that workspace's Owner.
-- No credential, token, metadata or other auth column is exposed. Anon, Admin, Member, outsiders and other workspaces' Owners get 42501.
begin;

create function public.list_workspace_member_identities(p_workspace_id uuid)
returns table (user_id uuid, display_name text, email text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null
     or not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can list member identities' using errcode = '42501';
  end if;
  return query
    select m.user_id, p.display_name::text, u.email::text
      from public.workspace_members m
      join auth.users u on u.id = m.user_id
      left join public.user_profiles p on p.user_id = m.user_id
     where m.workspace_id = p_workspace_id
     order by m.created_at, m.user_id
     limit 500;
end $$;

revoke all on function public.list_workspace_member_identities(uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_workspace_member_identities(uuid) to authenticated;

commit;
