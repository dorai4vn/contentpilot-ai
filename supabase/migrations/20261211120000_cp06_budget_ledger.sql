-- CP06 step 4 foundation: generation budget ledger + reservation + claim CAS (design §3.4, §5.2, §5.5, §7). Additive. NO provider dispatch, NO result settlement
-- (record_generation_result is deliberately absent), NO default budget: an unset ledger refuses generation. Tokens are caller-asserted integers; the DB enforces
-- bounds, scope, CAS, fencing and accounting, it cannot measure tokens. Period = Asia/Dubai calendar month, computed in the DB.
-- Authority: Owner (set_generation_budget, reconcile, unfreeze), viewer (get_budget_status), engine NOLOGIN role (reserve/claim/release/failure/stale). Class N blocked when Off:
-- reserve, claim. Class S allowed when Off: set budget, release unclaimed, failure, stale->ambiguous, reconcile, unfreeze.
-- Lock order (§5.6): hub settings -> cv_story advisory -> batch_state row -> budget advisory + ledger row.
-- Rollback: supabase/rollback/20261211120000_cp06_budget_ledger_down.sql
begin;

create table contentpilot_private.cv_budget_ledgers (
  workspace_id    uuid   not null,
  hub_id          uuid   not null,
  period_start    date   not null,
  limit_tokens    bigint not null check (limit_tokens between 1 and 1000000000000),
  reserved_tokens bigint not null default 0 check (reserved_tokens >= 0),
  consumed_tokens bigint not null default 0 check (consumed_tokens >= 0),
  overrun_tokens  bigint not null default 0 check (overrun_tokens >= 0),
  ambiguous_tokens bigint not null default 0 check (ambiguous_tokens >= 0),
  ambiguous_count integer not null default 0 check (ambiguous_count >= 0),
  in_flight       integer not null default 0 check (in_flight >= 0),
  max_in_flight   integer not null default 4 check (max_in_flight between 1 and 16),
  frozen          boolean not null default false,
  updated_at      timestamptz not null default now(),
  primary key (workspace_id, hub_id, period_start),
  constraint cv_budget_ledgers_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create trigger cv_budget_ledgers_no_delete before delete on contentpilot_private.cv_budget_ledgers for each row execute function contentpilot_private.refuse_change();
create trigger cv_budget_ledgers_no_truncate before truncate on contentpilot_private.cv_budget_ledgers for each statement execute function contentpilot_private.refuse_change();

create table contentpilot_private.cv_budget_reservations (
  id              uuid primary key default gen_random_uuid(),
  workspace_id    uuid not null,
  hub_id          uuid not null,
  period_start    date not null,
  batch_id        uuid not null,
  request_hash    text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  in_bound        bigint not null check (in_bound > 0),
  out_cap         bigint not null check (out_cap > 0),
  reserved_tokens bigint not null check (reserved_tokens = in_bound + out_cap),
  status          text not null default 'reserved' check (status in ('reserved', 'settled_actual', 'released', 'ambiguous', 'reconciled_consumed', 'reconciled_actual', 'reconciled_released')),
  usage_source    text check (usage_source in ('provider_actual', 'estimated_unknown', 'owner_actual')),
  actual_tokens   bigint check (actual_tokens >= 0),
  overrun_tokens  bigint not null default 0 check (overrun_tokens >= 0),
  evidence_ref    text check (char_length(evidence_ref) between 3 and 200),
  created_at      timestamptz not null default now(),
  settled_at      timestamptz,
  -- a reservation that consumed budget always names how the amount was obtained; unknown usage is never zero
  constraint cv_budget_reservations_shape check ((status in ('reserved', 'released', 'ambiguous', 'reconciled_released')) = (actual_tokens is null)
    and (status in ('settled_actual', 'reconciled_consumed', 'reconciled_actual')) = (usage_source is not null)),
  constraint cv_budget_reservations_ledger_fkey foreign key (workspace_id, hub_id, period_start)
    references contentpilot_private.cv_budget_ledgers (workspace_id, hub_id, period_start) on delete restrict,
  constraint cv_budget_reservations_batch_fkey foreign key (workspace_id, hub_id, batch_id)
    references public.cv_generation_batches (workspace_id, hub_id, id) on delete restrict
);
-- one live (non-released) reservation per batch; a released one (provably unsent) lets the SAME batch reserve again
create unique index cv_budget_reservations_live_key on contentpilot_private.cv_budget_reservations (batch_id) where status <> 'released';
create function contentpilot_private.cv_reservation_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op <> 'UPDATE' then raise exception 'reservations are not deletable' using errcode = 'CP615'; end if;
  if (new.id, new.workspace_id, new.hub_id, new.period_start, new.batch_id, new.request_hash, new.in_bound, new.out_cap, new.reserved_tokens, new.created_at)
     is distinct from (old.id, old.workspace_id, old.hub_id, old.period_start, old.batch_id, old.request_hash, old.in_bound, old.out_cap, old.reserved_tokens, old.created_at) then
    raise exception 'reservation identity is immutable' using errcode = 'CP615';
  end if;
  if (old.status, new.status) not in (('reserved', 'settled_actual'), ('reserved', 'released'), ('reserved', 'ambiguous'),
       ('ambiguous', 'reconciled_consumed'), ('ambiguous', 'reconciled_actual'), ('ambiguous', 'reconciled_released')) then
    raise exception 'illegal reservation transition % -> %', old.status, new.status using errcode = 'CP615';
  end if;
  return new;
end $$;
revoke all on function contentpilot_private.cv_reservation_guard() from public, anon, authenticated, service_role;
create trigger cv_budget_reservations_guard before update or delete on contentpilot_private.cv_budget_reservations for each row execute function contentpilot_private.cv_reservation_guard();
create trigger cv_budget_reservations_no_truncate before truncate on contentpilot_private.cv_budget_reservations for each statement execute function contentpilot_private.refuse_change();
alter table contentpilot_private.cv_budget_ledgers enable row level security;
alter table contentpilot_private.cv_budget_reservations enable row level security;
revoke all on table contentpilot_private.cv_budget_ledgers, contentpilot_private.cv_budget_reservations from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Internal helpers (no grants)
-- ---------------------------------------------------------------------------
create function contentpilot_private.cp06_period() returns date language sql stable set search_path = '' as
$$ select date_trunc('month', now() at time zone 'Asia/Dubai')::date $$;

-- Settle a reservation at ACTUAL (or owner-estimated) usage against its ORIGINATING ledger. Caller holds the story + budget locks.
create function contentpilot_private.cv_settle(p_reservation_id uuid, p_actual bigint, p_source text, p_status text, p_evidence text, p_was_ambiguous boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r contentpilot_private.cv_budget_reservations; v_over bigint;
begin
  select * into r from contentpilot_private.cv_budget_reservations where id = p_reservation_id for update;
  v_over := greatest(0, p_actual - r.reserved_tokens);
  update contentpilot_private.cv_budget_ledgers set reserved_tokens = reserved_tokens - r.reserved_tokens, consumed_tokens = consumed_tokens + p_actual,
    overrun_tokens = overrun_tokens + v_over, in_flight = in_flight - 1, frozen = frozen or v_over > 0,
    ambiguous_tokens = ambiguous_tokens - case when p_was_ambiguous then r.reserved_tokens else 0 end,
    ambiguous_count = ambiguous_count - case when p_was_ambiguous then 1 else 0 end, updated_at = now()
   where (workspace_id, hub_id, period_start) = (r.workspace_id, r.hub_id, r.period_start);
  update contentpilot_private.cv_budget_reservations set status = p_status, usage_source = p_source, actual_tokens = p_actual, overrun_tokens = v_over,
    evidence_ref = p_evidence, settled_at = now() where id = p_reservation_id;
end $$;

-- Reserved -> ambiguous: the amount stays held (counted against the limit) until the Owner reconciles; the in-flight slot is held too (conservative).
create function contentpilot_private.cv_mark_ambiguous(p_batch_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state; r contentpilot_private.cv_budget_reservations;
begin
  select * into st from public.cv_batch_state where batch_id = p_batch_id for update;
  select * into r from contentpilot_private.cv_budget_reservations where id = st.reservation_id for update;
  update contentpilot_private.cv_budget_reservations set status = 'ambiguous' where id = r.id;
  update contentpilot_private.cv_budget_ledgers set ambiguous_tokens = ambiguous_tokens + r.reserved_tokens, ambiguous_count = ambiguous_count + 1, updated_at = now()
   where (workspace_id, hub_id, period_start) = (r.workspace_id, r.hub_id, r.period_start);
  update public.cv_batch_state set status = 'ambiguous' where batch_id = p_batch_id;
  perform contentpilot_private.cv_batch_outcome(p_batch_id, 'call_ambiguous');
end $$;

-- One durable 'incomplete' outcome per channel of the batch (monotonic seq). Never fabricates a revision.
create function contentpilot_private.cv_batch_outcome(p_batch_id uuid, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
  select bc.workspace_id, bc.hub_id, bc.selection_id, bc.channel_id, bc.story_id,
         (select coalesce(max(o.seq), 0) + 1 from public.cv_channel_outcomes o where (o.selection_id, o.channel_id) = (bc.selection_id, bc.channel_id)), 'incomplete', p_reason
    from public.cv_batch_channels bc where bc.batch_id = p_batch_id;
end $$;
revoke all on function contentpilot_private.cp06_period(), contentpilot_private.cv_settle(uuid, bigint, text, text, text, boolean), contentpilot_private.cv_mark_ambiguous(uuid),
  contentpilot_private.cv_batch_outcome(uuid, text) from public, anon, authenticated, service_role;

-- Scope + lock prologue shared by the engine RPCs: locks the story, then the batch_state row; returns the state or CP404 (scope mismatch = not found).
create function contentpilot_private.cv_lock_batch(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid) returns public.cv_batch_state
language plpgsql security definer set search_path = '' as $$
declare b public.cv_generation_batches; st public.cv_batch_state;
begin
  select * into b from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id);
  if not found then raise exception 'Batch not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || b.story_id, 0));
  select * into st from public.cv_batch_state s where s.batch_id = p_batch_id for update;
  return st;
end $$;
-- Budget lock (after story/channel locks), then the ledger row of the ORIGINATING period.
create function contentpilot_private.cv_lock_ledger(p_workspace_id uuid, p_hub_id uuid, p_period date) returns contentpilot_private.cv_budget_ledgers
language plpgsql security definer set search_path = '' as $$
declare l contentpilot_private.cv_budget_ledgers;
begin
  perform pg_advisory_xact_lock(hashtextextended('cv_budget:' || p_hub_id || ':' || p_period, 0));
  select * into l from contentpilot_private.cv_budget_ledgers x where (x.workspace_id, x.hub_id, x.period_start) = (p_workspace_id, p_hub_id, p_period) for update;
  return l;
end $$;
revoke all on function contentpilot_private.cv_lock_batch(uuid, uuid, uuid), contentpilot_private.cv_lock_ledger(uuid, uuid, date) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Owner RPCs (class S/C: allowed while the HUB is Off). Owner check FIRST (42501, no existence oracle).
-- ---------------------------------------------------------------------------
create function public.set_generation_budget(p_workspace_id uuid, p_hub_id uuid, p_limit_tokens bigint, p_selection_cap integer default null) returns bigint
language plpgsql security definer set search_path = '' as $$
declare v_period date := contentpilot_private.cp06_period(); l contentpilot_private.cv_budget_ledgers;
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then raise exception 'Only the Owner can change this' using errcode = '42501'; end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then raise exception 'HUB not found' using errcode = 'CP404'; end if;
  if p_limit_tokens is null or p_limit_tokens not between 1 and 1000000000000 or (p_selection_cap is not null and p_selection_cap not between 1 and 500) then
    raise exception 'Invalid budget' using errcode = '22023';
  end if;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, v_period);
  if l.period_start is null then
    insert into contentpilot_private.cv_budget_ledgers (workspace_id, hub_id, period_start, limit_tokens) values (p_workspace_id, p_hub_id, v_period, p_limit_tokens);
  elsif p_limit_tokens < l.consumed_tokens + l.reserved_tokens then
    raise exception 'limit_below_usage' using errcode = 'CP613';
  else
    update contentpilot_private.cv_budget_ledgers set limit_tokens = p_limit_tokens, updated_at = now() where (workspace_id, hub_id, period_start) = (p_workspace_id, p_hub_id, v_period);
  end if;
  if p_selection_cap is not null then
    insert into contentpilot_private.cp06_generation_config (workspace_id, hub_id, selection_cap) values (p_workspace_id, p_hub_id, p_selection_cap)
    on conflict (workspace_id, hub_id) do update set selection_cap = excluded.selection_cap;
  end if;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'set_generation_budget', jsonb_build_object('period', v_period, 'limit_tokens', p_limit_tokens, 'selection_cap', p_selection_cap));
  return p_limit_tokens;
end $$;

create function public.unfreeze_generation_ledger(p_workspace_id uuid, p_hub_id uuid, p_note text, p_ack_in_flight boolean default false) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_period date := contentpilot_private.cp06_period(); l contentpilot_private.cv_budget_ledgers;
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then raise exception 'Only the Owner can change this' using errcode = '42501'; end if;
  if p_note is null or char_length(p_note) not between 3 and 300 then raise exception 'Invalid note' using errcode = '22023'; end if;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, v_period);
  if l.period_start is null then raise exception 'Ledger not found' using errcode = 'CP404'; end if;
  if l.in_flight > 0 and p_ack_in_flight is not true then raise exception 'in_flight_unacknowledged' using errcode = 'CP617'; end if;
  update contentpilot_private.cv_budget_ledgers set frozen = false, updated_at = now() where (workspace_id, hub_id, period_start) = (p_workspace_id, p_hub_id, v_period);
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'unfreeze_generation_ledger', jsonb_build_object('note', p_note, 'in_flight', l.in_flight, 'was_frozen', l.frozen));
  return true;  -- unfreezing never reserves or generates
end $$;

-- resolution: consumed_estimated (settle at the reserved amount) | consumed_actual (p_usage required) | released_confirmed_unsent (evidence required; stored, not verifiable)
create function public.reconcile_generation_reservation(p_workspace_id uuid, p_hub_id uuid, p_reservation_id uuid, p_resolution text, p_usage bigint, p_evidence_ref text) returns text
language plpgsql security definer set search_path = '' as $$
declare r contentpilot_private.cv_budget_reservations; b public.cv_generation_batches; st public.cv_batch_state; l contentpilot_private.cv_budget_ledgers;
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then raise exception 'Only the Owner can change this' using errcode = '42501'; end if;
  if p_resolution not in ('consumed_estimated', 'consumed_actual', 'released_confirmed_unsent')
     or (p_resolution = 'consumed_actual' and (p_usage is null or p_usage not between 0 and 1000000000000))
     or (p_resolution <> 'consumed_actual' and p_usage is not null)
     or (p_resolution = 'released_confirmed_unsent' and (p_evidence_ref is null or char_length(p_evidence_ref) not between 3 and 200)) then
    raise exception 'Invalid reconciliation' using errcode = '22023';
  end if;
  select * into r from contentpilot_private.cv_budget_reservations x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_reservation_id);
  if not found then raise exception 'Reservation not found' using errcode = 'CP404'; end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, r.batch_id);
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, r.period_start);
  select * into r from contentpilot_private.cv_budget_reservations where id = p_reservation_id for update;
  if r.status <> 'ambiguous' then raise exception 'Reservation is not ambiguous' using errcode = 'CP615'; end if;
  if p_resolution = 'released_confirmed_unsent' then
    update contentpilot_private.cv_budget_ledgers set reserved_tokens = reserved_tokens - r.reserved_tokens, in_flight = in_flight - 1,
      ambiguous_tokens = ambiguous_tokens - r.reserved_tokens, ambiguous_count = ambiguous_count - 1, updated_at = now()
     where (workspace_id, hub_id, period_start) = (r.workspace_id, r.hub_id, r.period_start);
    update contentpilot_private.cv_budget_reservations set status = 'reconciled_released', evidence_ref = p_evidence_ref, settled_at = now() where id = r.id;
    update public.cv_batch_state set status = 'reconciled_released' where batch_id = r.batch_id;
  elsif p_resolution = 'consumed_estimated' then
    perform contentpilot_private.cv_settle(r.id, r.reserved_tokens, 'estimated_unknown', 'reconciled_consumed', p_evidence_ref, true);
    update public.cv_batch_state set status = 'reconciled_consumed' where batch_id = r.batch_id;
  else
    perform contentpilot_private.cv_settle(r.id, p_usage, 'owner_actual', 'reconciled_actual', p_evidence_ref, true);
    update public.cv_batch_state set status = 'reconciled_actual' where batch_id = r.batch_id;
  end if;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'reconcile_generation_reservation',
          jsonb_build_object('reservation_id', r.id, 'resolution', p_resolution, 'usage', p_usage, 'evidence_ref', p_evidence_ref));
  return p_resolution;
end $$;

-- R: viewer read. Authorisation first; absent ledger => configured=false (generation refused).
create function public.get_budget_status(p_workspace_id uuid, p_hub_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare l contentpilot_private.cv_budget_ledgers;
begin
  if not public.has_hub_access(p_workspace_id, p_hub_id, 'viewer') then raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into l from contentpilot_private.cv_budget_ledgers x where (x.workspace_id, x.hub_id, x.period_start) = (p_workspace_id, p_hub_id, contentpilot_private.cp06_period());
  if l.period_start is null then return jsonb_build_object('configured', false); end if;
  return jsonb_build_object('configured', true, 'period_start', l.period_start, 'limit_tokens', l.limit_tokens, 'reserved_tokens', l.reserved_tokens,
    'consumed_tokens', l.consumed_tokens, 'overrun_tokens', l.overrun_tokens, 'ambiguous_tokens', l.ambiguous_tokens, 'ambiguous_count', l.ambiguous_count,
    'in_flight', l.in_flight, 'frozen', l.frozen);
end $$;

-- ---------------------------------------------------------------------------
-- Engine RPCs (NOLOGIN role only; D-13 decides how a runner assumes it)
-- ---------------------------------------------------------------------------
-- N. Bound = in_bytes + overhead + out_cap (byte-level tokenizers never emit more tokens than bytes; overhead [U] from provider docs, supplied by the engine).
-- Returns a result object: refusals are RESULTS, not errors, and mean NO call. Exact retry (same request_hash) returns the live reservation; another hash CONFLICTS.
create function public.reserve_generation_budget(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_request_hash text, p_in_bytes integer, p_overhead integer, p_out_cap integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state; l contentpilot_private.cv_budget_ledgers; r contentpilot_private.cv_budget_reservations; v_total bigint; v_id uuid; v_period date := contentpilot_private.cp06_period();
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if coalesce(p_request_hash, '') !~ '^[0-9a-f]{64}$' or p_in_bytes is null or p_in_bytes not between 1 and 65536 or p_overhead is null or p_overhead not between 0 and 4096
     or p_out_cap is null or p_out_cap not between 1 and 16384 then
    raise exception 'Invalid reservation' using errcode = '22023';
  end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.request_hash is not null and st.request_hash <> p_request_hash then raise exception 'request_conflict' using errcode = 'CP614'; end if;
  v_total := p_in_bytes::bigint + p_overhead + p_out_cap;
  if st.status <> 'planned' then
    -- exact retry of an already reserved/claimed batch: the same request returns the same reservation (never a second one)
    select * into r from contentpilot_private.cv_budget_reservations x where x.batch_id = p_batch_id and x.status <> 'released';
    if found and r.request_hash = p_request_hash and r.reserved_tokens = v_total then
      return jsonb_build_object('result', 'reserved', 'reservation_id', r.id, 'reserved_tokens', r.reserved_tokens, 'replayed', true);
    end if;
    raise exception 'Batch is not reservable' using errcode = 'CP615';
  end if;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, v_period);
  if l.period_start is null then return jsonb_build_object('result', 'budget_unconfigured'); end if;
  update contentpilot_private.cv_budget_ledgers set reserved_tokens = reserved_tokens + v_total, in_flight = in_flight + 1, updated_at = now()
   where (workspace_id, hub_id, period_start) = (p_workspace_id, p_hub_id, v_period) and not frozen
     and consumed_tokens + reserved_tokens + v_total <= limit_tokens and in_flight < max_in_flight;
  if not found then
    return jsonb_build_object('result', case when l.frozen then 'ledger_frozen' when l.in_flight >= l.max_in_flight then 'too_many_in_flight' else 'budget_exhausted' end);
  end if;
  insert into contentpilot_private.cv_budget_reservations (workspace_id, hub_id, period_start, batch_id, request_hash, in_bound, out_cap, reserved_tokens)
  values (p_workspace_id, p_hub_id, v_period, p_batch_id, p_request_hash, p_in_bytes::bigint + p_overhead, p_out_cap, v_total) returning id into v_id;
  update public.cv_batch_state set status = 'reserved', request_hash = p_request_hash, reservation_id = v_id where batch_id = p_batch_id;
  return jsonb_build_object('result', 'reserved', 'reservation_id', v_id, 'reserved_tokens', v_total, 'replayed', false);
end $$;

-- N. CAS reserved -> sent, committed BEFORE any call. false => another caller owns it (or it is not reserved): the caller MUST NOT send. Refused when Off.
create function public.claim_batch_for_send(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_claim_token is null then raise exception 'Invalid claim' using errcode = '22023'; end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.status <> 'reserved' or st.claim_token is not null then return false; end if;
  update public.cv_batch_state set status = 'sent', claim_token = p_claim_token, claimed_at = now() where batch_id = p_batch_id;
  return true;
end $$;

-- S. Only provably unsent (never claimed): batch goes back to planned, the reservation is released, tokens and the in-flight slot are freed.
create function public.release_unclaimed_reservation(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state; r contentpilot_private.cv_budget_reservations; l contentpilot_private.cv_budget_ledgers;
begin
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.status = 'planned' then return false; end if;  -- nothing to release (idempotent)
  if st.status <> 'reserved' or st.claim_token is not null then raise exception 'Reservation is claimed' using errcode = 'CP615'; end if;
  select * into r from contentpilot_private.cv_budget_reservations where id = st.reservation_id;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, r.period_start);
  update contentpilot_private.cv_budget_ledgers set reserved_tokens = reserved_tokens - r.reserved_tokens, in_flight = in_flight - 1, updated_at = now()
   where (workspace_id, hub_id, period_start) = (r.workspace_id, r.hub_id, r.period_start);
  update contentpilot_private.cv_budget_reservations set status = 'released', settled_at = now() where id = r.id;
  update public.cv_batch_state set status = 'planned', reservation_id = null where batch_id = p_batch_id;
  return true;
end $$;

-- S. Fenced by claim_token. definitive (provider rejected before generating; usage optional, default 0) settles at actual; ambiguous never resends and holds the reservation.
create function public.record_generation_failure(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid, p_kind text, p_usage bigint default null) returns text
language plpgsql security definer set search_path = '' as $$
declare st public.cv_batch_state; r contentpilot_private.cv_budget_reservations; l contentpilot_private.cv_budget_ledgers;
begin
  if p_kind not in ('definitive', 'ambiguous') or p_claim_token is null or (p_kind = 'ambiguous' and p_usage is not null)
     or (p_usage is not null and p_usage not between 0 and 1000000000000) then
    raise exception 'Invalid failure' using errcode = '22023';
  end if;
  st := contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, p_batch_id);
  if st.status <> 'sent' or st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  select * into r from contentpilot_private.cv_budget_reservations where id = st.reservation_id;
  l := contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id, r.period_start);
  if p_kind = 'ambiguous' then
    perform contentpilot_private.cv_mark_ambiguous(p_batch_id);
    return 'ambiguous';
  end if;
  perform contentpilot_private.cv_settle(r.id, coalesce(p_usage, 0), 'provider_actual', 'settled_actual', null, false);
  update public.cv_batch_state set status = 'failed_definitive' where batch_id = p_batch_id;
  perform contentpilot_private.cv_batch_outcome(p_batch_id, 'call_failed');
  return 'failed_definitive';
end $$;

-- S. Runner died after claim: sent rows older than the threshold become ambiguous (never resent). Idempotent. Default 15 min, minimum 1 min.
create function public.mark_stale_batches_ambiguous(p_workspace_id uuid, p_hub_id uuid, p_older_than_seconds integer default 900) returns integer
language plpgsql security definer set search_path = '' as $$
declare x record; n integer := 0;
begin
  if p_older_than_seconds is null or p_older_than_seconds < 60 then raise exception 'Invalid threshold' using errcode = '22023'; end if;
  for x in select s.batch_id from public.cv_batch_state s where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) and s.status = 'sent'
              and s.claimed_at < now() - make_interval(secs => p_older_than_seconds) order by s.batch_id loop
    perform contentpilot_private.cv_lock_batch(p_workspace_id, p_hub_id, x.batch_id);
    if (select s.status from public.cv_batch_state s where s.batch_id = x.batch_id) = 'sent' then
      perform contentpilot_private.cv_lock_ledger(p_workspace_id, p_hub_id,
        (select r.period_start from contentpilot_private.cv_budget_reservations r join public.cv_batch_state s on s.reservation_id = r.id where s.batch_id = x.batch_id));
      perform contentpilot_private.cv_mark_ambiguous(x.batch_id);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

revoke all on function public.set_generation_budget(uuid, uuid, bigint, integer), public.unfreeze_generation_ledger(uuid, uuid, text, boolean),
  public.reconcile_generation_reservation(uuid, uuid, uuid, text, bigint, text), public.get_budget_status(uuid, uuid),
  public.reserve_generation_budget(uuid, uuid, uuid, text, integer, integer, integer), public.claim_batch_for_send(uuid, uuid, uuid, uuid),
  public.release_unclaimed_reservation(uuid, uuid, uuid), public.record_generation_failure(uuid, uuid, uuid, uuid, text, bigint),
  public.mark_stale_batches_ambiguous(uuid, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.set_generation_budget(uuid, uuid, bigint, integer), public.unfreeze_generation_ledger(uuid, uuid, text, boolean),
  public.reconcile_generation_reservation(uuid, uuid, uuid, text, bigint, text), public.get_budget_status(uuid, uuid) to authenticated;
grant execute on function public.reserve_generation_budget(uuid, uuid, uuid, text, integer, integer, integer), public.claim_batch_for_send(uuid, uuid, uuid, uuid),
  public.release_unclaimed_reservation(uuid, uuid, uuid), public.record_generation_failure(uuid, uuid, uuid, uuid, text, bigint),
  public.mark_stale_batches_ambiguous(uuid, uuid, integer) to contentpilot_cp06_engine;
commit;
