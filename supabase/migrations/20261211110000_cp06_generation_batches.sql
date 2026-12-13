-- CP06 step 2d: generation batch planning (design §4.1–§4.3, §5.2). Additive: config table, two append-only tables, one engine-only RPC.
-- Class N (refused while the HUB switch is Off). NO provider call, no claim, no reservation, no settlement: those need the budget ledger (step 4) and
-- claim_batch_for_send (step 3). record_generation_result is therefore DELIBERATELY NOT implemented here (it must not exist without a claim + budget CAS).
-- Inputs from the engine role (trusted, like add_story_facts; D-13): per channel {channel_id, compat_key (sha256 of the resolved effective profile
-- constraints, TS profile.ts), language (resolved effective profile language)}. The DB cannot recompute them; it enforces everything it CAN: scope,
-- selection membership, vi-only, D-8 selection_cap, bounded attempts, call cap, terminal/ambiguous exclusion, K=10 batch size, sorted opaque output_map.
-- Rollback: supabase/rollback/20261211110000_cp06_generation_batches_down.sql
begin;

-- D-8 selection_cap per HUB. NO setter RPC yet (Owner-only set_generation_budget lands with step 4); absent row => generation refused. Tests seed it as superuser.
create table contentpilot_private.cp06_generation_config (
  workspace_id  uuid not null,
  hub_id        uuid not null,
  selection_cap integer not null check (selection_cap between 1 and 500),
  primary key (workspace_id, hub_id),
  constraint cp06_generation_config_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
alter table contentpilot_private.cp06_generation_config enable row level security;
revoke all on table contentpilot_private.cp06_generation_config from public, anon, authenticated, service_role;

create table public.cv_generation_batches (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  hub_id       uuid not null,
  selection_id uuid not null,
  story_id     uuid not null,
  platform     text not null check (platform in ('telegram', 'discord', 'facebook')),
  compat_key   text not null check (compat_key ~ '^[0-9a-f]{64}$'),
  attempt      integer not null check (attempt between 1 and 2),
  chunk        integer not null check (chunk >= 0),
  reason       text not null check (reason in ('initial', 'regenerate', 'retry')),
  output_map   jsonb not null check (jsonb_typeof(output_map) = 'object' and pg_column_size(output_map) <= 1024),
  status       text not null default 'planned' check (status in ('planned', 'claimed', 'sent', 'settled', 'ambiguous', 'cancelled')),
  created_at   timestamptz not null default now(),
  constraint cv_generation_batches_scope_key unique (workspace_id, hub_id, id),
  constraint cv_generation_batches_slot_key unique (selection_id, platform, compat_key, attempt, chunk),
  constraint cv_generation_batches_owner_key unique (workspace_id, hub_id, id, selection_id, story_id, attempt),
  constraint cv_generation_batches_selection_fkey foreign key (workspace_id, hub_id, selection_id, story_id)
    references public.cv_selections (workspace_id, hub_id, id, story_id) on delete restrict
);
-- One row per (batch, channel): relational, scope-checked copy of output_map. One batch per channel per attempt.
create table public.cv_batch_channels (
  workspace_id uuid not null,
  hub_id       uuid not null,
  batch_id     uuid not null,
  selection_id uuid not null,
  story_id     uuid not null,
  channel_id   uuid not null,
  attempt      integer not null,
  output_id    text not null check (output_id ~ '^o[0-9]{1,2}$'),
  primary key (batch_id, channel_id),
  constraint cv_batch_channels_output_key unique (batch_id, output_id),
  constraint cv_batch_channels_attempt_key unique (selection_id, channel_id, attempt),
  constraint cv_batch_channels_batch_fkey foreign key (workspace_id, hub_id, batch_id, selection_id, story_id, attempt)
    references public.cv_generation_batches (workspace_id, hub_id, id, selection_id, story_id, attempt) on delete restrict,
  constraint cv_batch_channels_channel_fkey foreign key (workspace_id, hub_id, selection_id, channel_id, story_id)
    references public.cv_selection_channels (workspace_id, hub_id, selection_id, channel_id, story_id) on delete restrict
);
-- cv_generation_batches / cv_batch_channels stay immutable (the opaque mapping never changes). The LIVE status of a batch is the separate
-- cv_batch_state row with a legal-transition guard (CAS + terminal states); cv_generation_batches.status is only the plan-time marker ('planned').
-- Frozen initial plan (one per selection): hash of the plannable channels' (channel, compat_key, language) + B. Replay with a changed payload CONFLICTS.
create table public.cv_batch_plans (
  selection_id    uuid primary key,
  workspace_id    uuid not null,
  hub_id          uuid not null,
  story_id        uuid not null,
  plan_hash       text not null check (plan_hash ~ '^[0-9a-f]{64}$'),
  initial_batches integer not null check (initial_batches >= 0),
  channels        integer not null check (channels >= 0),
  created_at      timestamptz not null default now(),
  constraint cv_batch_plans_selection_fkey foreign key (workspace_id, hub_id, selection_id, story_id)
    references public.cv_selections (workspace_id, hub_id, id, story_id) on delete restrict
);
create trigger cv_batch_plans_immutable before update or delete on public.cv_batch_plans for each row execute function contentpilot_private.refuse_change();
create trigger cv_batch_plans_no_truncate before truncate on public.cv_batch_plans for each statement execute function contentpilot_private.refuse_change();

-- Live batch state. Mutated only by SECURITY DEFINER RPCs (no API grants); the guard enforces legal transitions, write-once identity and terminal states.
create table public.cv_batch_state (
  batch_id       uuid primary key,
  workspace_id   uuid not null,
  hub_id         uuid not null,
  status         text not null default 'planned' check (status in ('planned', 'reserved', 'sent', 'failed_definitive', 'ambiguous',
                   'reconciled_consumed', 'reconciled_actual', 'reconciled_released')),
  request_hash   text check (request_hash ~ '^[0-9a-f]{64}$'),
  claim_token    uuid,
  claimed_at     timestamptz,
  reservation_id uuid,
  updated_at     timestamptz not null default now(),
  constraint cv_batch_state_claim_shape check ((claim_token is null) = (claimed_at is null)
    and (claim_token is not null) = (status not in ('planned', 'reserved'))),
  constraint cv_batch_state_batch_fkey foreign key (workspace_id, hub_id, batch_id)
    references public.cv_generation_batches (workspace_id, hub_id, id) on delete restrict
);
create function contentpilot_private.cv_batch_state_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op <> 'UPDATE' then raise exception 'cv_batch_state is not deletable' using errcode = 'CP615'; end if;
  if (new.batch_id, new.workspace_id, new.hub_id) is distinct from (old.batch_id, old.workspace_id, old.hub_id)
     or (old.request_hash is not null and new.request_hash is distinct from old.request_hash)
     or (old.claim_token is not null and new.claim_token is distinct from old.claim_token) then
    raise exception 'cv_batch_state identity is write-once' using errcode = 'CP615';
  end if;
  if (old.status, new.status) not in (('planned', 'reserved'), ('reserved', 'planned'), ('reserved', 'sent'), ('sent', 'failed_definitive'), ('sent', 'ambiguous'),
       ('ambiguous', 'reconciled_consumed'), ('ambiguous', 'reconciled_actual'), ('ambiguous', 'reconciled_released')) then
    raise exception 'illegal batch transition % -> %', old.status, new.status using errcode = 'CP615';
  end if;
  new.updated_at := now();
  return new;
end $$;
revoke all on function contentpilot_private.cv_batch_state_guard() from public, anon, authenticated, service_role;
create trigger cv_batch_state_guard before update or delete on public.cv_batch_state for each row execute function contentpilot_private.cv_batch_state_guard();
create trigger cv_batch_state_no_truncate before truncate on public.cv_batch_state for each statement execute function contentpilot_private.refuse_change();
create trigger cv_generation_batches_immutable before update or delete on public.cv_generation_batches for each row execute function contentpilot_private.refuse_change();
create trigger cv_generation_batches_no_truncate before truncate on public.cv_generation_batches for each statement execute function contentpilot_private.refuse_change();
create trigger cv_batch_channels_immutable before update or delete on public.cv_batch_channels for each row execute function contentpilot_private.refuse_change();
create trigger cv_batch_channels_no_truncate before truncate on public.cv_batch_channels for each statement execute function contentpilot_private.refuse_change();
do $$ declare t text; begin
  foreach t in array array['cv_generation_batches', 'cv_batch_channels', 'cv_batch_plans', 'cv_batch_state'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.has_hub_access(workspace_id, hub_id, ''viewer''))', 'HUB viewers read ' || t, t);
  end loop;
end $$;


-- Returns the number of batches newly planned.
-- Initial (attempt 1) = ONE frozen plan: the payload must cover every plannable channel; the plan hash (channel|compat_key|language) and B are stored, a replay
-- with the same payload plans 0, a changed payload CONFLICTS (CP612) - never a silent skip. Attempt 2 (reason regenerate|retry): only channels with an attempt-1 batch,
-- the SAME compat_key as attempt 1, and a retryable latest outcome (regenerate <- qc_fail; retry <- incomplete|item_invalid, never call_ambiguous).
-- qc_text_pass is never regenerated here (a differentiation verdict turns it into qc_fail first, design §5.5).
create function public.create_generation_batches(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_channels jsonb, p_reason text, p_attempt integer)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_sel public.cv_selections; v_cap integer; v_total integer; v_b integer; v_have integer; v_new integer; v_assertable boolean; v_plan_row public.cv_batch_plans;
  e jsonb; v_cid uuid; v_latest public.cv_channel_outcomes; v_sc public.cv_selection_channels; v_seen uuid[] := array[]::uuid[]; v_n integer; v_plan jsonb := '[]'::jsonb;
  v_plannable uuid[]; v_hash text; v_prev_key text;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_reason not in ('initial', 'regenerate', 'retry') or p_attempt is null or p_attempt not between 1 and 2 or (p_reason = 'initial') <> (p_attempt = 1)
     or p_channels is null or jsonb_typeof(p_channels) <> 'array' or jsonb_array_length(p_channels) not between 1 and 500 then
    raise exception 'Invalid batch request' using errcode = '22023';
  end if;
  select * into v_sel from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || v_sel.story_id, 0));
  -- D-8: no configured selection_cap => generation refused; a selection larger than the cap is refused (never truncated).
  select c.selection_cap into v_cap from contentpilot_private.cp06_generation_config c where (c.workspace_id, c.hub_id) = (p_workspace_id, p_hub_id);
  if v_cap is null then raise exception 'generation_config_missing' using errcode = 'CP608'; end if;
  select count(*) into v_total from public.cv_selection_channels sc where sc.selection_id = p_selection_id;
  if v_total > v_cap then raise exception 'selection_cap_exceeded' using errcode = 'CP609'; end if;
  -- every pinned conflict-free fact is the only assertable material; none => nothing may be generated.
  v_assertable := exists (select 1 from public.cv_selection_facts f where f.selection_id = p_selection_id and not f.conflict);

  -- pass 1: structure, duplicates, scope (no writes)
  for e in select x from jsonb_array_elements(p_channels) x loop
    if jsonb_typeof(e) <> 'object' or e ->> 'channel_id' is null or e ->> 'channel_id' !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or coalesce(e ->> 'compat_key', '') !~ '^[0-9a-f]{64}$' or coalesce(e ->> 'language', '') !~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$' then
      raise exception 'Invalid batch request' using errcode = '22023';
    end if;
    v_cid := (e ->> 'channel_id')::uuid;
    if v_cid = any (v_seen) then raise exception 'Invalid batch request' using errcode = '22023'; end if;  -- duplicates rejected, as in selection
    v_seen := v_seen || v_cid;
    if not exists (select 1 from public.cv_selection_channels sc where (sc.selection_id, sc.channel_id) = (p_selection_id, v_cid)) then
      raise exception 'Channel not in selection' using errcode = 'CP404';
    end if;
  end loop;

  select * into v_plan_row from public.cv_batch_plans bp where bp.selection_id = p_selection_id;
  if p_attempt = 1 then
    -- plannable = resolved snapshot and not already durably skipped. The payload must cover all of them (a partial initial plan would grow the call cap).
    select coalesce(array_agg(sc.channel_id order by sc.channel_id), array[]::uuid[]) into v_plannable from public.cv_selection_channels sc
     where sc.selection_id = p_selection_id and sc.snapshot_id is not null
       and (select o.outcome from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (sc.selection_id, sc.channel_id) order by o.seq desc limit 1) is distinct from 'skipped';
    if exists (select 1 from unnest(v_plannable) u where u <> all (v_seen)) then raise exception 'Incomplete initial plan' using errcode = '22023'; end if;
    select encode(sha256(convert_to(coalesce(string_agg((x ->> 'channel_id') || '|' || (x ->> 'compat_key') || '|' || (x ->> 'language'), E'\n' order by x ->> 'channel_id'), ''), 'UTF8')), 'hex')
      into v_hash from jsonb_array_elements(p_channels) x where (x ->> 'channel_id')::uuid = any (v_plannable);
    if v_plan_row.selection_id is not null then
      if v_plan_row.plan_hash <> v_hash then raise exception 'plan_conflict' using errcode = 'CP612'; end if;
      return 0;  -- exact replay
    end if;
  elsif v_plan_row.selection_id is null then
    raise exception 'Channel not eligible for attempt 2' using errcode = 'CP610';  -- no frozen initial plan => nothing to retry
  end if;

  -- pass 2: per channel (ascending id => stable lock/insert order)
  for e in select x from jsonb_array_elements(p_channels) x order by x ->> 'channel_id' loop
    v_cid := (e ->> 'channel_id')::uuid;
    select * into v_sc from public.cv_selection_channels sc where (sc.selection_id, sc.channel_id) = (p_selection_id, v_cid);
    select * into v_latest from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, v_cid) order by o.seq desc limit 1;
    if p_attempt = 1 then
      -- unresolved snapshot / ineligible channels already carry their durable skipped outcome from the selection: never generated.
      continue when v_sc.snapshot_id is null or v_latest.outcome = 'skipped';
    else
      select b.compat_key into v_prev_key from public.cv_batch_channels bc join public.cv_generation_batches b on b.id = bc.batch_id
       where (bc.selection_id, bc.channel_id, bc.attempt) = (p_selection_id, v_cid, 1);
      if v_prev_key is null then raise exception 'Channel not eligible for attempt 2' using errcode = 'CP610'; end if;
      if v_prev_key <> e ->> 'compat_key' then raise exception 'plan_conflict' using errcode = 'CP612'; end if;
      continue when exists (select 1 from public.cv_batch_channels b where (b.selection_id, b.channel_id, b.attempt) = (p_selection_id, v_cid, 2));  -- idempotent membership FIRST
      continue when v_latest.outcome = 'skipped';
      if v_latest.outcome is null or v_latest.reason_code = 'call_ambiguous'
         or not ((p_reason = 'regenerate' and v_latest.outcome = 'qc_fail') or (p_reason = 'retry' and v_latest.outcome in ('incomplete', 'item_invalid'))) then
        raise exception 'Channel not eligible for attempt 2' using errcode = 'CP610';
      end if;
    end if;
    select coalesce(max(o.seq), 0) + 1 into v_n from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (p_selection_id, v_cid);
    if e ->> 'language' <> 'vi' then
      insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
      values (p_workspace_id, p_hub_id, p_selection_id, v_cid, v_sel.story_id, v_n, 'skipped', 'language_unsupported');
    elsif not v_assertable then
      insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
      values (p_workspace_id, p_hub_id, p_selection_id, v_cid, v_sel.story_id, v_n, 'skipped', 'facts_unresolved');
    else
      v_plan := v_plan || jsonb_build_object('channel_id', v_cid, 'platform', v_sc.platform, 'compat_key', e ->> 'compat_key');
    end if;
  end loop;

  -- K = 10 per call (D-9); opaque ids o1..oK over SORTED channel ids, never model order. Chunk numbers continue after any existing chunk of the group.
  with g as (select count(*) n from jsonb_to_recordset(v_plan) as pl(channel_id uuid, platform text, compat_key text) group by platform, compat_key)
  select coalesce(sum(ceil(n / 10.0)), 0) into v_new from g;
  -- Call cap §4.3: 2·B + max(1, ceil(0.3·C)) with B FROZEN at the initial plan; counted over all authorised batch rows of the selection.
  select count(*) into v_have from public.cv_generation_batches b where b.selection_id = p_selection_id;
  v_b := case when p_attempt = 1 then v_new else v_plan_row.initial_batches end;
  if v_have + v_new > 2 * v_b + greatest(1, ceil(0.3 * v_total)) then raise exception 'call_cap_exceeded' using errcode = 'CP611'; end if;

  insert into public.cv_generation_batches (workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, chunk, reason, output_map)
  select p_workspace_id, p_hub_id, p_selection_id, v_sel.story_id, x.platform, x.compat_key, p_attempt,
         x.chunk + coalesce((select max(b.chunk) + 1 from public.cv_generation_batches b
                              where (b.selection_id, b.platform, b.compat_key, b.attempt) = (p_selection_id, x.platform, x.compat_key, p_attempt)), 0),
         p_reason, jsonb_object_agg('o' || x.pos, x.channel_id::text)
    from (select pl.*, (row_number() over w - 1) / 10 as chunk, (row_number() over w - 1) % 10 + 1 as pos
            from jsonb_to_recordset(v_plan) as pl(channel_id uuid, platform text, compat_key text) window w as (partition by pl.platform, pl.compat_key order by pl.channel_id)) x
   group by x.platform, x.compat_key, x.chunk;
  insert into public.cv_batch_channels (workspace_id, hub_id, batch_id, selection_id, story_id, channel_id, attempt, output_id)
  select p_workspace_id, p_hub_id, b.id, p_selection_id, v_sel.story_id, m.value::uuid, p_attempt, m.key
    from public.cv_generation_batches b cross join lateral jsonb_each_text(b.output_map) m
   where b.selection_id = p_selection_id and b.attempt = p_attempt
     and not exists (select 1 from public.cv_batch_channels c where c.batch_id = b.id);
  insert into public.cv_batch_state (batch_id, workspace_id, hub_id)
  select b.id, b.workspace_id, b.hub_id from public.cv_generation_batches b
   where b.selection_id = p_selection_id and not exists (select 1 from public.cv_batch_state s where s.batch_id = b.id);
  if p_attempt = 1 then
    insert into public.cv_batch_plans (selection_id, workspace_id, hub_id, story_id, plan_hash, initial_batches, channels)
    values (p_selection_id, p_workspace_id, p_hub_id, v_sel.story_id, v_hash, v_new, v_total);
  end if;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, null, 'create_generation_batches', jsonb_build_object('selection_id', p_selection_id, 'attempt', p_attempt, 'batches', v_new));
  return v_new;
end $$;
revoke all on function public.create_generation_batches(uuid, uuid, uuid, jsonb, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.create_generation_batches(uuid, uuid, uuid, jsonb, text, integer) to contentpilot_cp06_engine;
commit;
