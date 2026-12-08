-- CP04 follow-up: rename a channel group (UI gap from owner acceptance). Same authorization contract as the other group RPCs:
-- HUB manager only (Owner/Admin implicit), assert_hub_access first, composite (workspace, hub, id) lookup, archived HUB => CP404.
begin;

create function public.update_channel_group(p_workspace_id uuid, p_hub_id uuid, p_group_id uuid, p_name text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_name text := btrim(p_name);
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if v_name is null or char_length(v_name) not between 1 and 100 then raise exception 'Invalid group' using errcode = '22023'; end if;
  update public.channel_groups set name = v_name
   where (workspace_id, hub_id, id) = (p_workspace_id, p_hub_id, p_group_id);
  if not found then raise exception 'Group not found' using errcode = 'CP404'; end if;
  perform contentpilot_private.audit_hub(p_workspace_id, p_hub_id, 'group_renamed', p_group_id, null);
end $$;

revoke all on function public.update_channel_group(uuid,uuid,uuid,text) from public, anon, authenticated, service_role;
grant execute on function public.update_channel_group(uuid,uuid,uuid,text) to authenticated;

commit;
