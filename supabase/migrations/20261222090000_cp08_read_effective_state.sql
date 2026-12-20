-- CP08 Phase 7.1-A (issue #168): ONE additive, SELECT-only read RPC giving the authorized *effective* Channel Automation state of <= 50 channels of one HUB.
-- Informational snapshot only: it is NOT a send authorization and never says "allowed/running" (status = 'blocked' | 'no_known_blocker' | 'unknown').
-- No table/role/grant/lock/flag change; cp08_authorize, its wrappers, cp08_quota_reserve and the publishing pipeline are untouched and never called.
-- Auth: signed-in user with public.hub_access_role(ws, hub) in ('manager','viewer') (workspace owner/admin => 'manager'); anything else, and any channel id not
--   in exactly (ws, hub), => uniform 42501 (no existence oracle). Shape errors (NULL/empty/duplicate/NULL element/> 50) => 22023, after the role check.
-- Parity (mirrors cp08_authorize steps 1-4 + quota, minus delivery-specific checks: credential_version, revision/limits, approval, dedup): send_enabled absent=false;
--   stops hub>group>channel (+ stop_state_missing); effective = min(project mode, channel mode), absent rows = off; route must be dynamic with destination = mode row
--   destination; Auto needs a timed (<= 8 h) window, else a persistent window + channel opt-in; Asia/Dubai schedule + min gap; HUB/groups/channel eligible; quota =
--   channel/platform/hub/project-day caps (platform/hub caps REQUIRED) with used + reserved (+ legacy claims on the project-day scope).
-- Redaction: the project-day scope (sums every HUB of the project + legacy claims) is shown only to a workspace owner/admin; for a HUB-only manager/viewer it is
--   omitted and quota.partial = true (remaining = min over the HUB-visible scopes only). Per-channel failure => that channel is {status:'unknown'}.
-- Down: supabase/rollback/20261222090000_cp08_read_effective_state_down.sql (drops only this function).
begin;

create function public.cp08_read_effective_state(p_workspace_id uuid, p_hub_id uuid, p_channel_ids uuid[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text; v_wide boolean; v_ts timestamptz := clock_timestamp(); v_local timestamp := clock_timestamp() at time zone 'Asia/Dubai';
  v_day date := (clock_timestamp() at time zone 'Asia/Dubai')::date; v_min integer; v_dow integer;
  v_proj uuid; v_hub_status text; v_enabled boolean; v_pmode text; v_pdest uuid; v_fn12 integer; v_route text; v_rdest uuid;
  v_hubstop boolean; v_hubcap integer; v_hub_taken integer; v_proj_taken integer;
  v_out jsonb := '[]'::jsonb; v_id uuid; c public.social_channels; ca public.cp08_channel_automation;
  v_chanstop boolean; v_grpstop boolean; v_grpmissing boolean; v_grpinactive boolean; v_cmode text; v_eff text; v_src text; v_b text;
  v_platcap integer; v_chan_taken integer; v_plat_taken integer; v_qstatus text; v_rem integer; v_part boolean; v_scopes jsonb;
begin
  if (select auth.uid()) is null or p_workspace_id is null or p_hub_id is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_role := public.hub_access_role(p_workspace_id, p_hub_id);
  if v_role is null or v_role not in ('manager', 'viewer') then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_channel_ids is null or cardinality(p_channel_ids) not between 1 and 50 or array_position(p_channel_ids, null) is not null
     or (select count(distinct x) from unnest(p_channel_ids) x) <> cardinality(p_channel_ids) then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  if (select count(*) from public.social_channels s where s.workspace_id = p_workspace_id and s.hub_id = p_hub_id and s.id = any (p_channel_ids)) <> cardinality(p_channel_ids) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  v_wide := public.has_workspace_role(p_workspace_id, array['owner', 'admin']::public.workspace_role[]);
  v_min := extract(hour from v_local)::integer * 60 + extract(minute from v_local)::integer;
  v_dow := extract(isodow from v_local)::integer - 1;

  -- HUB / project level facts, read once for the whole page
  select h.project_id, h.status into v_proj, v_hub_status from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id);
  select coalesce(s.send_enabled, false) into v_enabled from (select 1) o left join contentpilot_private.cp08_hub_settings s on (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id);
  select st.active into v_hubstop from public.cp08_stops st where (st.scope_kind, st.scope_id) = ('hub', p_hub_id);
  select m.mode, m.destination_id, m.daily_quota into v_pmode, v_pdest, v_fn12 from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (p_workspace_id, v_proj);
  select r.route, r.destination_id into v_route, v_rdest from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (p_workspace_id, v_proj);
  select k.daily_cap into v_hubcap from contentpilot_private.cp08_quota_caps k where (k.workspace_id, k.hub_id, k.scope_kind) = (p_workspace_id, p_hub_id, 'hub');
  select coalesce(sum(l.used + l.reserved), 0) into v_hub_taken from contentpilot_private.cp08_quota_ledger l where (l.workspace_id, l.scope_kind, l.scope_ref, l.dubai_day) = (p_workspace_id, 'hub', p_hub_id::text, v_day);
  if v_wide then v_proj_taken := contentpilot_private.cp08_fn12_used(p_workspace_id, v_proj, v_day); end if;

  for v_id in select u.id from unnest(p_channel_ids) with ordinality u(id, o) order by u.o loop
    begin
      select * into c from public.social_channels x where x.id = v_id;
      select * into ca from public.cp08_channel_automation x where x.channel_id = v_id;
      select s.active into v_chanstop from public.cp08_stops s where (s.scope_kind, s.scope_id) = ('channel', v_id);
      select coalesce(bool_or(s.active), false), coalesce(bool_or(s.scope_id is null), false), coalesce(bool_or(g.status <> 'active'), false)
        into v_grpstop, v_grpmissing, v_grpinactive
        from public.channel_group_members m join public.channel_groups g on g.id = m.group_id
        left join public.cp08_stops s on (s.scope_kind, s.scope_id) = ('group', m.group_id) where m.channel_id = v_id;
      v_cmode := case when ca.channel_id is not null and ca.participates then ca.configured_mode else 'off' end;
      v_eff := case when coalesce(v_pmode, 'off') = 'off' or v_cmode = 'off' then 'off' when v_pmode = 'semi' or v_cmode = 'semi' then 'semi' else 'auto' end;
      v_src := null; v_b := null;

      if v_enabled is distinct from true then v_b := 'cp08_off';
      elsif v_hubstop then v_b := 'stopped_hub';
      elsif v_grpstop then v_b := 'stopped_group';
      elsif v_chanstop then v_b := 'stopped_channel';
      elsif v_hubstop is null or v_chanstop is null or v_grpmissing then v_b := 'stop_state_missing';
      elsif v_eff = 'off' then v_b := 'mode_off';
      elsif v_route is distinct from 'dynamic' or v_rdest is distinct from v_pdest then v_b := 'channel_ineligible';
      elsif v_eff = 'auto' then
        if exists (select 1 from contentpilot_private.sports_auto_publish_windows w where (w.workspace_id, w.project_id) = (p_workspace_id, v_proj) and w.destination_id = v_pdest
                    and not w.persistent and w.starts_at <= v_ts and w.ends_at > v_ts and w.ends_at <= w.starts_at + interval '8 hours') then v_src := 'auto_timed';
        elsif exists (select 1 from contentpilot_private.sports_auto_publish_windows w where (w.workspace_id, w.project_id) = (p_workspace_id, v_proj) and w.destination_id = v_pdest
                    and w.persistent and w.ends_at = 'infinity' and w.starts_at <= v_ts) then
          if ca.auto_persistent_opt_in then v_src := 'auto_persistent'; else v_b := 'auto_not_opted_in'; end if;
        else v_b := 'auto_window_expired';
        end if;
        if v_b is null and (ca.window_start_min is null or v_min < ca.window_start_min or v_min >= ca.window_end_min or ((ca.days_mask >> v_dow) & 1) = 0
           or exists (select 1 from public.pq_deliveries o where o.channel_id = v_id and o.state in ('sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual')
                        and o.updated_at > v_ts - make_interval(mins => ca.min_gap_minutes))) then v_b := 'not_scheduled';
        end if;
      end if;
      if v_b is null and (v_hub_status is distinct from 'active' or c.status <> 'active' or not c.enabled or c.credential_status <> 'active' or v_grpinactive) then v_b := 'channel_ineligible'; end if;

      -- quota: scope caps exactly as the phase-3 reserve helper computes them; an absent ledger row = 0 taken (reserve would create it at 0)
      select k.daily_cap into v_platcap from contentpilot_private.cp08_quota_caps k where (k.workspace_id, k.hub_id, k.scope_kind, k.platform) = (p_workspace_id, p_hub_id, 'platform', c.platform);
      select coalesce(sum(l.used + l.reserved), 0) into v_chan_taken from contentpilot_private.cp08_quota_ledger l where (l.workspace_id, l.scope_kind, l.scope_ref, l.dubai_day) = (p_workspace_id, 'channel', v_id::text, v_day);
      select coalesce(sum(l.used + l.reserved), 0) into v_plat_taken from contentpilot_private.cp08_quota_ledger l where (l.workspace_id, l.scope_kind, l.scope_ref, l.dubai_day) = (p_workspace_id, 'platform', p_hub_id::text || ':' || c.platform, v_day);
      v_part := not v_wide; v_scopes := '{}'::jsonb; v_rem := null;
      if v_fn12 is null or v_hubcap is null or v_platcap is null then v_qstatus := 'cap_missing';
      elsif ca.channel_id is null or not ca.participates or ca.daily_quota = 0 then v_qstatus := 'exhausted'; v_rem := 0;
      else
        v_scopes := jsonb_build_object('channel', jsonb_build_object('cap', least(v_fn12, ca.daily_quota), 'taken', v_chan_taken),
                                       'platform', jsonb_build_object('cap', least(v_fn12, v_platcap), 'taken', v_plat_taken),
                                       'hub', jsonb_build_object('cap', least(v_fn12, v_hubcap), 'taken', v_hub_taken));
        v_rem := greatest(0, least(least(v_fn12, ca.daily_quota) - v_chan_taken, least(v_fn12, v_platcap) - v_plat_taken, least(v_fn12, v_hubcap) - v_hub_taken));
        if v_wide then
          v_scopes := v_scopes || jsonb_build_object('project_day', jsonb_build_object('cap', v_fn12, 'taken', v_proj_taken));
          v_rem := least(v_rem, greatest(0, v_fn12 - v_proj_taken));
        end if;
        v_qstatus := case when v_rem = 0 then 'exhausted' when v_part then 'partial' else 'known' end;
      end if;
      if v_b is null and v_qstatus in ('exhausted', 'cap_missing') then v_b := 'quota_exhausted'; end if;

      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'channel_id', v_id, 'status', case when v_b is null then 'no_known_blocker' else 'blocked' end, 'blocker', v_b,
        'configured_mode', v_cmode, 'participates', coalesce(ca.participates, false), 'project_mode', coalesce(v_pmode, 'off'), 'effective_mode', v_eff, 'auto_source', v_src,
        'send_enabled', v_enabled, 'stop', jsonb_build_object('hub', v_hubstop, 'group', v_grpstop, 'channel', v_chanstop, 'group_missing', v_grpmissing),
        'quota', jsonb_build_object('status', v_qstatus, 'remaining', v_rem, 'partial', v_part, 'scopes', v_scopes)));
    exception when others then
      v_out := v_out || jsonb_build_array(jsonb_build_object('channel_id', v_id, 'status', 'unknown'));
    end;
  end loop;
  return jsonb_build_object('snapshot_at', v_ts, 'dubai_day', v_day, 'informational', true, 'items', v_out);
end $$;

revoke all on function public.cp08_read_effective_state(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.cp08_read_effective_state(uuid, uuid, uuid[]) to authenticated;

commit;
