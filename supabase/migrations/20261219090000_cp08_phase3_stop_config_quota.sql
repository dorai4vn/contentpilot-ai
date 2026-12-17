-- CP08 phase 3 (design docs/architecture/CP08_DESIGN.md rev. 5 §16 phase 3, §5.3, §8, §9, §10, §19.3-4): Stop set/clear (OD-3), Channel Automation configuration RPCs
-- (single + bounded bulk, optimistic version) and the PRIVATE atomic multi-scope delivery quota helper incl. the project-wide FN12 merged cap (OD-4).
-- Additive only: functions plus ONE private table (cp08_quota_caps, OD-4 HUB/platform caps; no grants, no seed). No existing table/constraint/trigger/function is altered or replaced. Real send stays DENY:
--   * pq_send_authorization / pq_release_authorization / pq_begin_send are NOT touched (still the exact stubs / phase-0 body); nothing here calls the quota helper
--     (phase 4 is its only caller) => no allow, no send, no cron/worker/UI/network/credential. No FN12 claim function and no route/mode code changes.
--   * Roles = existing ones only (hub_access_role = 'manager' for a HUB manager/Owner; workspace Owner). No new role/permission.
-- Stop: exact scope only. set = HUB manager+ on any scope; clear = Owner for HUB/group, HUB manager for a channel. Clearing a row never touches another row, so an
--   inherited HUB/group stop keeps denying (effective stop = OR over HUB, groups, channel; see cp08_effective_stop). Every transition: version+1 + append-only audit.
-- Config: keyed by social_channels.id (no channel CRUD / credential / copy). Absent row = Off / not participating. Moving to Auto or opting in to persistent Auto = Owner;
--   lowering (off/semi, opt-in off) and the other fields = HUB manager. Timed FN12 Auto windows (<= 8 h) are not touched. Audit = ids + enum scalars only (no content/secret).
-- Quota helper: lock order (G3 extension) sports_automation_modes(SHARE) -> cp08_quota_* scopes in (scope_kind, scope_ref) ascending; all-or-nothing in one subtransaction.
-- Down: supabase/rollback/20261219090000_cp08_phase3_stop_config_quota_down.sql (drops the 10 functions and cp08_quota_caps; no data is created by this migration).
begin;

-- ---------------------------------------------------------------------------
-- Stop: set / clear exactly one scope row (optimistic version). scope_id = hub id | group id | channel id (cp08_stops.scope_id).
-- ---------------------------------------------------------------------------
create function contentpilot_private.cp08_stop_write(p_scope_kind text, p_scope_id uuid, p_expected_version integer, p_set boolean, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.cp08_stops; v_role text; v_uid uuid := (select auth.uid());
begin
  if p_scope_kind is null or p_scope_kind not in ('hub', 'group', 'channel') or p_scope_id is null or p_expected_version is null or p_expected_version < 1 then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  if p_set and p_reason is not null and p_reason not in ('owner_stop', 'incident', 'maintenance', 'quota_review', 'provider_issue', 'other') then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  select * into s from public.cp08_stops x where (x.scope_kind, x.scope_id) = (p_scope_kind, p_scope_id);
  v_role := case when s.workspace_id is null then null else public.hub_access_role(s.workspace_id, s.hub_id) end;
  if v_role is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if; -- unknown scope = same 42501 (no existence oracle)
  -- OD-3: HUB/group stops are cleared by the Owner only; a channel stop by the HUB manager (= the caller's existing scope on that channel)
  if not p_set and p_scope_kind in ('hub', 'group') and not public.has_workspace_role(s.workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  select * into s from public.cp08_stops x where (x.scope_kind, x.scope_id) = (p_scope_kind, p_scope_id) for update;
  if s.version <> p_expected_version then return jsonb_build_object('result', 'conflict', 'version', s.version, 'active', s.active); end if;
  if s.active = p_set then return jsonb_build_object('result', 'unchanged', 'version', s.version, 'active', s.active); end if;
  update public.cp08_stops set active = p_set, version = s.version + 1, reason_code = case when p_set then coalesce(p_reason, 'other') else null end, set_by = v_uid, set_at = now()
   where (scope_kind, scope_id) = (p_scope_kind, p_scope_id);
  insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (s.workspace_id, s.hub_id, v_uid, case when p_set then 'stop_set' else 'stop_cleared' end, jsonb_build_object('scope', p_scope_kind, 'version', s.version + 1));
  return jsonb_build_object('result', case when p_set then 'stopped' else 'cleared' end, 'version', s.version + 1, 'active', p_set);
end $$;
revoke all on function contentpilot_private.cp08_stop_write(text, uuid, integer, boolean, text) from public, anon, authenticated, service_role;

create function public.cp08_set_stop(p_scope_kind text, p_scope_id uuid, p_expected_version integer, p_reason_code text default null) returns jsonb
language sql security definer set search_path = '' as $$ select contentpilot_private.cp08_stop_write(p_scope_kind, p_scope_id, p_expected_version, true, p_reason_code) $$;
create function public.cp08_clear_stop(p_scope_kind text, p_scope_id uuid, p_expected_version integer) returns jsonb
language sql security definer set search_path = '' as $$ select contentpilot_private.cp08_stop_write(p_scope_kind, p_scope_id, p_expected_version, false, null) $$;

-- Read-only effective stop of one channel = OR(HUB, every current group, channel); an absent row is never "no stop" (stop_state_missing).
create function public.cp08_effective_stop(p_channel_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c public.social_channels; v_hub boolean; v_chan boolean; v_grp boolean; v_missing boolean;
begin
  select * into c from public.social_channels x where x.id = p_channel_id;
  if c.id is null or not public.has_hub_access(c.workspace_id, c.hub_id, 'viewer') then raise exception 'Not allowed' using errcode = '42501'; end if;
  select s.active into v_hub from public.cp08_stops s where (s.scope_kind, s.scope_id) = ('hub', c.hub_id);
  select s.active into v_chan from public.cp08_stops s where (s.scope_kind, s.scope_id) = ('channel', c.id);
  select coalesce(bool_or(s.active), false), coalesce(bool_or(s.scope_id is null), false) into v_grp, v_missing
    from public.channel_group_members m left join public.cp08_stops s on (s.scope_kind, s.scope_id) = ('group', m.group_id) where m.channel_id = c.id;
  return jsonb_build_object('code', case
    when v_hub then 'stopped_hub' when v_grp then 'stopped_group' when v_chan then 'stopped_channel'
    when v_hub is null or v_chan is null or v_missing then 'stop_state_missing' end,
    'hub', v_hub, 'group', v_grp, 'channel', v_chan);
end $$;

-- ---------------------------------------------------------------------------
-- Channel Automation configuration: one core (validation + authorization + version) used by the single and the bulk RPC.
-- ---------------------------------------------------------------------------
create function contentpilot_private.cp08_channel_config_apply(p_channel_id uuid, p_expected_version integer, p_config jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c public.social_channels; cur public.cp08_channel_automation; n public.cp08_channel_automation; k text; v_uid uuid := (select auth.uid()); v_new boolean;
  v_part boolean; v_mode text; v_opt boolean; v_ws integer; v_we integer; v_days integer; v_gap integer; v_quota integer;
begin
  if p_channel_id is null or jsonb_typeof(p_config) is distinct from 'object' or (p_expected_version is not null and p_expected_version < 1) then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  select * into c from public.social_channels x where x.id = p_channel_id;
  if c.id is null or public.hub_access_role(c.workspace_id, c.hub_id) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  for k in select jsonb_object_keys(p_config) loop
    if k not in ('participates', 'configured_mode', 'auto_persistent_opt_in', 'window_start_min', 'window_end_min', 'days_mask', 'min_gap_minutes', 'daily_quota') then
      raise exception 'Invalid request' using errcode = '22023';
    end if;
    if k in ('participates', 'auto_persistent_opt_in') and jsonb_typeof(p_config -> k) is distinct from 'boolean' then raise exception 'Invalid request' using errcode = '22023'; end if;
    if k = 'configured_mode' and (jsonb_typeof(p_config -> k) is distinct from 'string' or (p_config ->> k) not in ('off', 'semi', 'auto')) then raise exception 'Invalid request' using errcode = '22023'; end if;
    if k in ('window_start_min', 'window_end_min') and jsonb_typeof(p_config -> k) is distinct from 'null' and (jsonb_typeof(p_config -> k) is distinct from 'number' or (p_config ->> k) !~ '^[0-9]{1,4}$') then
      raise exception 'Invalid request' using errcode = '22023';
    end if;
    if k in ('days_mask', 'min_gap_minutes', 'daily_quota') and (jsonb_typeof(p_config -> k) is distinct from 'number' or (p_config ->> k) !~ '^[0-9]{1,4}$') then
      raise exception 'Invalid request' using errcode = '22023';
    end if;
  end loop;
  select * into cur from public.cp08_channel_automation x where x.channel_id = p_channel_id for update;
  v_new := cur.channel_id is null;
  if v_new then
    if p_expected_version is not null then return jsonb_build_object('result', 'conflict', 'version', null); end if;
  elsif p_expected_version is distinct from cur.version then
    return jsonb_build_object('result', 'conflict', 'version', cur.version);
  end if;
  -- patch semantics: an omitted key keeps the current value (closed defaults of the table for a new row)
  v_part := case when p_config ? 'participates' then (p_config ->> 'participates')::boolean else coalesce(cur.participates, false) end;
  v_mode := case when p_config ? 'configured_mode' then p_config ->> 'configured_mode' else coalesce(cur.configured_mode, 'off') end;
  v_opt := case when p_config ? 'auto_persistent_opt_in' then (p_config ->> 'auto_persistent_opt_in')::boolean else coalesce(cur.auto_persistent_opt_in, false) end;
  v_ws := case when p_config ? 'window_start_min' then (p_config ->> 'window_start_min')::integer else cur.window_start_min end;
  v_we := case when p_config ? 'window_end_min' then (p_config ->> 'window_end_min')::integer else cur.window_end_min end;
  v_days := case when p_config ? 'days_mask' then (p_config ->> 'days_mask')::integer else coalesce(cur.days_mask, 0) end;
  v_gap := case when p_config ? 'min_gap_minutes' then (p_config ->> 'min_gap_minutes')::integer else coalesce(cur.min_gap_minutes, 60) end;
  v_quota := case when p_config ? 'daily_quota' then (p_config ->> 'daily_quota')::integer else coalesce(cur.daily_quota, 0) end;
  -- safe schedule / timing / quota (mirrors the table CHECKs so no constraint name or DB error reaches the client)
  if (v_mode <> 'off' and not v_part) or (v_opt and not (v_part and v_mode = 'auto'))
     or v_ws not between 0 and 1439 or v_we not between 1 and 1440 or (v_ws is null) <> (v_we is null) or v_ws >= v_we
     or v_days not between 0 and 127 or v_gap not between 5 and 1440 or v_quota not between 0 and 120 then
    raise exception 'Invalid request' using errcode = '22023';
  end if;
  -- OD-1: entering Auto or opting in to persistent Auto is an explicit Owner act; lowering is a manager act
  if ((v_mode = 'auto' and coalesce(cur.configured_mode, 'off') <> 'auto') or (v_opt and not coalesce(cur.auto_persistent_opt_in, false)))
     and not public.has_workspace_role(c.workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if not v_new and (v_part, v_mode, v_opt, v_ws, v_we, v_days, v_gap, v_quota)
       is not distinct from (cur.participates, cur.configured_mode, cur.auto_persistent_opt_in, cur.window_start_min, cur.window_end_min, cur.days_mask, cur.min_gap_minutes, cur.daily_quota) then
    return jsonb_build_object('result', 'unchanged', 'version', cur.version);
  end if;
  if v_new then
    insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, auto_persistent_opt_in, window_start_min, window_end_min, days_mask, min_gap_minutes, daily_quota, updated_by)
      values (c.workspace_id, c.hub_id, c.id, v_part, v_mode, v_opt, v_ws, v_we, v_days, v_gap, v_quota, v_uid)
      on conflict (channel_id) do nothing returning * into n;
    if n.channel_id is null then return jsonb_build_object('result', 'conflict', 'version', null); end if; -- a concurrent first writer won
  else
    update public.cp08_channel_automation set participates = v_part, configured_mode = v_mode, auto_persistent_opt_in = v_opt, window_start_min = v_ws, window_end_min = v_we,
      days_mask = v_days, min_gap_minutes = v_gap, daily_quota = v_quota, version = cur.version + 1, updated_by = v_uid, updated_at = now()
      where channel_id = c.id returning * into n;
  end if;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (c.workspace_id, c.hub_id, v_uid, 'cp08_channel_config_set', jsonb_build_object('channel_id', c.id, 'version', n.version, 'mode', n.configured_mode,
      'participates', n.participates, 'persistent_opt_in', n.auto_persistent_opt_in));
  return jsonb_build_object('result', case when v_new then 'created' else 'updated' end, 'version', n.version);
end $$;
revoke all on function contentpilot_private.cp08_channel_config_apply(uuid, integer, jsonb) from public, anon, authenticated, service_role;

create function public.cp08_set_channel_automation(p_channel_id uuid, p_expected_version integer, p_config jsonb) returns jsonb
language sql security definer set search_path = '' as $$ select contentpilot_private.cp08_channel_config_apply(p_channel_id, p_expected_version, p_config) $$;

-- bounded bulk (1..50): every target is authorized and versioned on its own, in its own subtransaction; targets run in channel-id order (no lock cycle between bulks).
create function public.cp08_set_channel_automation_bulk(p_items jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare it record; v_res jsonb := '[]'::jsonb; v_seen uuid[] := '{}'; v_state text;
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) not between 1 and 50 then raise exception 'Invalid request' using errcode = '22023'; end if;
  begin
    perform 1 from jsonb_to_recordset(p_items) as x(channel_id uuid, expected_version integer, config jsonb);
  exception when others then raise exception 'Invalid request' using errcode = '22023';
  end;
  for it in select x.* from jsonb_to_recordset(p_items) as x(channel_id uuid, expected_version integer, config jsonb) order by x.channel_id nulls last loop
    if it.channel_id is null or it.channel_id = any (v_seen) then
      v_res := v_res || jsonb_build_object('channel_id', it.channel_id, 'result', 'refused', 'reason', 'invalid_item');
      continue;
    end if;
    v_seen := v_seen || it.channel_id;
    begin
      v_res := v_res || (contentpilot_private.cp08_channel_config_apply(it.channel_id, it.expected_version, it.config) || jsonb_build_object('channel_id', it.channel_id));
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate;
      v_res := v_res || jsonb_build_object('channel_id', it.channel_id, 'result', 'refused',
        'reason', case v_state when '42501' then 'not_allowed' when '22023' then 'invalid_item' when '40P01' then 'lock_timeout' when '55P03' then 'lock_timeout' else 'error' end);
    end;
  end loop;
  return jsonb_build_object('result', 'done', 'items', v_res);
end $$;

-- ---------------------------------------------------------------------------
-- HUB / platform daily caps (OD-4, §8/N-7): private, additive, NO seed and NO default positive cap. An absent row = no cap configured = DENY.
-- No API grant and no RPC: nothing in the app can write it; an Owner-approved operator sets it explicitly. Effective cap = least(this cap, FN12 daily_quota).
-- ---------------------------------------------------------------------------
create table contentpilot_private.cp08_quota_caps (
  workspace_id uuid not null,
  hub_id       uuid not null,
  scope_kind   text not null check (scope_kind in ('hub', 'platform')),
  platform     text check (platform in ('telegram', 'discord', 'facebook')),
  daily_cap    integer not null check (daily_cap between 0 and 1000),
  set_at       timestamptz not null default now(),
  constraint cp08_quota_caps_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  constraint cp08_quota_caps_typed check ((scope_kind = 'hub') = (platform is null))
);
create unique index cp08_quota_caps_key on contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, coalesce(platform, ''));
alter table contentpilot_private.cp08_quota_caps enable row level security;
revoke all on table contentpilot_private.cp08_quota_caps from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Quota helpers (PRIVATE; no API grant; phase 4 is the only caller). Dubai day, DB-computed.
-- ---------------------------------------------------------------------------
-- FN12 merged usage of the project/day: CP08 attempts (ledger) + EVERY legacy claim row of the project (all destinations/windows). The two sources are only summed on read.
create function contentpilot_private.cp08_legacy_claims(p_workspace_id uuid, p_project_id uuid, p_day date) returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::integer from contentpilot_private.sports_auto_publish_deliveries a join contentpilot_private.sports_auto_publish_windows w on w.id = a.window_id
   where (w.workspace_id, w.project_id) = (p_workspace_id, p_project_id) and (a.started_at at time zone 'Asia/Dubai')::date = p_day
$$;
revoke all on function contentpilot_private.cp08_legacy_claims(uuid, uuid, date) from public, anon, authenticated, service_role;

create function contentpilot_private.cp08_fn12_used(p_workspace_id uuid, p_project_id uuid, p_day date) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce((select l.used + l.reserved from contentpilot_private.cp08_quota_ledger l
                    where (l.workspace_id, l.scope_kind, l.scope_ref, l.dubai_day) = (p_workspace_id, 'fn12_project_day', p_project_id::text, p_day)), 0)
       + contentpilot_private.cp08_legacy_claims(p_workspace_id, p_project_id, p_day)
$$;
revoke all on function contentpilot_private.cp08_fn12_used(uuid, uuid, date) from public, anon, authenticated, service_role;

-- One delivery attempt = ONE unit on the channel, platform, HUB and project-day (fn12_project_day) scopes. Effective caps (OD-4):
--   channel = min(channel config, FN12); HUB / platform = min(cp08_quota_caps row, FN12) (row REQUIRED, absent = deny); project-day = FN12;
--   project-day additionally counts every legacy claim row. A missing mode row, no dynamic route, a non-participating channel or quota 0 => exhausted (fail closed).
-- All-or-nothing: any scope without room rolls back every scope/event already written by this call. Idempotent per (delivery, attempt): never a second charge.
-- Source/variant ledgers (CP06) are never read or written. Returns {ok, code|result}; hard errors (unknown delivery, trigger refusal) raise.
create function contentpilot_private.cp08_quota_reserve(p_delivery_id uuid, p_attempt_no integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare d public.pq_deliveries; v_proj uuid; v_day date := (clock_timestamp() at time zone 'Asia/Dubai')::date; v_fn12 integer; v_chan integer; v_hubcap integer; v_platcap integer; s record; v_n integer;
begin
  if p_delivery_id is null or p_attempt_no is null or p_attempt_no < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id;
  select h.project_id into v_proj from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id);
  if d.id is null or v_proj is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  if not exists (select 1 from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (d.workspace_id, v_proj) and r.route = 'dynamic') then
    return jsonb_build_object('ok', false, 'code', 'quota_exhausted');
  end if;
  -- G3: mode row (SHARE) before any cp08_quota_* row
  select m.daily_quota into v_fn12 from contentpilot_private.sports_automation_modes m where (m.workspace_id, m.project_id) = (d.workspace_id, v_proj) for share;
  select a.daily_quota into v_chan from public.cp08_channel_automation a where a.channel_id = d.channel_id and a.participates;
  if v_fn12 is null or coalesce(v_chan, 0) = 0 then return jsonb_build_object('ok', false, 'code', 'quota_exhausted'); end if;
  -- Root-cause fix for the Q1 deadlock: concurrent reservers of one project-day inserted/updated the 4 scope rows (unique-index + FK key-share waits) in interleaved order.
  -- One transaction-scoped advisory lock per (workspace, project, Dubai day), taken AFTER the G3 mode-row share lock and BEFORE any cp08_quota_* write, serializes every
  -- reservation of the project-day (all its HUB/platform/channel scopes belong to this project), so no wait cycle is possible and there is no partial quota.
  perform pg_advisory_xact_lock(hashtextextended('cp08_quota:' || d.workspace_id::text || ':' || v_proj::text || ':' || v_day::text, 0));
  -- OD-4: configured HUB and platform caps are REQUIRED (read after the lock, so one consistent value per reservation); either missing => fail closed
  select c.daily_cap into v_hubcap from contentpilot_private.cp08_quota_caps c where (c.workspace_id, c.hub_id, c.scope_kind) = (d.workspace_id, d.hub_id, 'hub');
  select c.daily_cap into v_platcap from contentpilot_private.cp08_quota_caps c where (c.workspace_id, c.hub_id, c.scope_kind, c.platform) = (d.workspace_id, d.hub_id, 'platform', d.platform);
  if v_hubcap is null or v_platcap is null then return jsonb_build_object('ok', false, 'code', 'quota_exhausted'); end if;
  begin
    for s in select t.kind, t.ref, t.cap from (values ('channel', d.channel_id::text, least(v_fn12, v_chan)), ('fn12_project_day', v_proj::text, v_fn12),
                                                       ('hub', d.hub_id::text, least(v_fn12, v_hubcap)), ('platform', d.hub_id::text || ':' || d.platform, least(v_fn12, v_platcap))) t(kind, ref, cap) order by t.kind, t.ref loop
      insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, project_id, hub_id, platform, channel_id, dubai_day, cap)
        values (d.workspace_id, s.kind, case when s.kind = 'fn12_project_day' then v_proj end, case when s.kind <> 'fn12_project_day' then d.hub_id end,
                case when s.kind = 'platform' then d.platform end, case when s.kind = 'channel' then d.channel_id end, v_day, s.cap)
        on conflict do nothing;
      insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind)
        values (d.workspace_id, d.hub_id, v_proj, d.id, p_attempt_no, s.kind, s.ref, v_day, 'reserved') on conflict do nothing;
      get diagnostics v_n = row_count;
      if v_n = 0 then raise exception 'cp08_quota_already_reserved' using errcode = 'CPQ02'; end if;
      update contentpilot_private.cp08_quota_ledger l set cap = s.cap, used = l.used + 1, updated_at = now()
       where (l.workspace_id, l.scope_kind, l.scope_ref, l.dubai_day) = (d.workspace_id, s.kind, s.ref, v_day)
         and l.used + l.reserved + case when s.kind = 'fn12_project_day' then contentpilot_private.cp08_legacy_claims(d.workspace_id, v_proj, v_day) else 0 end < s.cap;
      get diagnostics v_n = row_count;
      if v_n = 0 then raise exception 'cp08_quota_exhausted' using errcode = 'CPQ01'; end if;
    end loop;
  exception
    when sqlstate 'CPQ01' then return jsonb_build_object('ok', false, 'code', 'quota_exhausted'); -- the block's writes are rolled back as one
    when sqlstate 'CPQ02' then return jsonb_build_object('ok', true, 'result', 'already_reserved');
  end;
  return jsonb_build_object('ok', true, 'result', 'reserved', 'dubai_day', v_day);
end $$;
revoke all on function contentpilot_private.cp08_quota_reserve(uuid, integer) from public, anon, authenticated, service_role;

revoke all on function public.cp08_set_stop(text, uuid, integer, text), public.cp08_clear_stop(text, uuid, integer), public.cp08_effective_stop(uuid),
  public.cp08_set_channel_automation(uuid, integer, jsonb), public.cp08_set_channel_automation_bulk(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.cp08_set_stop(text, uuid, integer, text), public.cp08_clear_stop(text, uuid, integer), public.cp08_effective_stop(uuid),
  public.cp08_set_channel_automation(uuid, integer, jsonb), public.cp08_set_channel_automation_bulk(jsonb) to authenticated;

commit;
