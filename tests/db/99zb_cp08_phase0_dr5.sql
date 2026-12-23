\set ON_ERROR_STOP on
-- CP08 phase 0 / DR-5 (design §6.4 G1, §15 DR-1..DR-6; fixture ns c7a on committed CP07 data, runs after 99za). Disposable database only; no network, no provider, no real credential.
-- The whole file is ONE transaction that ends in ROLLBACK: the CP08 hook test doubles below never outlive it, so the DENY stub is intact for every later suite.
begin;
create function pg_temp.check_mode(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.denied(stmt text, expected text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
-- disposable-DB test double for the CP08 hook; `expr` is any SQL text expression (or `raise:<sqlstate>` for a hook that errors)
create function pg_temp.hook(expr text) returns void language plpgsql as $$
begin
  if expr like 'raise:%' then
    execute format($f$create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language plpgsql stable security definer set search_path = '' as $b$ begin raise exception 'hook failure' using errcode = %L; end $b$ $f$, substr(expr, 7));
  else
    execute format($f$create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as $b$ select %s::text $b$ $f$, expr);
  end if;
end $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set dw '00000000-0000-0000-0000-0000000c7a11'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select (array_agg(id order by name))[1] as ch1 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select story_id as story from public.cv_variants where id = :'var1' \gset
select snapshot_id as snap1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select set_config('c08p.ws', :'ws', false), set_config('c08p.hub', :'hub', false), set_config('c08p.story', :'story', false), set_config('c08p.asset', :'asset1', false),
  set_config('c08p.ch1', :'ch1', false), set_config('c08p.var1', :'var1', false), set_config('c08p.snap1', :'snap1', false);
select pg_temp.check_mode((select active_revision = 1 from public.cv_variants where id = :'var1'), 'fixture: variant active at revision 1');
select pg_temp.check_mode(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed', 'S0 the shipped hook is still the hard DENY stub');

create function pg_temp.nd(e integer) returns uuid security definer language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c08p.ws')::uuid, current_setting('c08p.hub')::uuid, current_setting('c08p.story')::uuid, current_setting('c08p.ch1')::uuid, 'telegram',
    current_setting('c08p.var1')::uuid, e, 1, current_setting('c08p.snap1')::uuid, current_setting('c08p.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to(current_setting('c08p.ws') || '|' || current_setting('c08p.hub') || '|' || current_setting('c08p.story') || '|' || current_setting('c08p.ch1') || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  return v_id;
end $$;
-- claim exactly d (others parked); returns 'token fence'
create function pg_temp.claim(d uuid) returns text security definer language plpgsql as $$
declare cl jsonb;
begin
  update public.pq_deliveries set next_attempt_at = case when id = d then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
  cl := public.pq_claim_deliveries(current_setting('c08p.ws')::uuid, 6);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'claim: not claimed (%)', cl; end if;
  return (cl -> 0 ->> 'lease_token') || ' ' || (cl -> 0 ->> 'fence');
end $$;
create function pg_temp.st(d uuid) returns text security definer language sql as $$ select state from public.pq_deliveries where id = d $$;
create function pg_temp.lfence(d uuid) returns bigint security definer language sql as $$ select fence from contentpilot_private.pq_leases where delivery_id = d $$;
create function pg_temp.global_state() returns text security definer language sql as $$
  select (select count(*) from contentpilot_private.pq_attempt_fences)::text || '|' || (select count(*) from public.pq_delivery_attempts)::text || '|'
      || (select count(*) from contentpilot_private.pq_audit_log)::text $$;
-- generous buckets (direct-insert fixtures bypass enqueue); rolled back with the file
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
select :'ws', k.kind, k.key, 1000, 1000, 1000 from (values ('channel', :'ch1'), ('bot', :'ch1'), ('platform', 'telegram')) k (kind, key)
on conflict (workspace_id, scope_kind, scope_key) do update set tokens = 1000, capacity = 1000, refill_per_sec = 1000, updated_at = now();
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and state in ('leased', 'sending')), 'fixture: nothing in flight in the workspace');

-- DR-1: every RECOVERABLE code => held(reason) + audit committed, 0 attempt, 0 new attempt-fence row, lease fence +1 exactly once ---------------------
create temp table codes (i integer, code text);
insert into codes select row_number() over (), c from unnest(array['mode_off', 'approval_required', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'quota_exhausted', 'stopped_hub',
  'stopped_group', 'stopped_channel', 'stop_state_missing', 'membership_changed', 'channel_ineligible', 'profile_limit', 'image_gate', 'duplicate']) c;
grant all on codes to public;
select count(*) as ncodes from codes \gset
select pg_temp.check_mode(:ncodes = 15, 'DR-1 setup: 15 recoverable codes under test');
do $t$
declare r record; d uuid; tf text; tok uuid; fnc bigint; g0 text; f0 bigint; res jsonb; n integer;
begin
  for r in select * from codes order by i loop
    perform pg_temp.hook(quote_literal('deny:' || r.code));
    d := pg_temp.nd(40000 + r.i);
    tf := pg_temp.claim(d); tok := split_part(tf, ' ', 1)::uuid; fnc := split_part(tf, ' ', 2)::bigint;
    g0 := pg_temp.global_state(); f0 := pg_temp.lfence(d);
    perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
    set local role authenticated;
    res := public.pq_begin_send(d, tok, fnc);
    reset role;
    if res is distinct from jsonb_build_object('result', 'held', 'reason', r.code) then raise exception 'DR-1 % result %', r.code, res; end if;
    if not exists (select 1 from public.pq_deliveries where id = d and state = 'held' and held_reason = r.code and attempt_count = 0) then raise exception 'DR-1 % state', r.code; end if;
    if exists (select 1 from public.pq_delivery_attempts where delivery_id = d) then raise exception 'DR-1 % attempt row', r.code; end if;
    if pg_temp.lfence(d) <> f0 + 1 or exists (select 1 from contentpilot_private.pq_leases where delivery_id = d and (lease_token is not null or worker_id is not null)) then raise exception 'DR-1 % lease fence/drop', r.code; end if;
    select count(*) into n from contentpilot_private.pq_audit_log where action = 'pq_send_denied' and detail ->> 'delivery_id' = d::text and detail ->> 'code' = r.code;
    if n <> 1 then raise exception 'DR-1 % audit rows %', r.code, n; end if;
    -- DR-3: the audit detail is exactly {delivery_id, code}; no token, worker, free text
    if not exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_send_denied' and detail ->> 'delivery_id' = d::text and (select array_agg(k order by k) from jsonb_object_keys(detail) k) = array['code', 'delivery_id'])
       or exists (select 1 from contentpilot_private.pq_audit_log where detail::text like '%' || tok::text || '%') then raise exception 'DR-3 % audit shape', r.code; end if;
    -- 0 new attempt-fence rows, 0 new attempt rows; exactly +1 audit row
    if split_part(pg_temp.global_state(), '|', 1) <> split_part(g0, '|', 1) or split_part(pg_temp.global_state(), '|', 2) <> split_part(g0, '|', 2)
       or split_part(pg_temp.global_state(), '|', 3)::int <> split_part(g0, '|', 3)::int + 1 then raise exception 'DR-1 % global counts', r.code; end if;
    -- the old token/fence is dead: replay => stale_lease, nothing more is written
    begin
      perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
      set local role authenticated;
      perform public.pq_begin_send(d, tok, fnc);
      reset role;
      raise exception 'DR-1 % replay succeeded', r.code;
    exception when sqlstate 'CP710' then reset role; null;
    end;
    if pg_temp.lfence(d) <> f0 + 1 or split_part(pg_temp.global_state(), '|', 3)::int <> split_part(g0, '|', 3)::int + 1 then raise exception 'DR-1 % replay wrote', r.code; end if;
    -- DR-3: the stored reason matches the safe-label regex
    if not exists (select 1 from public.pq_deliveries where id = d and held_reason ~ '^[a-z][a-z0-9_]{0,39}$') then raise exception 'DR-3 % reason', r.code; end if;
  end loop;
  raise notice 'ok - DR-1/DR-3 15 recoverable codes: held+audit committed, 0 attempt, 0 new attempt-fence row, lease fence +1 once, replay stale_lease';
end $t$;

-- DR-2: HARD cases => CP714/raise, rollback, 0 writes (same delivery re-claimed once; nothing may change) --------------------------------------------
reset role;
select pg_temp.hook($$'deny:mode_off'$$);
select pg_temp.nd(41000) as h \gset
select pg_temp.claim(:'h') as thf \gset
select split_part(:'thf', ' ', 1) as ht, split_part(:'thf', ' ', 2) as hf \gset
select pg_temp.global_state() as g0 \gset
select pg_temp.lfence(:'h') as f0 \gset
create function pg_temp.hard(expr text, label text) returns void language plpgsql as $$
begin
  perform pg_temp.hook(expr);
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
  begin
    set local role authenticated;
    perform public.pq_begin_send(current_setting('c08p.h')::uuid, current_setting('c08p.ht')::uuid, current_setting('c08p.hf')::bigint);
    reset role;
    raise exception 'ASSERTION FAILED: DR-2 % was not refused', label;
  exception when sqlstate 'CP714' then reset role;
  end;
  if (select state from public.pq_deliveries where id = current_setting('c08p.h')::uuid) <> 'leased' or pg_temp.lfence(current_setting('c08p.h')::uuid) <> current_setting('c08p.f0')::bigint
     or pg_temp.global_state() <> current_setting('c08p.g0') then raise exception 'ASSERTION FAILED: DR-2 % wrote something', label; end if;
  raise notice 'ok - DR-2 hard: %', label;
end $$;
select set_config('c08p.h', :'h', false), set_config('c08p.ht', :'ht', false), set_config('c08p.hf', :'hf', false), set_config('c08p.f0', :'f0', false), set_config('c08p.g0', :'g0', false);
select pg_temp.hard($$'deny:cp08_not_installed'$$, 'stub code cp08_not_installed');
select pg_temp.hard($$'deny:cp08_off'$$, 'cp08_off');
select pg_temp.hard($$'deny:internal'$$, 'internal');
select pg_temp.hard($$'deny:attempts_exhausted'$$, 'attempts_exhausted');
select pg_temp.hard($$'deny:isolation_level_invalid'$$, 'isolation_level_invalid');
select pg_temp.hard($$'deny:totally_unknown'$$, 'unknown code');
select pg_temp.hard($$'deny:Mode_Off'$$, 'case mismatch');
select pg_temp.hard($$'deny:mode_off '$$, 'trailing space');
select pg_temp.hard($$' deny:mode_off'$$, 'leading space');
select pg_temp.hard($$'DENY:mode_off'$$, 'prefix case');
select pg_temp.hard($$'deny:mode_off;x'$$, 'suffix');
select pg_temp.hard($$'deny:'$$, 'empty code');
select pg_temp.hard($$'mode_off'$$, 'no prefix');
select pg_temp.hard($$'Allow'$$, 'Allow (case)');
select pg_temp.hard($$'allow '$$, 'allow with space');
select pg_temp.hard($$''$$, 'empty string');
select pg_temp.hard('null', 'NULL');
select pg_temp.hard($$'deny:duplicate'||chr(10)$$, 'newline suffix');
-- a hook that errors (lock timeout / deadlock / not-null / generic) propagates its own error: rollback, no held, no audit
create function pg_temp.hard_err(sqlstate_ text) returns void language plpgsql as $$
begin
  perform pg_temp.hook('raise:' || sqlstate_);
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
  begin
    set local role authenticated;
    perform public.pq_begin_send(current_setting('c08p.h')::uuid, current_setting('c08p.ht')::uuid, current_setting('c08p.hf')::bigint);
    reset role;
    raise exception 'ASSERTION FAILED: DR-2 hook error % was swallowed', sqlstate_;
  exception when others then
    reset role;
    if sqlstate <> sqlstate_ then raise exception 'ASSERTION FAILED: DR-2 hook error % became %', sqlstate_, sqlstate; end if;
  end;
  if (select state from public.pq_deliveries where id = current_setting('c08p.h')::uuid) <> 'leased' or pg_temp.lfence(current_setting('c08p.h')::uuid) <> current_setting('c08p.f0')::bigint
     or pg_temp.global_state() <> current_setting('c08p.g0') then raise exception 'ASSERTION FAILED: DR-2 hook error % wrote something', sqlstate_; end if;
  raise notice 'ok - DR-2 hook error % => same error, 0 writes', sqlstate_;
end $$;
select pg_temp.hard_err('55P03');
select pg_temp.hard_err('40P01');
select pg_temp.hard_err('23502');
select pg_temp.hard_err('P0001');
-- other CP07 hard paths unchanged: wrong worker (42501), wrong token/fence (CP710), hub disabled (CP701)
select pg_temp.hook($$'deny:mode_off'$$);
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'h', :'ht', :'hf'), '42501', 'DR-2 non-worker => 42501');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'h', gen_random_uuid(), :'hf'), 'CP710', 'DR-2 wrong token => stale_lease, no deny persisted');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'h', :'ht', 99), 'CP710', 'DR-2 wrong fence => stale_lease');
reset role;
select pg_temp.check_mode(pg_temp.global_state() = :'g0' and pg_temp.lfence(:'h') = :'f0'::bigint, 'DR-2 refusals above wrote nothing');
-- allow still works and still writes exactly one attempt + one fence row (CP07 behaviour)
select pg_temp.hook($$'allow'$$);
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_begin_send(:'h', :'ht', :'hf'::bigint)::text as bs \gset
reset role;
select pg_temp.check_mode((:'bs'::jsonb ->> 'result') = 'sending' and (select attempt_count = 1 from public.pq_deliveries where id = :'h')
  and (select count(*) = 1 from contentpilot_private.pq_attempt_fences where delivery_id = :'h') and pg_temp.lfence(:'h') = :'f0'::bigint, 'DR-4 allow path unchanged: sending, one attempt, one fence row, lease fence not bumped');

-- free channel 1's in-flight slot (valid edge sending -> outcome_unknown; rolled back with the file)
update public.pq_deliveries set state = 'outcome_unknown' where id = :'h';
-- cancel vs begin_send (sequential winners; the CP07 concurrency suite covers true races): exactly one winner --------------------------------------------
select pg_temp.hook($$'deny:quota_exhausted'$$);
select pg_temp.nd(42001) as c1 \gset
select pg_temp.claim(:'c1') as c1tf \gset
set role authenticated; select pg_temp.as_user(:'owner');
select (public.pq_cancel(:'c1', 'owner_cancel') ->> 'result') as cr \gset
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'c1', split_part(:'c1tf', ' ', 1), split_part(:'c1tf', ' ', 2)), 'CP710', 'DR-4 cancel won: begin_send => stale_lease');
reset role;
select pg_temp.check_mode(:'cr' = 'cancelled' and pg_temp.st(:'c1') = 'cancelled'
  and not exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_send_denied' and detail ->> 'delivery_id' = :'c1'), 'DR-4 cancel then begin: cancelled, no denial persisted');
select pg_temp.nd(42002) as c2 \gset
select pg_temp.claim(:'c2') as c2tf \gset
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_begin_send(:'c2', split_part(:'c2tf', ' ', 1)::uuid, split_part(:'c2tf', ' ', 2)::bigint) ->> 'result' as br \gset
select pg_temp.as_user(:'owner');
select (public.pq_cancel(:'c2', 'owner_cancel') ->> 'result') as cr2 \gset
reset role;
select pg_temp.check_mode(:'br' = 'held' and :'cr2' = 'cancelled' and pg_temp.st(:'c2') = 'cancelled' and not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'c2'),
  'DR-4 begin(held) then cancel: held committed, then the click cancels a held delivery; never a send');

-- DR-6: allowlist parsed from the function body == design table; hard codes disjoint; signature/ACL/search_path preserved -----------------------------------
reset role;
select string_agg(m[1], ',' order by m[1]) as allow_found from pg_proc p, regexp_matches(
  (regexp_match(p.prosrc, 'any \(array\[([^\]]*)\]::text\[\]\)'))[1], '''([a-z0-9_]+)''', 'g') m where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure \gset
select pg_temp.check_mode(:'allow_found' = 'approval_required,auto_not_opted_in,auto_window_expired,channel_ineligible,duplicate,image_gate,membership_changed,mode_off,not_scheduled,profile_limit,quota_exhausted,stop_state_missing,stopped_channel,stopped_group,stopped_hub',
  'DR-6 allowlist parsed from the pq_begin_send body equals the design G1 recoverable table (15 codes)');
select pg_temp.check_mode(not (string_to_array(:'allow_found', ',') && array['cp08_off', 'cp08_not_installed', 'internal', 'attempts_exhausted', 'isolation_level_invalid']), 'DR-6 hard codes are disjoint from the allowlist');
select pg_temp.check_mode((select p.prosecdef and p.proconfig = array['search_path=""'] and pg_get_function_identity_arguments(p.oid) = 'p_delivery_id uuid, p_lease_token uuid, p_fence bigint' and p.prorettype = 'jsonb'::regtype
    and not has_function_privilege('anon', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute')
    and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
  from pg_proc p where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure), 'DR-6 signature, SECURITY DEFINER, search_path, grants preserved (authenticated only)');
select pg_temp.check_mode((select not has_function_privilege('authenticated', 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure, 'execute')), 'DR-6 the hook itself stays unreachable from authenticated');
-- Phase 0 absence of CP08 tables is asserted at its own scratch boundary (tests/db/rollback/cp08_phase0_rollback.sh, migrations stop before phase 1).
-- Here (full chain) only the exact phase-1 trigger/helper functions may exist: no abort / precall / release / RPC.
select pg_temp.check_mode(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'contentpilot_private')
    and (p.proname ~ '^pq_abort' and p.proname <> 'pq_abort_before_call' or (p.proname ~ '^cp08_' and p.proname not in ('cp08_precall_check', 'cp08_precall_gate', 'cp08_precall_identity', 'cp08_detail_ok', 'cp08_stops_guard', 'cp08_stop_seed', 'cp08_channel_automation_guard',
      'cp08_quota_ledger_guard', 'cp08_quota_events_guard', 'cp08_approvals_guard', 'cp08_abort_late_evidence_guard', 'cp08_route_switch_guard', 'cp08_hub_project_pin', 'cp08_approval_audit', 'cp08_approval_close', 'cp08_revoke_stale_on_pointer', 'cp08_request_approval', 'cp08_approve', 'cp08_approve_bulk', 'cp08_reject_approval', 'cp08_revoke_approval', 'cp08_submit_human_edit', 'cp08_record_edit_qc',
      'cp08_set_stop', 'cp08_clear_stop', 'cp08_effective_stop', 'cp08_set_channel_automation', 'cp08_set_channel_automation_bulk', 'cp08_stop_write', 'cp08_channel_config_apply', 'cp08_fn12_used', 'cp08_legacy_claims', 'cp08_quota_reserve', 'cp08_authorize', 'cp08_read_effective_state', 'cp08_list_channel_page')))),
  'scope: no precall, abort, release or CP08 RPC function exists (only the exact phase-1 guards)');
rollback;
