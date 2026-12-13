-- CP07 phase 1: publishing queue schema (design docs/architecture/CP07_PUBLISHING_QUEUE_AND_DELIVERY_WORKERS.md §1, §2.1, §3.3, §5).
-- ONLY schema, RLS, per-HUB Off switch, dedicated worker registries (D-3), state-edge guards and the CP08 DENY hook stubs.
-- NOT here (later phases): claim/lease/fence RPCs, expire/finish, rate/retry/DLQ RPCs, reconcile. No entrypoint, worker, cron, network call or credential.
-- Additive: no CP04/05/06 or FN12 object is changed; only FOREIGN KEYs (restrict) point at CP04/05/06 tables. CP07 default Off (absent row = Off).
-- Rollback: supabase/rollback/20261213090000_cp07_queue_schema_down.sql (disposable DB / Owner-approved backup only; destroys CP07 data; run BEFORE CP06 down).
begin;

-- ---------------------------------------------------------------------------
-- Private: per-HUB switch (absent = Off), audit, config, worker registries (D-3), rate/fair state, dedup tombstones
-- ---------------------------------------------------------------------------
create table contentpilot_private.pq_hub_settings (
  workspace_id uuid not null,
  hub_id       uuid not null,
  enabled      boolean not null default false,
  set_by       uuid references auth.users (id) on delete set null,
  set_at       timestamptz not null default now(),
  primary key (workspace_id, hub_id),
  constraint pq_hub_settings_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create table contentpilot_private.pq_audit_log (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,
  hub_id       uuid not null,
  actor_id     uuid,
  action       text not null check (char_length(action) between 1 and 60),
  detail       jsonb not null default '{}'::jsonb check (pg_column_size(detail) <= 2048),
  at           timestamptz not null default now(),
  constraint pq_audit_log_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create trigger pq_audit_log_immutable before update or delete on contentpilot_private.pq_audit_log for each row execute function contentpilot_private.refuse_change();
create trigger pq_audit_log_no_truncate before truncate on contentpilot_private.pq_audit_log for each statement execute function contentpilot_private.refuse_change();

-- Hard caps live in SQL code (design §6): configuration may only lower a value, never exceed the cap. Unknown keys are refused.
create function contentpilot_private.pq_config_cap(p_key text) returns integer
language sql immutable set search_path = '' as $$
  select case p_key
    when 'worker_concurrency' then 16 when 'claim_batch' then 10 when 'lease_leased_s' then 120 when 'lease_sending_s' then 300
    when 'http_timeout_s' then 30 when 'lease_generation_s' then 1200 when 'generation_total_lease_s' then 1200
    when 'retry_max_delivery' then 8 when 'retry_max_generation' then 5 when 'backoff_cap_s' then 3600
    when 'inflight_channel' then 4 when 'inflight_hub' then 8 when 'inflight_platform' then 16
    when 'provider_429_rejects_telegram' then 1 when 'provider_429_rejects_discord' then 1 when 'provider_429_rejects_facebook' then 1
  end
$$;
create table contentpilot_private.pq_config (
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  key          text not null,
  value        integer not null,
  set_by       uuid references auth.users (id) on delete set null,
  set_at       timestamptz not null default now(),
  primary key (workspace_id, key)
);
create function contentpilot_private.pq_config_guard() returns trigger language plpgsql set search_path = '' as $$
declare v_cap integer := contentpilot_private.pq_config_cap(new.key); v_min integer;
begin
  if v_cap is null then raise exception 'Unknown configuration key' using errcode = 'CP706'; end if;
  -- provider_429_rejects_* are 0/1 flags (default off = absent); every other value is a positive number up to its hard cap
  v_min := case when new.key like 'provider_429_rejects_%' then 0 else 1 end; -- (a CASE inside IF ... THEN would end the expression early)
  if new.value < v_min or new.value > v_cap then
    raise exception 'Configuration value out of range' using errcode = 'CP706';
  end if;
  return new;
end $$;
create trigger pq_config_guard before insert or update on contentpilot_private.pq_config for each row execute function contentpilot_private.pq_config_guard();

-- D-3: dedicated principals. Same shape as sports_news_workers; no user may sit in two registries (and never in the news-worker registry).
create table contentpilot_private.pq_delivery_workers (
  workspace_id uuid primary key references public.workspaces (id) on delete cascade,
  user_id      uuid not null unique references auth.users (id) on delete cascade
);
create table contentpilot_private.pq_generation_workers (
  workspace_id uuid primary key references public.workspaces (id) on delete cascade,
  user_id      uuid not null unique references auth.users (id) on delete cascade
);
create function contentpilot_private.pq_worker_registry_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from contentpilot_private.sports_news_workers w where w.user_id = new.user_id)
     or exists (select 1 from contentpilot_private.pq_delivery_workers w where w.user_id = new.user_id)
     or exists (select 1 from contentpilot_private.pq_generation_workers w where w.user_id = new.user_id) then
    raise exception 'Principal already registered' using errcode = 'CP705';
  end if;
  return new;
end $$;
create trigger pq_delivery_workers_guard_ins before insert on contentpilot_private.pq_delivery_workers for each row execute function contentpilot_private.pq_worker_registry_guard();
create trigger pq_delivery_workers_guard_upd before update of user_id on contentpilot_private.pq_delivery_workers
  for each row when (old.user_id is distinct from new.user_id) execute function contentpilot_private.pq_worker_registry_guard();
create trigger pq_generation_workers_guard_ins before insert on contentpilot_private.pq_generation_workers for each row execute function contentpilot_private.pq_worker_registry_guard();
create trigger pq_generation_workers_guard_upd before update of user_id on contentpilot_private.pq_generation_workers
  for each row when (old.user_id is distinct from new.user_id) execute function contentpilot_private.pq_worker_registry_guard();
-- Gate (security invoker like can_run_news: only SECURITY DEFINER RPCs of later phases can read the private registry). Also refuses a user that
-- is in another worker registry even if that row was added later (cannot touch FN12), so no principal ever holds two worker powers.
create function contentpilot_private.can_run_delivery_worker(p_workspace_id uuid) returns boolean
language sql stable security invoker set search_path = '' as $$
  select exists (select 1 from contentpilot_private.pq_delivery_workers w
                  where w.workspace_id = p_workspace_id and w.user_id = (select auth.uid())
                    and public.has_workspace_role(w.workspace_id, array['member']::public.workspace_role[]))
     and not exists (select 1 from contentpilot_private.sports_news_workers n where n.user_id = (select auth.uid()))
     and not exists (select 1 from contentpilot_private.pq_generation_workers g where g.user_id = (select auth.uid()))
$$;
create function contentpilot_private.can_run_generation_worker(p_workspace_id uuid) returns boolean
language sql stable security invoker set search_path = '' as $$
  select exists (select 1 from contentpilot_private.pq_generation_workers w
                  where w.workspace_id = p_workspace_id and w.user_id = (select auth.uid())
                    and public.has_workspace_role(w.workspace_id, array['member']::public.workspace_role[]))
     and not exists (select 1 from contentpilot_private.sports_news_workers n where n.user_id = (select auth.uid()))
     and not exists (select 1 from contentpilot_private.pq_delivery_workers d where d.user_id = (select auth.uid()))
$$;

create table contentpilot_private.pq_rate_buckets (
  workspace_id   uuid not null references public.workspaces (id) on delete cascade,
  scope_kind     text not null check (scope_kind in ('platform', 'bot', 'channel')),
  scope_key      text not null check (char_length(scope_key) between 1 and 80),
  tokens         numeric not null check (tokens >= 0),
  capacity       numeric not null check (capacity > 0),
  refill_per_sec numeric not null check (refill_per_sec >= 0),
  updated_at     timestamptz not null default now(),
  primary key (workspace_id, scope_kind, scope_key),
  check (tokens <= capacity)
);
create table contentpilot_private.pq_fair_state (
  workspace_id   uuid not null,
  hub_id         uuid not null,
  last_served_at timestamptz,
  served_count   bigint not null default 0 check (served_count >= 0),
  primary key (workspace_id, hub_id),
  constraint pq_fair_state_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
-- N-TB: the logical key of a sent delivery is never reusable (no update/delete by any role); a repost is a new epoch.
create table contentpilot_private.pq_dedup_tombstones (
  workspace_id          uuid not null,
  hub_id                uuid not null,
  story_id              uuid not null,
  channel_id            uuid not null,
  repost_epoch          integer not null check (repost_epoch >= 0),
  idempotency_key       text not null check (idempotency_key ~ '^[0-9a-f]{64}$'),
  external_post_id_hash text check (external_post_id_hash ~ '^[0-9a-f]{64}$'),
  sent_at               timestamptz not null default now(),
  primary key (workspace_id, hub_id, story_id, channel_id, repost_epoch),
  unique (idempotency_key),
  constraint pq_dedup_tombstones_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create trigger pq_dedup_tombstones_immutable before update or delete on contentpilot_private.pq_dedup_tombstones for each row execute function contentpilot_private.refuse_change();
create trigger pq_dedup_tombstones_no_truncate before truncate on contentpilot_private.pq_dedup_tombstones for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- State machines (design §2.1 and §1.2). Edges outside these tables are refused by the trigger, whoever writes.
-- ---------------------------------------------------------------------------
create function contentpilot_private.pq_delivery_edge_ok(p_from text, p_to text) returns boolean
language sql immutable set search_path = '' as $$
  select p_from = p_to or (p_from, p_to) in (
    ('held', 'queued'), ('held', 'cancelled'),
    ('queued', 'leased'), ('queued', 'held'), ('queued', 'cancelled'),
    ('leased', 'queued'), ('leased', 'held'), ('leased', 'sending'), ('leased', 'cancelled'),
    ('sending', 'sent'), ('sending', 'queued'), ('sending', 'dead'), ('sending', 'outcome_unknown'),
    ('outcome_unknown', 'reconciled_sent'), ('outcome_unknown', 'queued'), ('outcome_unknown', 'needs_manual'),
    ('needs_manual', 'reconciled_sent'), ('needs_manual', 'queued'), ('needs_manual', 'cancelled'),
    ('dead', 'queued'), ('dead', 'needs_manual'),
    -- late_report: any non-terminal state except held
    ('queued', 'reconciled_sent'), ('leased', 'reconciled_sent'), ('sending', 'reconciled_sent'), ('dead', 'reconciled_sent'))
$$;
create function contentpilot_private.pq_job_edge_ok(p_from text, p_to text) returns boolean
language sql immutable set search_path = '' as $$
  select p_from = p_to or (p_from, p_to) in (
    ('queued', 'leased'), ('queued', 'cancelled'), ('leased', 'queued'), ('leased', 'running'), ('leased', 'cancelled'),
    ('running', 'succeeded'), ('running', 'failed_retryable'), ('running', 'dead'), ('running', 'outcome_unknown'),
    ('failed_retryable', 'queued'), ('failed_retryable', 'dead'),
    -- an ambiguous generation call exits only through the CP06 settle/reconcile path, never back to queued (no blind LLM re-call)
    ('outcome_unknown', 'succeeded'), ('outcome_unknown', 'dead'))
$$;

-- ---------------------------------------------------------------------------
-- Public tables (RLS select for HUB viewers; no API write; writes only via SECURITY DEFINER RPCs of later phases)
-- ---------------------------------------------------------------------------
create table public.pq_generation_jobs (
  id              uuid primary key default gen_random_uuid(),
  workspace_id    uuid not null,
  hub_id          uuid not null,
  selection_id    uuid not null,
  batch_id        uuid not null,
  state           text not null default 'queued' check (state in ('queued', 'leased', 'running', 'succeeded', 'failed_retryable', 'dead', 'outcome_unknown', 'cancelled')),
  attempt_count   integer not null default 0 check (attempt_count >= 0),
  max_attempts    integer not null default 3 check (max_attempts between 1 and 5),
  next_attempt_at timestamptz not null default now(),
  last_error_code text check (last_error_code ~ '^[a-z][a-z0-9_]{0,39}$'),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  completed_at    timestamptz,
  constraint pq_generation_jobs_batch_key unique (workspace_id, hub_id, batch_id),
  constraint pq_generation_jobs_scope_key unique (workspace_id, hub_id, id),
  constraint pq_generation_jobs_batch_fkey foreign key (workspace_id, hub_id, batch_id) references public.cv_generation_batches (workspace_id, hub_id, id) on delete restrict,
  check (attempt_count <= max_attempts),
  check ((completed_at is not null) = (state in ('succeeded', 'cancelled')))
);
create table public.pq_deliveries (
  id                uuid primary key default gen_random_uuid(),
  workspace_id      uuid not null,
  hub_id            uuid not null,
  story_id          uuid not null,
  channel_id        uuid not null,
  platform          text not null check (platform in ('telegram', 'discord', 'facebook')),
  variant_id        uuid not null,
  repost_epoch      integer not null default 0 check (repost_epoch >= 0),
  revision          integer not null check (revision >= 1),
  snapshot_id       uuid not null,
  asset_id          uuid not null,
  spec_key          text not null check (spec_key in ('telegram_photo', 'discord_image', 'facebook_post')),
  credential_version integer not null check (credential_version >= 1),
  state             text not null default 'held' check (state in ('held', 'queued', 'leased', 'sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual', 'dead', 'cancelled')),
  attempt_count     integer not null default 0 check (attempt_count >= 0),
  max_attempts      integer not null default 5 check (max_attempts between 1 and 8),
  next_attempt_at   timestamptz not null default now(),
  external_post_id  text check (char_length(external_post_id) between 1 and 512),
  -- stable across revisions (D-2): sha256 of the logical key, never of the revision
  idempotency_key   text not null check (idempotency_key ~ '^[0-9a-f]{64}$'
                      and idempotency_key = encode(sha256(convert_to(workspace_id::text || '|' || hub_id::text || '|' || story_id::text || '|' || channel_id::text || '|' || repost_epoch::text, 'UTF8')), 'hex')),
  last_error_code   text check (last_error_code ~ '^[a-z][a-z0-9_]{0,39}$'),
  held_reason       text check (held_reason ~ '^[a-z][a-z0-9_]{0,39}$'),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  completed_at      timestamptz,
  -- entry into outcome_unknown, stamped by the guard only (needs_manual deadline anchor; updated_at is touched by every update)
  unknown_since     timestamptz,
  constraint pq_deliveries_logical_key unique (workspace_id, hub_id, story_id, channel_id, repost_epoch),
  constraint pq_deliveries_scope_key unique (workspace_id, hub_id, id),
  constraint pq_deliveries_idempotency_key_key unique (idempotency_key),
  -- variant <-> story <-> channel binding (cv_variants_owner_key): a delivery cannot name another story's variant
  constraint pq_deliveries_variant_fkey foreign key (workspace_id, hub_id, variant_id, story_id, channel_id)
    references public.cv_variants (workspace_id, hub_id, id, story_id, channel_id) on delete restrict,
  constraint pq_deliveries_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision) on delete restrict,
  constraint pq_deliveries_snapshot_fkey foreign key (workspace_id, hub_id, snapshot_id, channel_id, platform)
    references public.content_profile_snapshots (workspace_id, hub_id, id, channel_id, platform) on delete restrict,
  constraint pq_deliveries_derivative_fkey foreign key (workspace_id, hub_id, story_id, asset_id, spec_key)
    references public.cv_image_derivatives (workspace_id, hub_id, story_id, asset_id, spec_key) on delete restrict,
  check (attempt_count <= max_attempts),
  check (external_post_id is null or state in ('sent', 'reconciled_sent')),
  check ((completed_at is not null) = (state in ('sent', 'reconciled_sent', 'cancelled')))
);
create index pq_deliveries_claim_idx on public.pq_deliveries (workspace_id, hub_id, next_attempt_at, id) where state = 'queued';
create index pq_deliveries_state_idx on public.pq_deliveries (workspace_id, hub_id, state);
create table public.pq_delivery_attempts (
  workspace_id     uuid not null,
  hub_id           uuid not null,
  delivery_id      uuid not null,
  attempt_no       integer not null check (attempt_no >= 1),
  variant_id       uuid not null,
  revision         integer not null check (revision >= 1),
  started_at       timestamptz not null default now(),
  ended_at         timestamptz,
  outcome          text not null default 'unknown' check (outcome in ('sent', 'rejected', 'rate_limited', 'transient_prelive', 'unknown', 'late_report')),
  error_code       text check (error_code ~ '^[a-z][a-z0-9_]{0,39}$'),
  external_post_id text check (char_length(external_post_id) between 1 and 512),
  primary key (delivery_id, attempt_no),
  constraint pq_delivery_attempts_delivery_fkey foreign key (workspace_id, hub_id, delivery_id)
    references public.pq_deliveries (workspace_id, hub_id, id) on delete restrict,
  constraint pq_delivery_attempts_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision) on delete restrict,
  check (ended_at is null or ended_at >= started_at),
  check (external_post_id is null or outcome in ('sent', 'late_report'))
);
create table public.pq_dead_letters (
  id                uuid primary key default gen_random_uuid(),
  workspace_id      uuid not null,
  hub_id            uuid not null,
  delivery_id       uuid,
  generation_job_id uuid,
  reason_code       text not null check (reason_code ~ '^[a-z][a-z0-9_]{0,39}$'),
  -- no token / fence / worker / credential material (N-8); small and structured
  final_state       jsonb not null default '{}'::jsonb check (jsonb_typeof(final_state) = 'object' and pg_column_size(final_state) <= 2048
                      and not (final_state ?| array['lease_token', 'fence', 'worker_id', 'token', 'credential', 'secret'])),
  dead_at           timestamptz not null default now(),
  resolved_by       uuid references auth.users (id) on delete set null,
  resolution        text check (resolution in ('requeued', 'abandoned')),
  constraint pq_dead_letters_delivery_fkey foreign key (workspace_id, hub_id, delivery_id)
    references public.pq_deliveries (workspace_id, hub_id, id) on delete restrict,
  constraint pq_dead_letters_job_fkey foreign key (workspace_id, hub_id, generation_job_id)
    references public.pq_generation_jobs (workspace_id, hub_id, id) on delete restrict,
  check ((delivery_id is null) <> (generation_job_id is null))
);

-- N-LS: lease secrets live in private tables only (one row per job; fence only ever grows).
create table contentpilot_private.pq_leases (
  id                bigint generated always as identity primary key,
  delivery_id       uuid references public.pq_deliveries (id) on delete cascade,
  generation_job_id uuid references public.pq_generation_jobs (id) on delete cascade,
  lease_token       uuid,
  fence             bigint not null default 0 check (fence >= 0),
  worker_id         uuid,
  lease_expires_at  timestamptz,
  check ((delivery_id is null) <> (generation_job_id is null)),
  check ((lease_token is null) = (worker_id is null) and (lease_token is null) = (lease_expires_at is null))
);
create unique index pq_leases_delivery_key on contentpilot_private.pq_leases (delivery_id) where delivery_id is not null;
create unique index pq_leases_job_key on contentpilot_private.pq_leases (generation_job_id) where generation_job_id is not null;
-- N-LS / late_report: the fence of each `sending` attempt, authenticated by a hash of its lease token (a small fence number alone is guessable).
create table contentpilot_private.pq_attempt_fences (
  delivery_id      uuid not null,
  attempt_no       integer not null,
  fence            bigint not null check (fence >= 1),
  lease_token_hash text not null check (lease_token_hash ~ '^[0-9a-f]{64}$'),
  primary key (delivery_id, attempt_no),
  foreign key (delivery_id, attempt_no) references public.pq_delivery_attempts (delivery_id, attempt_no) on delete cascade
);

-- ---------------------------------------------------------------------------
-- Guards
-- ---------------------------------------------------------------------------
create function contentpilot_private.pq_deliveries_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.state <> 'held' or new.attempt_count <> 0 or new.external_post_id is not null or new.last_error_code is not null or new.completed_at is not null then
      raise exception 'A delivery starts held' using errcode = 'CP703';
    end if;
    return new;
  end if;
  if (new.id, new.workspace_id, new.hub_id, new.story_id, new.channel_id, new.platform, new.variant_id, new.repost_epoch, new.idempotency_key, new.created_at)
     is distinct from (old.id, old.workspace_id, old.hub_id, old.story_id, old.channel_id, old.platform, old.variant_id, old.repost_epoch, old.idempotency_key, old.created_at) then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  if new.attempt_count < old.attempt_count then raise exception 'Immutable record' using errcode = '42501'; end if;
  if not contentpilot_private.pq_delivery_edge_ok(old.state, new.state) then raise exception 'Transition not allowed' using errcode = 'CP703'; end if;
  new.updated_at := now();
  new.unknown_since := case when new.state <> 'outcome_unknown' then old.unknown_since when old.state <> 'outcome_unknown' then now() else old.unknown_since end;
  return new;
end $$;
create trigger pq_deliveries_guard before insert or update on public.pq_deliveries for each row execute function contentpilot_private.pq_deliveries_guard();
create function contentpilot_private.pq_generation_jobs_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.state <> 'queued' or new.attempt_count <> 0 or new.completed_at is not null then raise exception 'A job starts queued' using errcode = 'CP703'; end if;
    return new;
  end if;
  if (new.id, new.workspace_id, new.hub_id, new.selection_id, new.batch_id, new.created_at) is distinct from (old.id, old.workspace_id, old.hub_id, old.selection_id, old.batch_id, old.created_at)
     or new.attempt_count < old.attempt_count then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  if not contentpilot_private.pq_job_edge_ok(old.state, new.state) then raise exception 'Transition not allowed' using errcode = 'CP703'; end if;
  new.updated_at := now();
  return new;
end $$;
create trigger pq_generation_jobs_guard before insert or update on public.pq_generation_jobs for each row execute function contentpilot_private.pq_generation_jobs_guard();
-- attempts: variant must be the delivery's variant; identity immutable; settled once (ended_at set => frozen)
create function contentpilot_private.pq_attempts_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if not exists (select 1 from public.pq_deliveries d where (d.workspace_id, d.hub_id, d.id, d.variant_id) = (new.workspace_id, new.hub_id, new.delivery_id, new.variant_id)) then
      raise exception 'Attempt does not match its delivery' using errcode = 'CP703';
    end if;
    return new;
  end if;
  if old.ended_at is not null
     or (new.workspace_id, new.hub_id, new.delivery_id, new.attempt_no, new.variant_id, new.revision, new.started_at)
        is distinct from (old.workspace_id, old.hub_id, old.delivery_id, old.attempt_no, old.variant_id, old.revision, old.started_at) then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger pq_delivery_attempts_guard before insert or update on public.pq_delivery_attempts for each row execute function contentpilot_private.pq_attempts_guard();
-- the fence is monotonic and the lease row never changes owner; fence rows of attempts are written once
create function contentpilot_private.pq_leases_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.fence < old.fence or (new.delivery_id, new.generation_job_id) is distinct from (old.delivery_id, old.generation_job_id) then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger pq_leases_guard before update on contentpilot_private.pq_leases for each row execute function contentpilot_private.pq_leases_guard();
create trigger pq_attempt_fences_immutable before update on contentpilot_private.pq_attempt_fences for each row execute function contentpilot_private.refuse_change();
create trigger pq_dead_letters_identity before update on public.pq_dead_letters for each row
  when ((old.id, old.workspace_id, old.hub_id, old.delivery_id, old.generation_job_id, old.reason_code, old.final_state, old.dead_at)
        is distinct from (new.id, new.workspace_id, new.hub_id, new.delivery_id, new.generation_job_id, new.reason_code, new.final_state, new.dead_at))
  execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- RLS and grants: HUB viewers read; nobody writes through the API; private tables have no grant at all
-- ---------------------------------------------------------------------------
do $$ declare t text; begin
  foreach t in array array['pq_generation_jobs', 'pq_deliveries', 'pq_delivery_attempts', 'pq_dead_letters'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.has_hub_access(workspace_id, hub_id, ''viewer''))', 'HUB viewers read ' || t, t);
  end loop;
end $$;
grant select on table public.pq_generation_jobs, public.pq_delivery_attempts, public.pq_dead_letters to authenticated;
-- the idempotency key is internal: expose every other (non-secret) column
grant select (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, state,
  attempt_count, max_attempts, next_attempt_at, external_post_id, last_error_code, held_reason, created_at, updated_at, completed_at) on table public.pq_deliveries to authenticated;
do $$ declare t text; begin
  foreach t in array array['pq_hub_settings', 'pq_audit_log', 'pq_config', 'pq_delivery_workers', 'pq_generation_workers', 'pq_rate_buckets', 'pq_fair_state',
    'pq_dedup_tombstones', 'pq_leases', 'pq_attempt_fences'] loop
    execute format('alter table contentpilot_private.%I enable row level security', t);
    execute format('revoke all on table contentpilot_private.%I from public, anon, authenticated, service_role', t);
  end loop;
end $$;
revoke all on sequence contentpilot_private.pq_audit_log_id_seq, contentpilot_private.pq_leases_id_seq from public, anon, authenticated, service_role;
revoke all on function contentpilot_private.pq_config_cap(text), contentpilot_private.pq_config_guard(), contentpilot_private.pq_worker_registry_guard(),
  contentpilot_private.can_run_delivery_worker(uuid), contentpilot_private.can_run_generation_worker(uuid),
  contentpilot_private.pq_delivery_edge_ok(text, text), contentpilot_private.pq_job_edge_ok(text, text), contentpilot_private.pq_deliveries_guard(),
  contentpilot_private.pq_generation_jobs_guard(), contentpilot_private.pq_attempts_guard(), contentpilot_private.pq_leases_guard()
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Off switch (class N gate + Owner control) and CP08 DENY hook stubs
-- ---------------------------------------------------------------------------
-- Class N gate (design §5.1): absent row = Off. FOR SHARE serialises against a racing disable (FOR UPDATE).
create function contentpilot_private.pq_assert_enabled(p_workspace_id uuid, p_hub_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v boolean;
begin
  select s.enabled into v from contentpilot_private.pq_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) for share;
  if v is distinct from true then raise exception 'feature_disabled' using errcode = 'CP701'; end if;
end $$;
-- Owner control, both directions, audited. Independent of cp06_hub_settings (D-8'). Owner check first (42501 for everybody else).
create function public.set_pq_hub_enabled(p_workspace_id uuid, p_hub_id uuid, p_enabled boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change this' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  insert into contentpilot_private.pq_hub_settings (workspace_id, hub_id, enabled, set_by, set_at)
  values (p_workspace_id, p_hub_id, coalesce(p_enabled, false), (select auth.uid()), now())
  on conflict (workspace_id, hub_id) do update set enabled = excluded.enabled, set_by = excluded.set_by, set_at = excluded.set_at;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'set_pq_hub_enabled', jsonb_build_object('enabled', coalesce(p_enabled, false)));
  return coalesce(p_enabled, false);
end $$;
-- CP08 hooks (design §5.3, D-7): CP07 ships DENY stubs; CP08 replaces them. Until then no path can release or send a delivery.
create function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
create function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
revoke all on function contentpilot_private.pq_assert_enabled(uuid, uuid), contentpilot_private.pq_send_authorization(uuid), contentpilot_private.pq_release_authorization(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.set_pq_hub_enabled(uuid, uuid, boolean) from public, anon, authenticated, service_role;
grant execute on function public.set_pq_hub_enabled(uuid, uuid, boolean) to authenticated;
commit;
