-- CP06 step 2a/2b: content variant engine — additive DB foundation (schema + RLS + first RPCs). See
-- docs/architecture/CP06_CONTENT_VARIANT_ENGINE_AND_SHARED_IMAGES.md §3, §5. NOT activated: per-HUB switch defaults Off (absent row = Off),
-- no entrypoint, no runner, no model/network call, no service-role use.
--
-- In this migration: stories, immutable source revisions, claim-bound facts + evidence spans (hash re-verified in the DB), selections with
-- pinned sources/facts/channels (composite keys to HUB, channel, platform, CP05 snapshot), variants + immutable revisions + fact links,
-- append-only outcomes / QC rows, active-revision pointer with a version (CAS), HUB switch + audit log, NOLOGIN engine role and the first RPCs.
-- NOT in this migration (tracked): batches, budget ledger (step 4), images/derivatives (step 3), differentiation rounds, create_variant_selection,
-- record_generation_result, activate_variant_revision (needs image binding), reads get_*.
-- Only CP05 touch: one additive unique constraint on content_profile_snapshots. Rollback: supabase/rollback/20261211090000_cp06_variant_engine_core_down.sql
-- (disposable DB only; destroys CP06 data; must run BEFORE the CP05 down script because it reuses contentpilot_private.refuse_change()).
begin;

-- Engine authority (design §5.2): the only grantee of fact-writing RPCs. NOLOGIN; how a runner assumes it is Owner decision D-13 (activation blocker).
-- Fresh disposable Supabase migrates as a non-superuser: never ALTER ROLE superuser-only attributes (42501).
-- New role: plain CREATE ROLE defaults are already nosuperuser/nocreaterole/nocreatedb/noreplication/nobypassrls.
-- Pre-existing role: fail closed on any unsafe privilege (never silently keep or downgrade); only then pin NOINHERIT if needed.
do $$
declare r pg_roles;
begin
  select * into r from pg_roles where rolname = 'contentpilot_cp06_engine';
  if not found then
    create role contentpilot_cp06_engine nologin noinherit;
  else
    if r.rolcanlogin or r.rolsuper or r.rolcreaterole or r.rolcreatedb or r.rolreplication or r.rolbypassrls then
      raise exception 'contentpilot_cp06_engine pre-exists with unsafe privileges; refusing to continue' using errcode = '42501';
    end if;
    if r.rolinherit then alter role contentpilot_cp06_engine noinherit; end if;
  end if;
end $$;
grant usage on schema public to contentpilot_cp06_engine;

-- The only CP05 touch (design §3.1): lets a selection channel bind (snapshot, channel, platform) together.
alter table public.content_profile_snapshots
  add constraint content_profile_snapshots_hub_channel_platform_key unique (workspace_id, hub_id, id, channel_id, platform);

-- ---------------------------------------------------------------------------
-- Private: per-HUB switch (absent = Off) and append-only audit
-- ---------------------------------------------------------------------------
create table contentpilot_private.cp06_hub_settings (
  workspace_id uuid not null,
  hub_id       uuid not null,
  enabled      boolean not null default false,
  set_by       uuid references auth.users (id) on delete set null,
  set_at       timestamptz not null default now(),
  primary key (workspace_id, hub_id),
  constraint cp06_hub_settings_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create table contentpilot_private.cv_audit_log (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,
  hub_id       uuid not null,
  actor_id     uuid,
  action       text not null check (char_length(action) between 1 and 60),
  detail       jsonb not null default '{}'::jsonb check (pg_column_size(detail) <= 2048),
  at           timestamptz not null default now(),
  constraint cv_audit_log_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create trigger cv_audit_log_immutable before update or delete on contentpilot_private.cv_audit_log
for each row execute function contentpilot_private.refuse_change();
create trigger cv_audit_log_no_truncate before truncate on contentpilot_private.cv_audit_log
for each statement execute function contentpilot_private.refuse_change();

-- ---------------------------------------------------------------------------
-- Stories, sources, facts, evidence (all immutable)
-- ---------------------------------------------------------------------------
create table public.cv_stories (
  id                uuid primary key default gen_random_uuid(),
  workspace_id      uuid not null,
  hub_id            uuid not null,
  event_key         text not null check (char_length(event_key) between 8 and 128),
  identity_version  text not null check (identity_version ~ '^[a-z0-9][a-z0-9._-]{1,31}$'),
  identity_resolved boolean not null,
  follows_story_id  uuid,
  created_at        timestamptz not null default now(),
  constraint cv_stories_hub_key unique (workspace_id, hub_id, id),
  constraint cv_stories_event_key unique (workspace_id, hub_id, event_key),
  constraint cv_stories_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict,
  constraint cv_stories_follows_fkey foreign key (workspace_id, hub_id, follows_story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict
);

create table public.cv_source_revisions (
  workspace_id   uuid not null,
  hub_id         uuid not null,
  story_id       uuid not null,
  revision       integer not null check (revision >= 1),
  source_url     text not null check (source_url ~ '^https?://[^[:space:]]+$' and char_length(source_url) <= 2048),
  content_sha256 text not null check (content_sha256 ~ '^[0-9a-f]{64}$'),
  title          text not null check (char_length(title) <= 300),
  summary        text not null check (char_length(summary) <= 4000),
  created_at     timestamptz not null default now(),
  primary key (story_id, revision),
  constraint cv_source_revisions_key unique (workspace_id, hub_id, story_id, revision),
  constraint cv_source_revisions_content_key unique (story_id, source_url, content_sha256),
  constraint cv_source_revisions_story_fkey foreign key (workspace_id, hub_id, story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict
);

create table public.cv_facts (
  workspace_id uuid not null,
  hub_id       uuid not null,
  story_id     uuid not null,
  fact_id      text not null check (fact_id ~ '^f_[0-9a-f]{16}$'),
  claim_sha256 text not null check (claim_sha256 ~ '^[0-9a-f]{64}$'),
  predicate    text not null check (predicate in ('match_result', 'transfer_fee', 'transfer_status', 'contract_length', 'injury_duration', 'availability', 'appointment', 'quote')),
  subject      text not null check (char_length(subject) between 1 and 200),
  object       text check (char_length(object) <= 200),
  value        text check (char_length(value) <= 100),
  unit         text check (unit in ('goals', 'eur', 'usd', 'gbp', 'vnd', 'days', 'weeks', 'months', 'years', 'minutes')),
  stage        text check (stage in ('interest', 'talks', 'agreed', 'medical', 'completed', 'denied')),
  polarity     text not null check (polarity in ('affirmed', 'negated')),
  modality     text not null check (modality in ('stated', 'reported', 'rumour', 'hedged')),
  attributed_to text check (char_length(attributed_to) <= 200),
  claim        jsonb not null check (jsonb_typeof(claim) = 'object' and pg_column_size(claim) <= 4096),
  created_at   timestamptz not null default now(),
  primary key (story_id, fact_id),
  constraint cv_facts_key unique (workspace_id, hub_id, story_id, fact_id),
  constraint cv_facts_claim_key unique (story_id, claim_sha256),
  -- a reported/rumour/hedged claim must keep its source attribution (D-14); the engine cannot store it bare.
  constraint cv_facts_attribution check (modality = 'stated' or attributed_to is not null or modality = 'hedged'),
  constraint cv_facts_story_fkey foreign key (workspace_id, hub_id, story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict
);

create table public.cv_fact_evidence (
  workspace_id    uuid not null,
  hub_id          uuid not null,
  story_id        uuid not null,
  fact_id         text not null,
  source_revision integer not null,
  field           text not null check (field in ('title', 'summary')),
  span_start      integer not null check (span_start >= 0),
  span_end        integer not null check (span_end > span_start),
  span_sha256     text not null check (span_sha256 ~ '^[0-9a-f]{64}$'),
  primary key (story_id, fact_id, source_revision, field, span_start, span_end),
  constraint cv_fact_evidence_fact_fkey foreign key (workspace_id, hub_id, story_id, fact_id) references public.cv_facts (workspace_id, hub_id, story_id, fact_id) on delete restrict,
  constraint cv_fact_evidence_source_fkey foreign key (workspace_id, hub_id, story_id, source_revision) references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict
);
-- The DB re-verifies that the span bytes hash to span_sha256 inside the PINNED immutable source text (defence in depth: sentence boundary,
-- negation/hedge and claim support are validated by TS validateEvidence, not provable in SQL). TS offsets are UTF-16 code units, PG substr is
-- code points: identical only for BMP text, so a source field containing an astral character (e.g. emoji) fails closed here (tracked gap).
create function contentpilot_private.cv_check_evidence() returns trigger language plpgsql set search_path = '' as $$
declare t text;
begin
  select case new.field when 'title' then r.title else r.summary end into t from public.cv_source_revisions r
   where (r.workspace_id, r.hub_id, r.story_id, r.revision) = (new.workspace_id, new.hub_id, new.story_id, new.source_revision);
  if t is null or t ~ E'[\\U00010000-\\U0010FFFF]' or new.span_end > char_length(t)
     or encode(sha256(convert_to(substr(t, new.span_start + 1, new.span_end - new.span_start), 'UTF8')), 'hex') <> new.span_sha256 then
    raise exception 'Invalid evidence span' using errcode = '22023';
  end if;
  return new;
end $$;
create trigger cv_fact_evidence_verify before insert on public.cv_fact_evidence for each row execute function contentpilot_private.cv_check_evidence();

-- ---------------------------------------------------------------------------
-- Selections (snapshot of what generation may use) — immutable
-- ---------------------------------------------------------------------------
create table public.cv_selections (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null,
  hub_id         uuid not null,
  story_id       uuid not null,
  request_key    text not null check (char_length(request_key) between 8 and 200),
  snapshot_hash  text not null check (snapshot_hash ~ '^[0-9a-f]{64}$'),
  requested_by   uuid references auth.users (id) on delete set null,
  policy_version text not null,
  policy_hash    text not null,
  qc_code_version text not null check (char_length(qc_code_version) between 1 and 64),
  created_at     timestamptz not null default now(),
  constraint cv_selections_hub_key unique (workspace_id, hub_id, id),
  constraint cv_selections_story_key unique (workspace_id, hub_id, id, story_id),
  constraint cv_selections_request_key unique (workspace_id, hub_id, story_id, request_key),
  constraint cv_selections_story_fkey foreign key (workspace_id, hub_id, story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict,
  constraint cv_selections_policy_fkey foreign key (policy_version, policy_hash) references public.content_policy_versions (policy_version, policy_hash) on delete restrict
);

create table public.cv_selection_sources (
  workspace_id    uuid not null,
  hub_id          uuid not null,
  selection_id    uuid not null,
  story_id        uuid not null,
  source_revision integer not null,
  primary key (selection_id, source_revision),
  constraint cv_selection_sources_selection_fkey foreign key (workspace_id, hub_id, selection_id, story_id) references public.cv_selections (workspace_id, hub_id, id, story_id) on delete restrict,
  constraint cv_selection_sources_source_fkey foreign key (workspace_id, hub_id, story_id, source_revision) references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict
);

create table public.cv_selection_facts (
  workspace_id uuid not null,
  hub_id       uuid not null,
  selection_id uuid not null,
  story_id     uuid not null,
  fact_id      text not null,
  conflict     boolean not null default false,
  primary key (selection_id, fact_id),
  constraint cv_selection_facts_key unique (workspace_id, hub_id, selection_id, story_id, fact_id),
  constraint cv_selection_facts_selection_fkey foreign key (workspace_id, hub_id, selection_id, story_id) references public.cv_selections (workspace_id, hub_id, id, story_id) on delete restrict,
  constraint cv_selection_facts_fact_fkey foreign key (workspace_id, hub_id, story_id, fact_id) references public.cv_facts (workspace_id, hub_id, story_id, fact_id) on delete restrict
);
-- A pinned fact needs >= 1 evidence span in a revision pinned by the same selection (design §3.1).
create function contentpilot_private.cv_check_selection_fact() returns trigger language plpgsql set search_path = '' as $$
begin
  if not exists (select 1 from public.cv_fact_evidence e join public.cv_selection_sources s
                   on s.selection_id = new.selection_id and s.story_id = e.story_id and s.source_revision = e.source_revision
                  where e.story_id = new.story_id and e.fact_id = new.fact_id) then
    raise exception 'Fact has no evidence in a pinned source revision' using errcode = '22023';
  end if;
  return new;
end $$;
create trigger cv_selection_facts_verify before insert on public.cv_selection_facts for each row execute function contentpilot_private.cv_check_selection_fact();

create table public.cv_selection_channels (
  workspace_id uuid not null,
  hub_id       uuid not null,
  selection_id uuid not null,
  story_id     uuid not null,
  channel_id   uuid not null,
  platform     text not null check (platform in ('telegram', 'discord', 'facebook')),
  snapshot_id  uuid not null,
  eligibility  jsonb not null default '{}'::jsonb check (jsonb_typeof(eligibility) = 'object' and pg_column_size(eligibility) <= 2048),
  primary key (selection_id, channel_id),
  constraint cv_selection_channels_key unique (workspace_id, hub_id, selection_id, channel_id, story_id, snapshot_id),
  constraint cv_selection_channels_outcome_key unique (workspace_id, hub_id, selection_id, channel_id, story_id),
  constraint cv_selection_channels_selection_fkey foreign key (workspace_id, hub_id, selection_id, story_id) references public.cv_selections (workspace_id, hub_id, id, story_id) on delete restrict,
  constraint cv_selection_channels_channel_fkey foreign key (workspace_id, hub_id, channel_id, platform) references public.social_channels (workspace_id, hub_id, id, platform) on delete restrict,
  constraint cv_selection_channels_snapshot_fkey foreign key (workspace_id, hub_id, snapshot_id, channel_id, platform)
    references public.content_profile_snapshots (workspace_id, hub_id, id, channel_id, platform) on delete restrict
);

-- ---------------------------------------------------------------------------
-- Variants: one logical row per (story, channel); immutable numbered revisions; pointer with a version (CAS)
-- ---------------------------------------------------------------------------
create table public.cv_variants (
  id              uuid primary key default gen_random_uuid(),
  workspace_id    uuid not null,
  hub_id          uuid not null,
  story_id        uuid not null,
  channel_id      uuid not null,
  platform        text not null check (platform in ('telegram', 'discord', 'facebook')),
  active_revision integer,
  pointer_seq     bigint not null default 0,
  created_at      timestamptz not null default now(),
  constraint cv_variants_target_key unique (workspace_id, hub_id, story_id, channel_id),
  constraint cv_variants_owner_key unique (workspace_id, hub_id, id, story_id, channel_id),
  constraint cv_variants_story_fkey foreign key (workspace_id, hub_id, story_id) references public.cv_stories (workspace_id, hub_id, id) on delete restrict,
  constraint cv_variants_channel_fkey foreign key (workspace_id, hub_id, channel_id, platform) references public.social_channels (workspace_id, hub_id, id, platform) on delete restrict
);

create table public.cv_variant_revisions (
  workspace_id       uuid not null,
  hub_id             uuid not null,
  variant_id         uuid not null,
  revision           integer not null check (revision >= 1),
  story_id           uuid not null,
  channel_id         uuid not null,
  selection_id       uuid not null,
  snapshot_id        uuid not null,
  kind               text not null default 'generated' check (kind in ('generated', 'human_edit')),
  generation_attempt integer not null default 1 check (generation_attempt between 1 and 10),
  batch_id           uuid,
  output_id          text check (char_length(output_id) <= 100),
  headline           text check (char_length(headline) <= 300),
  body               text check (char_length(body) <= 4000),
  cta                text check (char_length(cta) <= 300),
  rendered_text      text not null check (char_length(rendered_text) between 1 and 4000),
  segments           jsonb not null check (jsonb_typeof(segments) = 'array' and jsonb_array_length(segments) <= 40 and pg_column_size(segments) <= 65536),
  content_sha256     text not null check (content_sha256 ~ '^[0-9a-f]{64}$'
                       and content_sha256 = encode(sha256(convert_to(rendered_text, 'UTF8')), 'hex')),
  model_id           text check (char_length(model_id) <= 100),
  prompt_hash        text check (prompt_hash ~ '^[0-9a-f]{64}$'),
  qc_code_version    text not null check (char_length(qc_code_version) between 1 and 64),
  created_at         timestamptz not null default now(),
  primary key (variant_id, revision),
  constraint cv_variant_revisions_fact_key unique (workspace_id, hub_id, variant_id, revision, selection_id, story_id),
  constraint cv_variant_revisions_outcome_key unique (variant_id, revision, selection_id, channel_id, story_id),
  constraint cv_variant_revisions_batch_key unique (batch_id, output_id),
  constraint cv_variant_revisions_scope_key unique (workspace_id, hub_id, variant_id, revision),
  constraint cv_variant_revisions_variant_fkey foreign key (workspace_id, hub_id, variant_id, story_id, channel_id)
    references public.cv_variants (workspace_id, hub_id, id, story_id, channel_id) on delete restrict,
  constraint cv_variant_revisions_selection_fkey foreign key (workspace_id, hub_id, selection_id, channel_id, story_id, snapshot_id)
    references public.cv_selection_channels (workspace_id, hub_id, selection_id, channel_id, story_id, snapshot_id) on delete restrict
);
alter table public.cv_variants add constraint cv_variants_active_fkey
  foreign key (id, active_revision) references public.cv_variant_revisions (variant_id, revision) on delete restrict;

create table public.cv_variant_revision_facts (
  workspace_id uuid not null,
  hub_id       uuid not null,
  variant_id   uuid not null,
  revision     integer not null,
  selection_id uuid not null,
  story_id     uuid not null,
  fact_id      text not null,
  segment_seq  integer not null check (segment_seq between 0 and 39),
  primary key (variant_id, revision, fact_id, segment_seq),
  constraint cv_variant_revision_facts_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision, selection_id, story_id)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, selection_id, story_id) on delete restrict,
  constraint cv_variant_revision_facts_pinned_fkey foreign key (workspace_id, hub_id, selection_id, story_id, fact_id)
    references public.cv_selection_facts (workspace_id, hub_id, selection_id, story_id, fact_id) on delete restrict
);

create table public.cv_channel_outcomes (
  workspace_id uuid not null,
  hub_id       uuid not null,
  selection_id uuid not null,
  channel_id   uuid not null,
  story_id     uuid not null,
  seq          bigint not null check (seq >= 1),
  outcome      text not null check (outcome in ('candidate', 'qc_fail', 'qc_text_pass', 'qc_pass', 'skipped', 'incomplete', 'item_invalid')),
  reason_code  text check (reason_code in ('channel_ineligible', 'no_image', 'facts_unresolved', 'budget_exhausted', 'profile_unresolvable', 'language_unsupported',
                 'story_unresolved', 'missing_output', 'batch_rejected', 'call_ambiguous', 'call_failed', 'discarded_hub_off', 'insufficient_differentiation')),
  variant_id   uuid,
  revision     integer,
  created_at   timestamptz not null default now(),
  primary key (selection_id, channel_id, seq),
  -- no candidate is ever fabricated: skipped/incomplete rows carry no revision; every revision-bearing outcome points at a real one.
  constraint cv_channel_outcomes_shape check ((variant_id is null) = (revision is null)
    and (outcome not in ('skipped', 'incomplete') or (reason_code is not null and revision is null))),
  constraint cv_channel_outcomes_channel_fkey foreign key (workspace_id, hub_id, selection_id, channel_id, story_id)
    references public.cv_selection_channels (workspace_id, hub_id, selection_id, channel_id, story_id) on delete restrict,
  -- the revision must belong to THIS selection + channel + story (MATCH SIMPLE: skipped/incomplete rows carry none)
  constraint cv_channel_outcomes_revision_fkey foreign key (variant_id, revision, selection_id, channel_id, story_id)
    references public.cv_variant_revisions (variant_id, revision, selection_id, channel_id, story_id) on delete restrict
);

create table public.cv_variant_qc_results (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null,
  hub_id       uuid not null,
  variant_id   uuid not null,
  revision     integer not null,
  rule_id      text not null check (char_length(rule_id) between 1 and 40),
  result       text not null check (result in ('pass', 'fail')),
  reason_code  text check (char_length(reason_code) <= 60),
  segment_seq  integer check (segment_seq between 0 and 39),
  detail       text check (char_length(detail) <= 200),
  constraint cv_variant_qc_results_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision) on delete restrict
);
create index cv_variant_qc_results_revision_idx on public.cv_variant_qc_results (variant_id, revision);

-- Immutability: every CP06 record is append-only; cv_variants may only move its pointer (and only by +1, see below).
do $$ declare t text; begin
  foreach t in array array['cv_stories', 'cv_source_revisions', 'cv_facts', 'cv_fact_evidence', 'cv_selections', 'cv_selection_sources', 'cv_selection_facts',
    'cv_selection_channels', 'cv_variant_revisions', 'cv_variant_revision_facts', 'cv_channel_outcomes', 'cv_variant_qc_results'] loop
    execute format('create trigger %I before update or delete on public.%I for each row execute function contentpilot_private.refuse_change()', t || '_immutable', t);
    execute format('create trigger %I before truncate on public.%I for each statement execute function contentpilot_private.refuse_change()', t || '_no_truncate', t);
  end loop;
end $$;
create trigger cv_variants_no_delete before delete on public.cv_variants for each row execute function contentpilot_private.refuse_change();
create trigger cv_variants_no_truncate before truncate on public.cv_variants for each statement execute function contentpilot_private.refuse_change();
create function contentpilot_private.cv_variants_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.id, new.workspace_id, new.hub_id, new.story_id, new.channel_id, new.platform, new.created_at)
     is distinct from (old.id, old.workspace_id, old.hub_id, old.story_id, old.channel_id, old.platform, old.created_at) then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  if new.active_revision is distinct from old.active_revision then
    if new.pointer_seq <> old.pointer_seq + 1 then raise exception 'Stale pointer' using errcode = 'CP604'; end if;
  elsif new.pointer_seq <> old.pointer_seq then
    raise exception 'Immutable record' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger cv_variants_guard before update on public.cv_variants for each row execute function contentpilot_private.cv_variants_guard();

-- ---------------------------------------------------------------------------
-- RLS: SELECT only for HUB viewers; no direct write for any API role
-- ---------------------------------------------------------------------------
do $$ declare t text; begin
  foreach t in array array['cv_stories', 'cv_source_revisions', 'cv_facts', 'cv_fact_evidence', 'cv_selections', 'cv_selection_sources', 'cv_selection_facts',
    'cv_selection_channels', 'cv_variants', 'cv_variant_revisions', 'cv_variant_revision_facts', 'cv_channel_outcomes', 'cv_variant_qc_results'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.has_hub_access(workspace_id, hub_id, ''viewer''))', 'HUB viewers read ' || t, t);
  end loop;
end $$;
alter table contentpilot_private.cp06_hub_settings enable row level security;
alter table contentpilot_private.cv_audit_log enable row level security;
revoke all on table contentpilot_private.cp06_hub_settings, contentpilot_private.cv_audit_log from public, anon, authenticated, service_role;
revoke all on sequence contentpilot_private.cv_audit_log_id_seq from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Internal helpers
-- ---------------------------------------------------------------------------
-- Class N gate (design §3.4): absent row = Off. FOR SHARE so a racing disable (FOR UPDATE) is serialised.
create function contentpilot_private.cp06_assert_enabled(p_workspace_id uuid, p_hub_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v boolean;
begin
  select s.enabled into v from contentpilot_private.cp06_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) for share;
  if v is distinct from true then raise exception 'feature_disabled' using errcode = 'CP601'; end if;
end $$;
-- Compare-and-set of the active pointer; used by activate/deactivate RPCs (activate lands with the image binding, step 3).
create function contentpilot_private.cv_set_active_revision(p_variant_id uuid, p_expected_seq bigint, p_revision integer) returns bigint
language plpgsql security definer set search_path = '' as $$
declare v public.cv_variants;
begin
  select * into v from public.cv_variants where id = p_variant_id for update;
  if not found then raise exception 'Variant not found' using errcode = 'CP404'; end if;
  if v.pointer_seq <> p_expected_seq then raise exception 'Stale pointer' using errcode = 'CP604'; end if;
  if v.active_revision is not distinct from p_revision then return v.pointer_seq; end if; -- already there: no-op
  update public.cv_variants set active_revision = p_revision, pointer_seq = v.pointer_seq + 1 where id = p_variant_id;
  return v.pointer_seq + 1;
end $$;
revoke all on function contentpilot_private.cp06_assert_enabled(uuid, uuid), contentpilot_private.cv_set_active_revision(uuid, bigint, integer),
  contentpilot_private.cv_check_evidence(), contentpilot_private.cv_check_selection_fact(), contentpilot_private.cv_variants_guard()
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- RPCs
-- ---------------------------------------------------------------------------
-- C (Owner control, always allowed): both directions, audited. Owner check first (42501 for everybody else, no oracle).
create function public.set_cp06_hub_enabled(p_workspace_id uuid, p_hub_id uuid, p_enabled boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change this' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  insert into contentpilot_private.cp06_hub_settings (workspace_id, hub_id, enabled, set_by, set_at)
  values (p_workspace_id, p_hub_id, coalesce(p_enabled, false), (select auth.uid()), now())
  on conflict (workspace_id, hub_id) do update set enabled = excluded.enabled, set_by = excluded.set_by, set_at = excluded.set_at;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'set_cp06_hub_enabled', jsonb_build_object('enabled', coalesce(p_enabled, false)));
  return coalesce(p_enabled, false);
end $$;

-- N (engine only): story + first source revision. Same event_key with a different identity is an idempotency CONFLICT, never an overwrite.
create function public.create_canonical_story(p_workspace_id uuid, p_hub_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_content_sha256 text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_story public.cv_stories;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story_key:' || p_hub_id || ':' || p_event_key, 0));
  select * into v_story from public.cv_stories s where (s.workspace_id, s.hub_id, s.event_key) = (p_workspace_id, p_hub_id, p_event_key);
  if found then
    -- Retry = same identity AND the same first source (url, hash, title, summary). Anything else is a conflict: appending a changed source
    -- is append_source_revision's job, and same hash with different text must never be accepted.
    if (v_story.identity_version, v_story.identity_resolved, v_story.follows_story_id)
       is distinct from (p_identity_version, p_identity_resolved, p_follows_story_id)
       or not exists (select 1 from public.cv_source_revisions r where r.story_id = v_story.id and r.revision = 1
                        and (r.source_url, r.content_sha256, r.title, r.summary) = (p_source_url, p_content_sha256, p_title, p_summary)) then
      raise exception 'idempotency_conflict' using errcode = 'CP602';
    end if;
    return v_story.id;
  end if;
  insert into public.cv_stories (workspace_id, hub_id, event_key, identity_version, identity_resolved, follows_story_id)
  values (p_workspace_id, p_hub_id, p_event_key, p_identity_version, p_identity_resolved, p_follows_story_id) returning * into v_story;
  insert into public.cv_source_revisions (workspace_id, hub_id, story_id, revision, source_url, content_sha256, title, summary)
  values (p_workspace_id, p_hub_id, v_story.id, 1, p_source_url, p_content_sha256, p_title, p_summary);
  return v_story.id;
end $$;

-- N (engine only): immutable append; same (url, sha) returns the existing revision (idempotent).
create function public.append_source_revision(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_source_url text, p_title text, p_summary text,
  p_content_sha256 text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_rev integer; v_same boolean;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  if not exists (select 1 from public.cv_stories s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_story_id)) then
    raise exception 'Story not found' using errcode = 'CP404';
  end if;
  select r.revision, (r.title, r.summary) = (p_title, p_summary) into v_rev, v_same from public.cv_source_revisions r
   where (r.story_id, r.source_url, r.content_sha256) = (p_story_id, p_source_url, p_content_sha256);
  if found then
    if not v_same then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if; -- same hash, different text
    return v_rev;
  end if;
  insert into public.cv_source_revisions (workspace_id, hub_id, story_id, revision, source_url, content_sha256, title, summary)
  select p_workspace_id, p_hub_id, p_story_id, coalesce(max(r.revision), 0) + 1, p_source_url, p_content_sha256, p_title, p_summary
    from public.cv_source_revisions r where r.story_id = p_story_id
  returning revision into v_rev;
  return v_rev;
end $$;

-- N (engine only). p_facts: [{claim:{...Claim as in src/lib/variants/claims.ts}, fact_id, claim_sha256, evidence:[{source_revision, field, start, end, span_sha256}]}].
-- Same claim_sha256 => extra evidence only; same fact_id with a different claim => fact_id_collision. The span hash is re-verified against the
-- stored immutable source by trigger. TS validateEvidence MUST run before this call (integration acceptance, tracked): the DB cannot judge sentence
-- boundaries, negation or support.
-- TRUSTED INGESTION IS GATED: claim_sha256 / fact_id are NOT recomputed here (canonicalJson has no SQL twin yet; no TS/SQL parity fixtures),
-- so the DB does not verify them. Only the engine role may call this and D-13 blocks activation until parity or a verified caller exists.
create function public.add_story_facts(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_facts jsonb) returns integer
language plpgsql security definer set search_path = '' as $$
declare f jsonb; e jsonb; c jsonb; v_n integer := 0; v_existing public.cv_facts;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if jsonb_typeof(p_facts) <> 'array' or jsonb_array_length(p_facts) > 40 then raise exception 'Invalid facts' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  if not exists (select 1 from public.cv_stories s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_story_id)) then
    raise exception 'Story not found' using errcode = 'CP404';
  end if;
  for f in select * from jsonb_array_elements(p_facts) loop
    c := f -> 'claim';
    select * into v_existing from public.cv_facts x where x.story_id = p_story_id and (x.fact_id = f ->> 'fact_id' or x.claim_sha256 = f ->> 'claim_sha256');
    -- the full stored claim must equal the supplied one: a matching id/hash with different claim JSON is a conflict, never extra evidence
    if found and ((v_existing.fact_id, v_existing.claim_sha256) is distinct from (f ->> 'fact_id', f ->> 'claim_sha256')
                  or v_existing.claim is distinct from c) then
      raise exception 'fact_id_collision' using errcode = 'CP603';
    end if;
    if not found then
      insert into public.cv_facts (workspace_id, hub_id, story_id, fact_id, claim_sha256, predicate, subject, object, value, unit, stage, polarity, modality, attributed_to, claim)
      values (p_workspace_id, p_hub_id, p_story_id, f ->> 'fact_id', f ->> 'claim_sha256', c ->> 'predicate', c ->> 'subject', c ->> 'object', c ->> 'value', c ->> 'unit',
              c ->> 'stage', c ->> 'polarity', c ->> 'modality', c ->> 'attributedTo', c);
      v_n := v_n + 1;
    end if;
    if jsonb_typeof(f -> 'evidence') is distinct from 'array' or jsonb_array_length(f -> 'evidence') not between 1 and 8 then
      raise exception 'Invalid facts' using errcode = '22023';
    end if;
    for e in select * from jsonb_array_elements(f -> 'evidence') loop
      insert into public.cv_fact_evidence (workspace_id, hub_id, story_id, fact_id, source_revision, field, span_start, span_end, span_sha256)
      values (p_workspace_id, p_hub_id, p_story_id, f ->> 'fact_id', (e ->> 'source_revision')::integer, e ->> 'field', (e ->> 'start')::integer,
              (e ->> 'end')::integer, e ->> 'span_sha256')
      on conflict do nothing;
    end loop;
  end loop;
  return v_n;
end $$;

-- X (risk-reducing, always allowed, manager): clears the pointer with CAS on pointer_seq.
create function public.deactivate_variant_revision(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_expected_seq bigint) returns bigint
language plpgsql security definer set search_path = '' as $$
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if not exists (select 1 from public.cv_variants v where (v.workspace_id, v.hub_id, v.id) = (p_workspace_id, p_hub_id, p_variant_id)) then
    raise exception 'Variant not found' using errcode = 'CP404';
  end if;
  return contentpilot_private.cv_set_active_revision(p_variant_id, p_expected_seq, null);
end $$;

revoke all on function public.set_cp06_hub_enabled(uuid, uuid, boolean), public.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text),
  public.append_source_revision(uuid, uuid, uuid, text, text, text, text), public.add_story_facts(uuid, uuid, uuid, jsonb),
  public.deactivate_variant_revision(uuid, uuid, uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function public.set_cp06_hub_enabled(uuid, uuid, boolean), public.deactivate_variant_revision(uuid, uuid, uuid, bigint) to authenticated;
grant execute on function public.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text),
  public.append_source_revision(uuid, uuid, uuid, text, text, text, text), public.add_story_facts(uuid, uuid, uuid, jsonb) to contentpilot_cp06_engine;
commit;
