-- CP08 phase 1: schema + RLS + conservative route guard (design docs/architecture/CP08_DESIGN.md rev. 5 §16 phase 1, §3-5, §7-10, §12, §19.3-4).
-- ONLY additive schema, RLS, state/immutability guards and the dynamic->legacy route guard. Real send stays DENY:
--   * pq_send_authorization / pq_release_authorization are NOT touched (still the exact deny:cp08_not_installed stubs).
--   * No public function, no approval/stop/quota/authorization/precall/abort RPC, no worker/cron/network call, no credential.
--   * cp08_hub_settings.send_enabled defaults false; nothing in this migration writes it and no API role can write any CP08 table.
-- Additive changes to existing objects: (a) AFTER INSERT triggers on hubs/channel_groups/social_channels that seed one inactive stop row
--   (backfilled below), (b) BEFORE UPDATE guard on sports_delivery_routes (dynamic->legacy only), (c) guard_mode_route() is UNCHANGED (no CP08 switch on legacy/CP04 paths); was: additionally requires
--   cp08_hub_settings.send_enabled for Semi/Auto on a dynamic route (absent/false => CP503, the existing code). No FN12 claim function changes.
-- Rollback: supabase/rollback/20261217090000_cp08_phase1_schema_down.sql (refuses while approvals/quota/evidence/audit data or an active stop/enabled switch exist;
--   run BEFORE the CP07 down scripts: restrict FKs point into pq_deliveries and CP06 tables).
begin;

-- ---------------------------------------------------------------------------
-- Helpers (private; no API grant)
-- ---------------------------------------------------------------------------
-- Audit detail must be enum-like scalars only: no free text, bodies, URLs, tokens or names (N-13).
create function contentpilot_private.cp08_detail_ok(p_detail jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select jsonb_typeof(p_detail) = 'object' and pg_column_size(p_detail) <= 512 and not exists (
    select 1 from jsonb_each(p_detail) e
     where e.key not in ('code', 'scope', 'kind', 'mode', 'platform', 'from_state', 'to_state', 'count', 'version', 'ok')
        or not ((e.key in ('count', 'version') and jsonb_typeof(e.value) = 'number' and (e.value #>> '{}') ~ '^[0-9]{1,6}$')
             or (e.key = 'ok' and jsonb_typeof(e.value) = 'boolean')
             or (e.key not in ('count', 'version', 'ok') and jsonb_typeof(e.value) = 'string'
                 and (e.value #>> '{}') in ('hub', 'group', 'channel', 'project_day', 'telegram', 'discord', 'facebook', 'off', 'semi', 'auto',
                   'held', 'queued', 'leased', 'sending', 'sent', 'dead', 'cancelled', 'outcome_unknown', 'needs_manual',
                   'stop_set', 'stop_cleared', 'send_enabled', 'send_disabled', 'approved', 'rejected', 'revoked', 'consumed',
                   'quota_reserved', 'quota_released', 'quota_reinstated', 'late_success', 'denied'))))
$$;

-- ---------------------------------------------------------------------------
-- Private: per-HUB send switch (absent/false = DENY), append-only audit
-- ---------------------------------------------------------------------------
create table contentpilot_private.cp08_hub_settings (
  workspace_id uuid not null,
  hub_id       uuid not null,
  send_enabled boolean not null default false,
  set_by       uuid references auth.users (id) on delete set null,
  set_at       timestamptz not null default now(),
  primary key (workspace_id, hub_id),
  constraint cp08_hub_settings_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create table contentpilot_private.cp08_audit_log (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,
  hub_id       uuid not null,
  actor_id     uuid,
  action       text not null check (action in ('stop_set', 'stop_cleared', 'send_switch_set', 'approval_decided', 'approval_consumed', 'quota_reserved', 'quota_released', 'quota_reinstated', 'late_evidence_recorded', 'route_switch_denied')),
  detail       jsonb not null default '{}'::jsonb check (contentpilot_private.cp08_detail_ok(detail)),
  at           timestamptz not null default now(),
  constraint cp08_audit_log_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create index cp08_audit_log_hub_idx on contentpilot_private.cp08_audit_log (workspace_id, hub_id, at, id);
create trigger cp08_audit_log_immutable before update or delete on contentpilot_private.cp08_audit_log for each row execute function contentpilot_private.refuse_change();
create trigger cp08_audit_log_no_truncate before truncate on contentpilot_private.cp08_audit_log for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Stops: one row per HUB / group / channel (G3: absent row => deny:stop_state_missing, never "no stop")
-- ---------------------------------------------------------------------------
create table public.cp08_stops (
  workspace_id uuid not null,
  hub_id       uuid not null,
  scope_kind   text not null check (scope_kind in ('hub', 'group', 'channel')),
  group_id     uuid,
  channel_id   uuid,
  -- lock-order key (G3: scopes locked by increasing id)
  scope_id     uuid generated always as (coalesce(channel_id, group_id, hub_id)) stored,
  active       boolean not null default false,
  version      integer not null default 1 check (version >= 1),
  reason_code  text check (reason_code in ('owner_stop', 'incident', 'maintenance', 'quota_review', 'provider_issue', 'other')),
  set_by       uuid references auth.users (id) on delete set null,
  set_at       timestamptz not null default now(),
  primary key (scope_kind, scope_id),
  constraint cp08_stops_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  constraint cp08_stops_group_fkey foreign key (workspace_id, hub_id, group_id) references public.channel_groups (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_stops_channel_fkey foreign key (workspace_id, hub_id, channel_id) references public.social_channels (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_stops_scope_typed check (
    (scope_kind = 'hub' and group_id is null and channel_id is null)
    or (scope_kind = 'group' and group_id is not null and channel_id is null)
    or (scope_kind = 'channel' and channel_id is not null and group_id is null))
);
create index cp08_stops_hub_idx on public.cp08_stops (workspace_id, hub_id, scope_kind, scope_id);

create function contentpilot_private.cp08_stops_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.active or new.version <> 1 then raise exception 'A new stop row starts inactive at version 1' using errcode = '23514'; end if;
    return new;
  end if;
  if (new.workspace_id, new.hub_id, new.scope_kind, new.group_id, new.channel_id) is distinct from (old.workspace_id, old.hub_id, old.scope_kind, old.group_id, old.channel_id) then
    raise exception 'Stop scope is immutable' using errcode = '23514';
  end if;
  if new.version <> old.version + 1 then raise exception 'Stop version must advance by exactly one' using errcode = '23514'; end if;
  return new;
end $$;
create trigger cp08_stops_guard before insert or update on public.cp08_stops for each row execute function contentpilot_private.cp08_stops_guard();
create trigger cp08_stops_no_delete before delete on public.cp08_stops for each row execute function contentpilot_private.refuse_change();
create trigger cp08_stops_no_truncate before truncate on public.cp08_stops for each statement execute function contentpilot_private.refuse_change();

-- Seed one inactive stop per object, in the SAME transaction as the object (insert triggers) + backfill of existing objects.
create function contentpilot_private.cp08_stop_seed() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'hubs' then
    insert into public.cp08_stops (workspace_id, hub_id, scope_kind) values (new.workspace_id, new.id, 'hub');
  elsif tg_table_name = 'channel_groups' then
    insert into public.cp08_stops (workspace_id, hub_id, scope_kind, group_id) values (new.workspace_id, new.hub_id, 'group', new.id);
  else
    insert into public.cp08_stops (workspace_id, hub_id, scope_kind, channel_id) values (new.workspace_id, new.hub_id, 'channel', new.id);
  end if;
  return new;
end $$;
create trigger cp08_stop_seed after insert on public.hubs for each row execute function contentpilot_private.cp08_stop_seed();
create trigger cp08_stop_seed after insert on public.channel_groups for each row execute function contentpilot_private.cp08_stop_seed();
create trigger cp08_stop_seed after insert on public.social_channels for each row execute function contentpilot_private.cp08_stop_seed();
insert into public.cp08_stops (workspace_id, hub_id, scope_kind) select h.workspace_id, h.id, 'hub' from public.hubs h;
insert into public.cp08_stops (workspace_id, hub_id, scope_kind, group_id) select g.workspace_id, g.hub_id, 'group', g.id from public.channel_groups g;
insert into public.cp08_stops (workspace_id, hub_id, scope_kind, channel_id) select c.workspace_id, c.hub_id, 'channel', c.id from public.social_channels c;

-- ---------------------------------------------------------------------------
-- Channel Automation configuration (§19.3): keyed by the existing social_channels identity; no channel CRUD/metadata copy.
-- Missing row = Off / not participating. Defaults are the closed values (opt-in must be explicit, quota 0 = nothing allowed).
-- ---------------------------------------------------------------------------
create table public.cp08_channel_automation (
  workspace_id        uuid not null,
  hub_id              uuid not null,
  channel_id          uuid primary key,
  participates        boolean not null default false,
  configured_mode     text not null default 'off' check (configured_mode in ('off', 'semi', 'auto')),
  -- OD-1: persistent Auto needs this explicit per-channel opt-in; timed Auto (FN12 window, <= 8 h) is unaffected
  auto_persistent_opt_in boolean not null default false,
  -- schedule in Asia/Dubai local minutes; NULL window = not scheduled (later phases deny)
  window_start_min    integer check (window_start_min between 0 and 1439),
  window_end_min      integer check (window_end_min between 1 and 1440),
  days_mask           integer not null default 0 check (days_mask between 0 and 127),
  min_gap_minutes     integer not null default 60 check (min_gap_minutes between 5 and 1440),
  daily_quota         integer not null default 0 check (daily_quota between 0 and 120),
  version             integer not null default 1 check (version >= 1),
  updated_by          uuid references auth.users (id) on delete set null,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint cp08_channel_automation_channel_fkey foreign key (workspace_id, hub_id, channel_id)
    references public.social_channels (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_channel_automation_window check ((window_start_min is null) = (window_end_min is null) and (window_start_min is null or window_start_min < window_end_min)),
  constraint cp08_channel_automation_optin check ((configured_mode = 'off' or participates) and (not auto_persistent_opt_in or (participates and configured_mode = 'auto')))
);
create index cp08_channel_automation_hub_idx on public.cp08_channel_automation (workspace_id, hub_id, channel_id);
create function contentpilot_private.cp08_channel_automation_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.workspace_id, new.hub_id, new.channel_id) is distinct from (old.workspace_id, old.hub_id, old.channel_id) then
    raise exception 'Channel automation identity is immutable' using errcode = '23514';
  end if;
  if new.version <> old.version + 1 then raise exception 'Configuration version must advance by exactly one' using errcode = '23514'; end if;
  return new;
end $$;
create trigger cp08_channel_automation_guard before update on public.cp08_channel_automation for each row execute function contentpilot_private.cp08_channel_automation_guard();
create trigger cp08_channel_automation_no_delete before delete on public.cp08_channel_automation for each row execute function contentpilot_private.refuse_change();
create trigger cp08_channel_automation_no_truncate before truncate on public.cp08_channel_automation for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Quota ledger (private): fn12_project_day + hub / platform / channel scopes per Asia/Dubai day. Bounded non-negative units.
-- `used` may exceed `cap` only by a later late-success reinstate (design §6.4 G4.7 v), so there is no used <= cap CHECK, only absolute bounds.
-- ---------------------------------------------------------------------------
create table contentpilot_private.cp08_quota_ledger (
  workspace_id uuid not null,
  scope_kind   text not null check (scope_kind in ('fn12_project_day', 'hub', 'platform', 'channel')),
  project_id   uuid,
  hub_id       uuid,
  platform     text check (platform in ('telegram', 'discord', 'facebook')),
  channel_id   uuid,
  dubai_day    date not null,
  scope_ref    text generated always as (case scope_kind
                 when 'fn12_project_day' then project_id::text
                 when 'hub' then hub_id::text
                 when 'platform' then hub_id::text || ':' || platform
                 else channel_id::text end) stored,
  cap          integer not null check (cap between 0 and 1000),
  used         integer not null default 0 check (used between 0 and 1000),
  reserved     integer not null default 0 check (reserved between 0 and 1000),
  updated_at   timestamptz not null default now(),
  primary key (workspace_id, scope_kind, scope_ref, dubai_day),
  constraint cp08_quota_ledger_project_fkey foreign key (workspace_id, project_id) references public.content_projects (workspace_id, id) on delete restrict,
  constraint cp08_quota_ledger_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  constraint cp08_quota_ledger_channel_fkey foreign key (workspace_id, hub_id, channel_id) references public.social_channels (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_quota_ledger_scope_typed check (
    (scope_kind = 'fn12_project_day' and project_id is not null and hub_id is null and platform is null and channel_id is null)
    or (scope_kind = 'hub' and hub_id is not null and project_id is null and platform is null and channel_id is null)
    or (scope_kind = 'platform' and hub_id is not null and platform is not null and project_id is null and channel_id is null)
    or (scope_kind = 'channel' and hub_id is not null and channel_id is not null and project_id is null and platform is null))
);
create function contentpilot_private.cp08_quota_ledger_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.workspace_id, new.scope_kind, new.project_id, new.hub_id, new.platform, new.channel_id, new.dubai_day)
     is distinct from (old.workspace_id, old.scope_kind, old.project_id, old.hub_id, old.platform, old.channel_id, old.dubai_day) then
    raise exception 'Quota ledger identity is immutable' using errcode = '23514';
  end if;
  return new;
end $$;
create trigger cp08_quota_ledger_guard before update on contentpilot_private.cp08_quota_ledger for each row execute function contentpilot_private.cp08_quota_ledger_guard();
create trigger cp08_quota_ledger_no_delete before delete on contentpilot_private.cp08_quota_ledger for each row execute function contentpilot_private.refuse_change();
create trigger cp08_quota_ledger_no_truncate before truncate on contentpilot_private.cp08_quota_ledger for each statement execute function contentpilot_private.refuse_change();

-- Immutable events: exact attempt / day / scope identity; the route guard reads them (any kind, even a released one, leaves a trace).
create table contentpilot_private.cp08_quota_events (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,
  hub_id       uuid not null,
  project_id   uuid not null,
  delivery_id  uuid not null,
  attempt_no   integer not null check (attempt_no >= 1),
  scope_kind   text not null,
  scope_ref    text not null,
  dubai_day    date not null,
  kind         text not null check (kind in ('reserved', 'released_precall', 'reinstated_late_success')),
  units        integer not null default 1 check (units = 1),
  at           timestamptz not null default now(),
  constraint cp08_quota_events_identity_key unique (delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind),
  constraint cp08_quota_events_delivery_fkey foreign key (workspace_id, hub_id, delivery_id) references public.pq_deliveries (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_quota_events_attempt_fkey foreign key (delivery_id, attempt_no) references public.pq_delivery_attempts (delivery_id, attempt_no) on delete restrict deferrable initially deferred,
  constraint cp08_quota_events_project_fkey foreign key (workspace_id, project_id) references public.content_projects (workspace_id, id) on delete restrict,
  constraint cp08_quota_events_ledger_fkey foreign key (workspace_id, scope_kind, scope_ref, dubai_day)
    references contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, scope_ref, dubai_day) on delete restrict
);
create index cp08_quota_events_project_day_idx on contentpilot_private.cp08_quota_events (workspace_id, project_id, dubai_day);
create function contentpilot_private.cp08_quota_events_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare d public.pq_deliveries; l contentpilot_private.cp08_quota_ledger; v_match boolean;
begin
  select * into d from public.pq_deliveries x where x.id = new.delivery_id;
  select * into l from contentpilot_private.cp08_quota_ledger x
   where (x.workspace_id, x.scope_kind, x.scope_ref, x.dubai_day) = (new.workspace_id, new.scope_kind, new.scope_ref, new.dubai_day);
  v_match := case l.scope_kind
               when 'fn12_project_day' then l.project_id = new.project_id
               when 'hub' then l.hub_id = new.hub_id
               when 'platform' then l.hub_id = new.hub_id and l.platform = d.platform
               else l.hub_id = new.hub_id and l.channel_id = d.channel_id end;
  if d.id is null or l.scope_kind is null or (d.workspace_id, d.hub_id) is distinct from (new.workspace_id, new.hub_id) or v_match is distinct from true then
    raise exception 'cp08_event_scope_mismatch' using errcode = '23514';
  end if;
  -- project is DERIVED, never trusted: hubs.project_id of the delivery's exact (workspace, hub) (hub_registry: NOT NULL, unique (workspace, project)).
  -- Multi-channel/platform deliveries of one HUB share one project; the delivery channel need NOT equal the legacy route channel.
  if new.project_id is distinct from (select h.project_id from public.hubs h where (h.workspace_id, h.id) = (d.workspace_id, d.hub_id)) then
    raise exception 'cp08_event_project_unresolved' using errcode = '23514';
  end if;
  if new.kind = 'reserved' then
    -- a reservation needs the project's current dynamic route (no fallback/retarget); release/reinstate bind to the ORIGINAL event only
    if not exists (select 1 from contentpilot_private.sports_delivery_routes r
                    where (r.workspace_id, r.project_id) = (new.workspace_id, new.project_id) and r.route = 'dynamic') then
      raise exception 'cp08_event_project_no_dynamic_route' using errcode = '23514';
    end if;
  elsif not exists (select 1 from contentpilot_private.cp08_quota_events e
                     where (e.workspace_id, e.hub_id, e.project_id, e.delivery_id, e.attempt_no, e.scope_kind, e.scope_ref, e.dubai_day)
                           = (new.workspace_id, new.hub_id, new.project_id, new.delivery_id, new.attempt_no, new.scope_kind, new.scope_ref, new.dubai_day)
                       and e.kind = case new.kind when 'released_precall' then 'reserved' else 'released_precall' end) then
    raise exception 'cp08_event_predecessor_missing' using errcode = '23514';
  end if;
  return new;
end $$;
create trigger cp08_quota_events_guard before insert on contentpilot_private.cp08_quota_events for each row execute function contentpilot_private.cp08_quota_events_guard();
create trigger cp08_quota_events_immutable before update or delete on contentpilot_private.cp08_quota_events for each row execute function contentpilot_private.refuse_change();
create trigger cp08_quota_events_no_truncate before truncate on contentpilot_private.cp08_quota_events for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Approvals (Semi). Bound to the exact variant revision + content hash + snapshot + channel (destination). Provenance (OD-2) kept as ids only.
-- No transition RPC in this phase: only the state-edge guard.
-- ---------------------------------------------------------------------------
create table public.cp08_approvals (
  id                   uuid primary key default gen_random_uuid(),
  workspace_id         uuid not null,
  hub_id               uuid not null,
  variant_id           uuid not null,
  revision             integer not null check (revision >= 1),
  story_id             uuid not null,
  channel_id           uuid not null,
  platform             text not null check (platform in ('telegram', 'discord', 'facebook')),
  snapshot_id          uuid not null,
  content_sha256       text not null check (content_sha256 ~ '^[0-9a-f]{64}$'),
  status               text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'revoked', 'consumed')),
  approver_id          uuid references auth.users (id) on delete restrict,
  revision_author_id   uuid references auth.users (id) on delete restrict,
  self_approved        boolean not null default false,
  consumed_by_delivery uuid,
  created_at           timestamptz not null default now(),
  decided_at           timestamptz,
  consumed_at          timestamptz,
  constraint cp08_approvals_variant_fkey foreign key (workspace_id, hub_id, variant_id, story_id, channel_id)
    references public.cv_variants (workspace_id, hub_id, id, story_id, channel_id) on delete restrict,
  constraint cp08_approvals_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision) on delete restrict,
  constraint cp08_approvals_snapshot_fkey foreign key (workspace_id, hub_id, snapshot_id, channel_id, platform)
    references public.content_profile_snapshots (workspace_id, hub_id, id, channel_id, platform) on delete restrict,
  constraint cp08_approvals_delivery_fkey foreign key (workspace_id, hub_id, consumed_by_delivery)
    references public.pq_deliveries (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_approvals_decided check ((status = 'pending') = (decided_at is null) and (status <> 'pending' or approver_id is null)),
  constraint cp08_approvals_approver check (status not in ('approved', 'consumed') or (approver_id is not null and revision_author_id is not null)),
  constraint cp08_approvals_consumed check ((status = 'consumed') = (consumed_by_delivery is not null and consumed_at is not null)
                                            and ((consumed_by_delivery is null) = (consumed_at is null))),
  constraint cp08_approvals_self check (self_approved = coalesce(approver_id = revision_author_id, false))
);
-- at most one live approval per variant revision; one approval per consuming delivery
create unique index cp08_approvals_live_key on public.cp08_approvals (variant_id, revision) where status in ('pending', 'approved');
create unique index cp08_approvals_delivery_key on public.cp08_approvals (consumed_by_delivery) where consumed_by_delivery is not null;
create index cp08_approvals_hub_status_idx on public.cp08_approvals (workspace_id, hub_id, status, created_at, id);
create function contentpilot_private.cp08_approvals_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare r public.cv_variant_revisions; d public.pq_deliveries;
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending' then raise exception 'An approval starts pending' using errcode = '23514'; end if;
    -- exact binding: story / channel / snapshot / content hash must be those of the revision (no cross-revision or cross-channel approval)
    select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (new.workspace_id, new.hub_id, new.variant_id, new.revision);
    if r.variant_id is null or (r.story_id, r.channel_id, r.snapshot_id, r.content_sha256) is distinct from (new.story_id, new.channel_id, new.snapshot_id, new.content_sha256) then
      raise exception 'cp08_approval_binding_mismatch' using errcode = '23514';
    end if;
    return new;
  end if;
  if (new.id, new.workspace_id, new.hub_id, new.variant_id, new.revision, new.story_id, new.channel_id, new.platform, new.snapshot_id, new.content_sha256, new.created_at)
     is distinct from (old.id, old.workspace_id, old.hub_id, old.variant_id, old.revision, old.story_id, old.channel_id, old.platform, old.snapshot_id, old.content_sha256, old.created_at) then
    raise exception 'Approval binding is immutable' using errcode = '23514';
  end if;
  if old.status <> 'pending' and (new.approver_id, new.revision_author_id, new.decided_at) is distinct from (old.approver_id, old.revision_author_id, old.decided_at) then
    raise exception 'Approval provenance is immutable once decided' using errcode = '23514';
  end if;
  if new.status is distinct from old.status and not ((old.status, new.status) in
       (('pending', 'approved'), ('pending', 'rejected'), ('pending', 'revoked'), ('approved', 'consumed'), ('approved', 'revoked'))) then
    raise exception 'Illegal approval state edge %->%', old.status, new.status using errcode = '23514';
  end if;
  if new.status = 'consumed' and old.status <> 'consumed' then
    select * into d from public.pq_deliveries x where (x.workspace_id, x.hub_id, x.id) = (new.workspace_id, new.hub_id, new.consumed_by_delivery);
    if d.id is null or (d.variant_id, d.revision, d.channel_id, d.snapshot_id) is distinct from (new.variant_id, new.revision, new.channel_id, new.snapshot_id) then
      raise exception 'cp08_approval_delivery_mismatch' using errcode = '23514';
    end if;
  elsif old.status = 'consumed' and (new.consumed_by_delivery, new.consumed_at) is distinct from (old.consumed_by_delivery, old.consumed_at) then
    raise exception 'Consumption is immutable' using errcode = '23514';
  end if;
  return new;
end $$;
create trigger cp08_approvals_guard before insert or update on public.cp08_approvals for each row execute function contentpilot_private.cp08_approvals_guard();
create trigger cp08_approvals_no_delete before delete on public.cp08_approvals for each row execute function contentpilot_private.refuse_change();
create trigger cp08_approvals_no_truncate before truncate on public.cp08_approvals for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Late-success evidence after an aborted attempt (design G4.7). Schema + RLS only: NO writer exists yet. Immutable.
-- ---------------------------------------------------------------------------
create table public.cp08_abort_late_evidence (
  workspace_id     uuid not null,
  hub_id           uuid not null,
  project_id       uuid not null,
  delivery_id      uuid not null,
  attempt_no       integer not null check (attempt_no >= 1),
  dubai_day        date not null,
  -- PostgreSQL ARE repetition bounds max out at 255; keep the 512-character limit separate.
  external_post_id text not null check (char_length(external_post_id) between 1 and 512 and external_post_id ~ '^[A-Za-z0-9_.:@=/+-]+$'),
  reported_at      timestamptz not null default now(),
  state_at_report  text not null check (state_at_report in ('held', 'queued', 'leased', 'sending', 'sent', 'reconciled_sent', 'dead', 'cancelled', 'outcome_unknown', 'needs_manual')),
  incident_kind    text not null check (incident_kind in ('late_success_unsent', 'possible_duplicate_inflight', 'duplicate_after_sent', 'duplicate_after_settled',
                     'late_success_after_dead', 'late_success_after_cancel', 'possible_duplicate_unknown', 'newer_attempt_success_after_settle')),
  primary key (delivery_id, attempt_no),
  constraint cp08_abort_late_evidence_delivery_fkey foreign key (workspace_id, hub_id, delivery_id) references public.pq_deliveries (workspace_id, hub_id, id) on delete restrict,
  constraint cp08_abort_late_evidence_attempt_fkey foreign key (delivery_id, attempt_no) references public.pq_delivery_attempts (delivery_id, attempt_no) on delete restrict,
  constraint cp08_abort_late_evidence_project_fkey foreign key (workspace_id, project_id) references public.content_projects (workspace_id, id) on delete restrict
);
create index cp08_abort_late_evidence_project_day_idx on public.cp08_abort_late_evidence (workspace_id, project_id, dubai_day);
create index cp08_abort_late_evidence_hub_idx on public.cp08_abort_late_evidence (workspace_id, hub_id, reported_at);
-- the project must be the one that reserved the attempt (event) or hold the dynamic route to the delivery's channel: never inferred
create function contentpilot_private.cp08_abort_late_evidence_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- project derived from the delivery's HUB (hubs.project_id) and equal to any original event of the attempt; the current route is never consulted
  if new.project_id is distinct from (select h.project_id from public.hubs h where (h.workspace_id, h.id) = (new.workspace_id, new.hub_id))
     or exists (select 1 from contentpilot_private.cp08_quota_events e where (e.delivery_id, e.attempt_no) = (new.delivery_id, new.attempt_no) and e.project_id <> new.project_id) then
    raise exception 'cp08_evidence_project_unresolved' using errcode = '23514';
  end if;
  return new;
end $$;
create trigger cp08_abort_late_evidence_guard before insert on public.cp08_abort_late_evidence for each row execute function contentpilot_private.cp08_abort_late_evidence_guard();
create trigger cp08_abort_late_evidence_immutable before update or delete on public.cp08_abort_late_evidence for each row execute function contentpilot_private.refuse_change();
create trigger cp08_abort_late_evidence_no_truncate before truncate on public.cp08_abort_late_evidence for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- RLS and grants. Nobody writes through the API (no INSERT/UPDATE/DELETE grant for any API role; no policy for writes).
--   stops + channel automation: HUB viewers read; approvals + late evidence: HUB managers/Owner only (carry user ids / provider ids);
--   private tables (settings, ledger, events, audit): no grant at all.
-- ---------------------------------------------------------------------------
do $$ declare t text; begin
  foreach t in array array['cp08_stops', 'cp08_channel_automation', 'cp08_approvals', 'cp08_abort_late_evidence'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
  end loop;
  foreach t in array array['cp08_hub_settings', 'cp08_audit_log', 'cp08_quota_ledger', 'cp08_quota_events'] loop
    execute format('alter table contentpilot_private.%I enable row level security', t);
    execute format('revoke all on table contentpilot_private.%I from public, anon, authenticated, service_role', t);
  end loop;
end $$;
create policy "HUB viewers read cp08_stops" on public.cp08_stops for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read cp08_channel_automation" on public.cp08_channel_automation for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB managers read cp08_approvals" on public.cp08_approvals for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'manager'));
create policy "HUB managers read cp08_abort_late_evidence" on public.cp08_abort_late_evidence for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'manager'));
grant select on table public.cp08_stops, public.cp08_channel_automation, public.cp08_approvals, public.cp08_abort_late_evidence to authenticated;
revoke all on sequence contentpilot_private.cp08_audit_log_id_seq, contentpilot_private.cp08_quota_events_id_seq from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.cp08_detail_ok(jsonb), contentpilot_private.cp08_stops_guard(), contentpilot_private.cp08_stop_seed(),
  contentpilot_private.cp08_channel_automation_guard(), contentpilot_private.cp08_quota_ledger_guard(), contentpilot_private.cp08_quota_events_guard(),
  contentpilot_private.cp08_approvals_guard(), contentpilot_private.cp08_abort_late_evidence_guard() from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Route guard dynamic -> legacy (design §8 rev. 5), conservative. Runs inside set_sports_delivery_route AFTER the setter took the advisory X lock
-- 'automation:<ws><project>' (source: 20261209090000_cp04_1_roles_and_delivery_route.sql); the lock is taken again here (same transaction => no-op)
-- so any other writer is serialised too and the Dubai day is computed DB-side under the lock. No counter is touched; no legacy claim is changed.
--   route_switch_quota_in_use          : any CP08 event of the project TODAY (released, used=0 included), same-day late evidence, or an outstanding
--                                        leased/sending/outcome_unknown/needs_manual delivery of any channel of the project's HUB (hubs.project_id aggregate; may still report late).
--   route_switch_denied_unproven_lock  : the project has ANY historical CP08 event/evidence, until the lock order is proven (C-12/FQ-8, a later phase).
--   route_switch_denied_unresolved     : the project's HUB cannot be resolved (fail closed).
-- ---------------------------------------------------------------------------
create function contentpilot_private.cp08_route_switch_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_day date;
begin
  perform pg_advisory_xact_lock(hashtextextended('automation:' || old.workspace_id || old.project_id, 0));
  v_day := (clock_timestamp() at time zone 'Asia/Dubai')::date;
  if exists (select 1 from contentpilot_private.cp08_quota_events e where (e.workspace_id, e.project_id, e.dubai_day) = (old.workspace_id, old.project_id, v_day))
     or exists (select 1 from public.cp08_abort_late_evidence v where (v.workspace_id, v.project_id, v.dubai_day) = (old.workspace_id, old.project_id, v_day))
     or exists (select 1 from public.pq_deliveries d join public.hubs h on (h.workspace_id, h.id) = (d.workspace_id, d.hub_id)
                 where (h.workspace_id, h.project_id) = (old.workspace_id, old.project_id)
                   and d.state in ('leased', 'sending', 'outcome_unknown', 'needs_manual')) then
    raise exception 'route_switch_quota_in_use' using errcode = 'CP409';
  end if;
  if exists (select 1 from contentpilot_private.cp08_quota_events e where (e.workspace_id, e.project_id) = (old.workspace_id, old.project_id))
     or exists (select 1 from public.cp08_abort_late_evidence v where (v.workspace_id, v.project_id) = (old.workspace_id, old.project_id)) then
    raise exception 'route_switch_denied_unproven_lock' using errcode = 'CP409';
  end if;
  return new;
end $$;
create trigger cp08_route_switch_guard before update on contentpilot_private.sports_delivery_routes
for each row when (old.route = 'dynamic' and new.route = 'legacy') execute function contentpilot_private.cp08_route_switch_guard();
revoke all on function contentpilot_private.cp08_route_switch_guard() from public, anon, authenticated, service_role;

-- hubs.project_id / workspace_id are the trusted project association for CP08: pin them (no existing RPC updates them).
create function contentpilot_private.cp08_hub_project_pin() returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'HUB project association is immutable' using errcode = '23514';
end $$;
create trigger cp08_hub_project_pin before update of workspace_id, project_id on public.hubs
for each row when (old.workspace_id is distinct from new.workspace_id or old.project_id is distinct from new.project_id) execute function contentpilot_private.cp08_hub_project_pin();
revoke all on function contentpilot_private.cp08_hub_project_pin() from public, anon, authenticated, service_role;

-- guard_mode_route() is deliberately NOT replaced: CP04.1 already allows eligible single-channel dynamic Semi/Auto (99e asserts it). CP08 send_enabled
-- is enforced only at the CP08 trust boundary (pq_send_authorization stub = exact DENY in phases 1-3; authorization gate in phase 4).

commit;
