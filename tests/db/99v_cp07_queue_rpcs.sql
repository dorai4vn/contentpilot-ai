\set ON_ERROR_STOP on
-- CP07 phase 2 (fixture prefix c7a, shared with 99u; runs right after it on its committed data): enqueue / claim / heartbeat / expire / begin_send / finish.
-- The CP08 hook is a DENY stub; the ALLOW hook below exists only inside this disposable database and is restored at the end. Disposable database only.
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
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set gw '00000000-0000-0000-0000-0000000c7a12'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
\set nope '00000000-0000-0000-0000-00000000dead'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select id as hubb from public.hubs where workspace_id = :'ws' and name = 'C07 Hub B' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
select story_id as story from public.cv_variants where id = :'var1' \gset
select snapshot_id as snap1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snap2 from public.cv_variant_revisions where variant_id = :'var2' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select set_config('c07v.ws', :'ws', false), set_config('c07v.hub', :'hub', false), set_config('c07v.story', :'story', false), set_config('c07v.asset', :'asset1', false),
  set_config('c07v.ch1', :'ch1', false), set_config('c07v.ch2', :'ch2', false), set_config('c07v.var1', :'var1', false), set_config('c07v.var2', :'var2', false),
  set_config('c07v.snap1', :'snap1', false), set_config('c07v.snap2', :'snap2', false);
-- a fresh QUEUED delivery (what CP08's release will one day produce) on channel/variant w (1|2) at repost epoch e; the superuser stands in for CP08 here
create function pg_temp.nd(e integer, w integer) returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c07v.ws')::uuid, current_setting('c07v.hub')::uuid, current_setting('c07v.story')::uuid, current_setting('c07v.ch' || w)::uuid, 'telegram',
    current_setting('c07v.var' || w)::uuid, e, 1, current_setting('c07v.snap' || w)::uuid, current_setting('c07v.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to(current_setting('c07v.ws') || '|' || current_setting('c07v.hub') || '|' || current_setting('c07v.story') || '|' || current_setting('c07v.ch' || w) || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  return v_id;
end $$;
-- N-RL: the claim is fail-closed without buckets. Direct-insert fixtures (nd) bypass enqueue, so give both channels / the platform generous buckets here (R-section tightens them).
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
select :'ws', k.kind, k.key, 1000, 1000, 1000 from (values ('channel', :'ch1'), ('bot', :'ch1'), ('channel', :'ch2'), ('bot', :'ch2'), ('platform', 'telegram')) k (kind, key)
on conflict (workspace_id, scope_kind, scope_key) do update set tokens = 1000, capacity = 1000, refill_per_sec = 1000, updated_at = now();
-- only the listed queued deliveries are due now; every other queued one is parked an hour out (deterministic claims)
create function pg_temp.only(variadic ids uuid[]) returns void language sql as $$
  update public.pq_deliveries set next_attempt_at = case when id = any (ids) then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued' $$;
create function pg_temp.expire_lease(d uuid) returns void language sql as $$
  update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = d $$;
create function pg_temp.st(d uuid) returns text language sql as $$ select state from public.pq_deliveries where id = d $$;

-- H1 fixture through the real CP06 surface: latest outcome qc_pass for both channels + a passing differentiation round, then the manager activates revision 1
select selection_id as sel from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select contentpilot_private.cv_add_outcome(:'ws', :'hub', :'sel', :'ch1', :'story', 'qc_pass', null, :'var1', 1);
select contentpilot_private.cv_add_outcome(:'ws', :'hub', :'sel', :'ch2', :'story', 'qc_pass', null, :'var2', 1);
select contentpilot_private.cv_diff_set_hash(:'sel') as dh \gset
insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (:'ws', :'hub', :'sel', 1, :'dh', pg_temp.sha('c7a-fab'));
insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
  values (:'ws', :'hub', :'sel', 1, :'ch1', :'story', :'var1', 1, 'pass'), (:'ws', :'hub', :'sel', 1, :'ch2', :'story', :'var2', 1, 'pass');
select pointer_seq as sq1 from public.cv_variants where id = :'var1' \gset
select pointer_seq as sq2 from public.cv_variants where id = :'var2' \gset
set role authenticated; select pg_temp.as_user(:'owner');
select public.activate_variant_revision(:'ws', :'hub', :'var1', 1, :'sq1'), public.activate_variant_revision(:'ws', :'hub', :'var2', 1, :'sq2');
reset role;
select pg_temp.check_mode((select count(*) = 2 from public.cv_variants where id in (:'var1', :'var2') and active_revision = 1), 'fixture: both variants active at revision 1 (qc_pass, bound image)');

-- the phase-1 fixture left d2 (var2 epoch 0, held, one DLQ row, a lease row) behind: remove only that CP07 test row so enqueue can create it for real
delete from public.pq_dead_letters where workspace_id = :'ws';
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0);
delete from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0;
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where variant_id = :'var2'), 'fixture: no delivery left for variant 2');

-- A. Principals, grants, Off ------------------------------------------------------------------------------------------------------------------
select pg_temp.check_mode((select array_agg(p.proname::text order by p.proname) = array['pq_begin_generation', 'pq_begin_send', 'pq_cancel', 'pq_claim_deliveries', 'pq_claim_generation', 'pq_enqueue_delivery', 'pq_enqueue_generation', 'pq_expire_generation', 'pq_expire_leases', 'pq_finish_delivery', 'pq_finish_generation', 'pq_heartbeat', 'pq_reconcile_delivery', 'pq_requeue_dead', 'pq_retention_cleanup', 'pq_supersede_revision', 'pq_sweep_needs_manual', 'set_pq_hub_enabled']
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like '%pq\_%' and p.proname not in ('pq_release', 'pq_abort_before_call') /* CP08 phases 2, 5 */ and has_function_privilege('authenticated', p.oid, 'execute')),
  'A0 exactly the twelve phase-2 RPCs + the Owner switch are executable by authenticated');
select pg_temp.check_mode((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'pq\_%' and (not p.prosecdef or 'search_path=""' <> all (p.proconfig) or has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))),
  'A0b every pq RPC is SECURITY DEFINER with a pinned empty search_path, closed to anon/service_role');
select pg_temp.check_mode((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace, unnest(array['anon', 'authenticated', 'service_role']) r
  where n.nspname = 'contentpilot_private' and p.proname like 'pq\_%' and has_function_privilege(r, p.oid, 'execute')), 'A0c no API role runs a private pq helper');
select format('select public.pq_enqueue_delivery(%L,%L,%L,1)', :'ws', :'hub', :'var2') as q_enq,
       format('select public.pq_claim_deliveries(%L,6)', :'ws') as q_claim,
       format('select public.pq_expire_leases(%L)', :'ws') as q_exp,
       format('select public.pq_heartbeat(%L,%L,1)', :'nope', :'nope') as q_hb,
       format('select public.pq_begin_send(%L,%L,1)', :'nope', :'nope') as q_bs,
       format('select public.pq_finish_delivery(%L,%L,1,''unknown'')', :'nope', :'nope') as q_fin \gset
set role authenticated;
select pg_temp.as_user(:'mgr');
select pg_temp.denied(:'q_enq', '42501', 'A1 an ordinary HUB manager cannot enqueue');
select pg_temp.denied(:'q_claim', '42501', 'A2 ... cannot claim');
select pg_temp.denied(:'q_exp', '42501', 'A3 ... cannot expire');
select pg_temp.denied(:'q_hb', '42501', 'A4 ... cannot heartbeat (unknown id: same answer, no id probing)');
select pg_temp.denied(:'q_bs', '42501', 'A5 ... cannot begin_send');
select pg_temp.denied(:'q_fin', '42501', 'A6 ... cannot finish');
select pg_temp.as_user(:'gw');
select pg_temp.denied(:'q_enq', '42501', 'A7 the generation worker has no delivery power (enqueue)');
select pg_temp.denied(:'q_claim', '42501', 'A8 ... (claim)');
select pg_temp.denied(:'q_fin', '42501', 'A9 ... (finish)');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(:'q_claim', '42501', 'A10 a non-member cannot claim');
set role anon;
select pg_temp.denied(:'q_claim', '42501', 'A11 anon cannot execute the worker RPCs');
reset role;
-- Off (absent / false): class N refuses even for the right principal
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP701', 'A12 Off: enqueue => feature_disabled');
select pg_temp.denied(:'q_claim', 'CP701', 'A13 Off: claim => feature_disabled');
reset role;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;

-- B. Enqueue ------------------------------------------------------------------------------------------------------------------------------------
-- queue_full: 200 pending on the channel
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select :'ws'::uuid, :'hub'::uuid, :'story'::uuid, :'ch2'::uuid, 'telegram', :'var2'::uuid, e, 1, :'snap2'::uuid, :'asset1'::uuid, 'telegram_photo', 1,
  pg_temp.sha(:'ws' || '|' || :'hub' || '|' || :'story' || '|' || :'ch2' || '|' || e::text) from generate_series(1, 200) e;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP712', 'B1 200 pending on the channel => queue_full (back-pressure, nothing dropped)');
reset role;
delete from public.pq_deliveries where variant_id = :'var2' and repost_epoch between 1 and 200;
-- not eligible: each case in a rolled-back transaction (H1 is re-read from the real CP06 rows)
begin; reset role; update public.cv_variants set active_revision = null, pointer_seq = pointer_seq + 1 where id = :'var2';
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP711', 'B2 variant without an active revision refused');
rollback;
begin; reset role;
insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome)
  select workspace_id, hub_id, selection_id, channel_id, story_id, max(seq) + 1, 'qc_fail' from public.cv_channel_outcomes where channel_id = :'ch2' group by workspace_id, hub_id, selection_id, channel_id, story_id;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP711', 'B3 latest outcome is not qc_pass => refused');
rollback;
begin; reset role; update public.social_channels set enabled = false where id = :'ch2';
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP711', 'B4 disabled channel refused');
rollback;
begin; reset role; update public.social_channels set credential_status = 'revoked' where id = :'ch2';
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP711', 'B5 channel without an active credential refused');
rollback;
begin; reset role; alter table public.cv_variant_asset_bindings disable trigger user; delete from public.cv_variant_asset_bindings where variant_id = :'var2';
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(:'q_enq', 'CP715', 'B6 no valid image => no_handoff');
rollback;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_enqueue_delivery(%L,%L,%L,7)', :'ws', :'hub', :'var2'), 'CP711', 'B7 unknown revision refused');
select pg_temp.denied(format('select public.pq_enqueue_delivery(%L,%L,%L,1)', :'ws', :'hub', :'nope'), 'CP404', 'B8 unknown variant: not found');
select pg_temp.denied(format('select public.pq_enqueue_delivery(%L,%L,%L,0)', :'ws', :'hub', :'var2'), '22023', 'B9 revision must be >= 1');
select pg_temp.check_mode((public.pq_enqueue_delivery(:'ws', :'hub', :'var1', 1) ->> 'result') = 'already_sent', 'B10 a sent logical key (tombstone) is never created again');
select (public.pq_enqueue_delivery(:'ws', :'hub', :'var2', 1))::text as e1 \gset
select pg_temp.check_mode((:'e1'::jsonb ->> 'result') = 'created' and (:'e1'::jsonb ->> 'state') = 'held' and (:'e1'::jsonb ->> 'revision') = '1', 'B11 enqueue creates one held delivery');
select (public.pq_enqueue_delivery(:'ws', :'hub', :'var2', 1))::text as e2 \gset
select pg_temp.check_mode((:'e2'::jsonb ->> 'result') = 'existing' and (:'e2'::jsonb ->> 'delivery_id') = (:'e1'::jsonb ->> 'delivery_id'), 'B12 same call again => the same row (idempotent)');
reset role;
select pg_temp.check_mode((select count(*) = 1 and bool_and(state = 'held' and idempotency_key = pg_temp.sha(:'ws' || '|' || :'hub' || '|' || :'story' || '|' || :'ch2' || '|0')) from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0),
  'B13 exactly one row, held, stable idempotency key');
-- cross-HUB: HUB B (switched on) does not own the variant
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hubb', true);
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_enqueue_delivery(%L,%L,%L,1)', :'ws', :'hubb', :'var2'), 'CP404', 'B14 a variant of another HUB cannot be enqueued through HUB B');
select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hubb', false);
reset role;

-- C. Claim: lease, fence, in-flight ceilings -----------------------------------------------------------------------------------------------------
select pg_temp.nd(11, 1) as x1, pg_temp.nd(12, 1) as x2, pg_temp.nd(11, 2) as x3 \gset
select pg_temp.only(:'x1', :'x2', :'x3');
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'inflight_hub', 1);
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl1 \gset
select pg_temp.check_mode(jsonb_array_length(:'cl1'::jsonb) = 1, 'C1 per-HUB ceiling lowered to 1 by configuration: one claim only');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'C2 ceiling reached: nothing more is leased (no waiting, no error)');
reset role;
update contentpilot_private.pq_config set value = 2 where key = 'inflight_hub';
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl2 \gset
select pg_temp.check_mode(jsonb_array_length(:'cl2'::jsonb) = 1, 'C3 ceiling raised to 2: exactly one more');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'C4 hub ceiling 2 / channel ceiling 1: no third claim');
reset role;
select (:'cl1'::jsonb -> 0 ->> 'delivery_id') as a, (:'cl1'::jsonb -> 0 ->> 'lease_token') as ta, (:'cl1'::jsonb -> 0 ->> 'fence') as fa,
       (:'cl2'::jsonb -> 0 ->> 'delivery_id') as b, (:'cl2'::jsonb -> 0 ->> 'lease_token') as tb, (:'cl2'::jsonb -> 0 ->> 'fence') as fb \gset
select pg_temp.check_mode((:'cl1'::jsonb -> 0 ->> 'channel_id') <> (:'cl2'::jsonb -> 0 ->> 'channel_id'), 'C5 the two leased deliveries sit on different channels (per-channel ceiling 1)');
select pg_temp.check_mode((select count(*) = 2 and bool_and(state = 'leased') from public.pq_deliveries where id in (:'a', :'b')) and :'fa' = '1' and :'fb' = '1', 'C6 leased, fence 1');
select pg_temp.check_mode((select count(*) = 2 and bool_and(worker_id = :'dw' and lease_expires_at > clock_timestamp() and lease_token is not null) from contentpilot_private.pq_leases where delivery_id in (:'a', :'b')),
  'C7 lease rows: owned by the worker principal, unexpired');
select pg_temp.check_mode((select attempt_count = 0 from public.pq_deliveries where id = :'a'), 'C8 leasing does not count an attempt');
delete from contentpilot_private.pq_config where key = 'inflight_hub';
-- heartbeat
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode(public.pq_heartbeat(:'a', :'ta', :'fa'::bigint) > clock_timestamp(), 'C9 heartbeat with the live token + fence extends the lease');
select pg_temp.denied(format('select public.pq_heartbeat(%L,%L,%s)', :'a', :'nope', :'fa'), 'CP710', 'C10 heartbeat: wrong token => stale_lease');
select pg_temp.denied(format('select public.pq_heartbeat(%L,%L,%s)', :'a', :'ta', 99), 'CP710', 'C11 heartbeat: right token, wrong fence => stale_lease');
-- begin_send is refused by the CP08 DENY stub (N-6): nothing can reach `sending` before CP08 exists
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'a', :'ta', :'fa'), 'CP714', 'C12 CP08 not installed (DENY stub): begin_send refused, fail-closed');
reset role;
select pg_temp.check_mode(pg_temp.st(:'a') = 'leased' and (select attempt_count = 0 from public.pq_deliveries where id = :'a')
  and not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'a'), 'C13 the refusal left no attempt and no state change');
-- disposable-DB test double for the CP08 hook (the exact installed definition is captured here and restored at the end of this file)
select set_config('cp08.send_def', pg_get_functiondef(p.oid), false), set_config('cp08.send_md5', md5(p.prosrc), false), set_config('cp08.send_acl', coalesce(p.proacl::text, ''), false) from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure;
create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as $$ select 'allow'::text $$;

-- D. begin_send / finish: P-2, N-5 ----------------------------------------------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'a', :'nope', :'fa'), 'CP710', 'D1 begin_send: wrong token => stale_lease');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'a', :'ta', 99), 'CP710', 'D2 begin_send: right token, old/wrong fence => stale_lease');
select public.pq_begin_send(:'a', :'ta', :'fa'::bigint)::text as bs \gset
select pg_temp.check_mode((:'bs'::jsonb ->> 'result') = 'sending' and (:'bs'::jsonb ->> 'attempt_no') = '1', 'D3 begin_send with the hook ALLOW => sending, attempt 1');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'a', :'ta', :'fa'), 'CP710', 'D4 begin_send twice (state is already sending) => stale_lease');
reset role;
select pg_temp.check_mode((select state = 'sending' and attempt_count = 1 and external_post_id is null from public.pq_deliveries where id = :'a'), 'D5 sending, one attempt, no external id');
select pg_temp.check_mode((select outcome = 'unknown' and ended_at is null and revision = 1 from public.pq_delivery_attempts where delivery_id = :'a' and attempt_no = 1), 'D6 the attempt is written (open, unknown) BEFORE any external call');
select pg_temp.check_mode((select f.fence = 1 and f.lease_token_hash = pg_temp.sha(:'ta') from contentpilot_private.pq_attempt_fences f where f.delivery_id = :'a' and f.attempt_no = 1), 'D7 attempt fence stored with the HASH of the lease token only');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''p1'')', :'a', :'nope', :'fa'), 'CP710', 'D8 finish: wrong token => stale_lease');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''p1'')', :'a', :'ta', 99), 'CP710', 'D9 finish: right token, wrong fence => stale_lease');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'')', :'a', :'ta', :'fa'), '22023', 'D10 sent needs an external id');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''rejected'',''p1'')', :'a', :'ta', :'fa'), '22023', 'D11 a failure carries no external id');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''bogus'')', :'a', :'ta', :'fa'), '22023', 'D12 unknown outcome refused');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''rejected'',''Bad Code'')', :'a', :'ta', :'fa'), '22023', 'D13 the error code is an internal code only');
reset role;
select pg_temp.check_mode(pg_temp.st(:'a') = 'sending', 'D14 refused finishes changed nothing');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_finish_delivery(:'a', :'ta', :'fa'::bigint, 'sent', 'post-a')::text as fin \gset
reset role;
select pg_temp.check_mode((:'fin'::jsonb ->> 'result') = 'settled' and (:'fin'::jsonb ->> 'state') = 'sent', 'D15 finish sent => sent');
select pg_temp.check_mode((select state = 'sent' and external_post_id = 'post-a' and completed_at is not null and attempt_count = 1 from public.pq_deliveries where id = :'a'), 'D16 sent: external id + completed_at, still one attempt');
select pg_temp.check_mode((select outcome = 'sent' and ended_at is not null and external_post_id = 'post-a' from public.pq_delivery_attempts where delivery_id = :'a' and attempt_no = 1), 'D17 attempt settled as sent');
select pg_temp.check_mode((select lease_token is null and worker_id is null and fence = 2 from contentpilot_private.pq_leases where delivery_id = :'a'), 'D18 lease cleared, fence moved on (old token is dead)');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-a'')', :'a', :'ta', :'fa'), 'CP710', 'D19 replayed finish on a sent delivery => stale_lease (terminal, no second settlement)');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-zz'')', :'a', :'ta', :'fa'), 'CP710', 'D20 a zombie cannot overwrite the external id');
reset role;

-- E. Lease expiry and unknown outcomes: P-5, N-1, P-6, N-17, N-12 ----------------------------------------------------------------------------
select pg_temp.expire_lease(:'b');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'b', :'tb', :'fb'), 'CP710', 'E1 a lapsed lease cannot begin_send (zombie)');
select pg_temp.denied(format('select public.pq_heartbeat(%L,%L,%s)', :'b', :'tb', :'fb'), 'CP710', 'E2 a lapsed lease cannot be revived by heartbeat');
select pg_temp.check_mode((public.pq_expire_leases(:'ws') ->> 'requeued') = '1', 'E3 expire: the lapsed `leased` goes back to queued');
reset role;
select pg_temp.check_mode((select state = 'queued' and attempt_count = 0 from public.pq_deliveries where id = :'b') and (select fence = 2 and lease_token is null from contentpilot_private.pq_leases where delivery_id = :'b'),
  'E4 requeued without counting an attempt; fence moved on');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'b', :'tb', :'fb'), 'CP710', 'E5 the old token is useless once requeued');
reset role;
select pg_temp.only(:'b');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl3 \gset
reset role;
select (:'cl3'::jsonb -> 0 ->> 'delivery_id') as b2, (:'cl3'::jsonb -> 0 ->> 'lease_token') as tb2, (:'cl3'::jsonb -> 0 ->> 'fence') as fb2 \gset
select pg_temp.check_mode(:'b2' = :'b' and :'fb2' = '3' and :'tb2' <> :'tb', 'E6 another claim leases it again with a higher fence and a new token (P-5)');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'b', :'tb', :'fb2'), 'CP710', 'E7 old token + new fence refused');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'b', :'tb2', :'fb'), 'CP710', 'E8 new token + old fence refused');
select public.pq_begin_send(:'b', :'tb2', :'fb2'::bigint);
reset role;
-- a lapsed `sending` is outcome_unknown and stays there (N-ZB / N-1)
select pg_temp.expire_lease(:'b');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode((public.pq_expire_leases(:'ws') ->> 'outcome_unknown') = '1', 'E9 expire: a lapsed `sending` => outcome_unknown');
reset role;
update public.pq_deliveries set next_attempt_at = now() - interval '2 days' where id = :'b'; -- "24h later": elapsed time must change nothing
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_expire_leases(:'ws'); select public.pq_expire_leases(:'ws');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'E10 claim never picks an outcome_unknown delivery up again');
reset role;
select pg_temp.check_mode(pg_temp.st(:'b') = 'outcome_unknown' and (select attempt_count = 1 from public.pq_deliveries where id = :'b')
  and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'b') and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'b'),
  'E11 still outcome_unknown, one attempt only (no resend, no auto-requeue by time)');
-- late_report with the right token succeeds (the zombie did send)
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-b'')', :'b', :'tb', :'fb2'), 'CP710', 'E12 late report with the OLD lease token (fence right) => stale_lease');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-b'')', :'b', :'tb2', 1), 'CP710', 'E13 late report with the right token but a fence that matches no attempt => stale_lease');
reset role;
select pg_temp.check_mode(pg_temp.st(:'b') = 'outcome_unknown', 'E14 bad late reports changed nothing');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_finish_delivery(:'b', :'tb2', :'fb2'::bigint, 'sent', 'post-b')::text as lr \gset
reset role;
select pg_temp.check_mode((:'lr'::jsonb ->> 'result') = 'late_report' and pg_temp.st(:'b') = 'reconciled_sent', 'E15 late success on outcome_unknown => reconciled_sent (P-6)');
select pg_temp.check_mode((select external_post_id = 'post-b' and completed_at is not null from public.pq_deliveries where id = :'b')
  and (select outcome = 'late_report' and external_post_id = 'post-b' and ended_at is not null from public.pq_delivery_attempts where delivery_id = :'b' and attempt_no = 1), 'E16 external id and attempt recorded as late_report');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-b2'')', :'b', :'tb2', :'fb2'), 'CP710', 'E17 a second late report is refused (terminal)');
reset role;

-- F. Late failure is not evidence; late success cancels a pending re-send (N-17, N-12) -----------------------------------------------------------
select pg_temp.nd(21, 1) as c \gset
select pg_temp.only(:'c');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl4 \gset
reset role;
select (:'cl4'::jsonb -> 0 ->> 'lease_token') as tc, (:'cl4'::jsonb -> 0 ->> 'fence') as fc \gset
select pg_temp.check_mode((:'cl4'::jsonb -> 0 ->> 'delivery_id') = :'c', 'F0 claimed');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_begin_send(:'c', :'tc', :'fc'::bigint);
reset role;
select pg_temp.expire_lease(:'c');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_expire_leases(:'ws');
select pg_temp.check_mode((public.pq_finish_delivery(:'c', :'tc', :'fc'::bigint, 'connect_failed') ->> 'result') = 'late_failure_ignored', 'F1 a late FAILURE report is ignored');
reset role;
select pg_temp.check_mode(pg_temp.st(:'c') = 'outcome_unknown' and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'c'), 'F2 it is no evidence of "not sent": still outcome_unknown, attempt still open');
-- stand-in for a future reconcile that put it back in the queue and another worker re-leased it
update public.pq_deliveries set state = 'queued', next_attempt_at = now() - interval '1 minute' where id = :'c';
select pg_temp.only(:'c');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl5 \gset
reset role;
select (:'cl5'::jsonb -> 0 ->> 'lease_token') as tc2, (:'cl5'::jsonb -> 0 ->> 'fence') as fc2 \gset
select pg_temp.check_mode(:'tc2' <> :'tc' and :'fc2'::bigint > :'fc'::bigint, 'F3 re-leased with a newer fence');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_finish_delivery(:'c', :'tc', :'fc'::bigint, 'sent', 'post-c')::text as lr2 \gset
reset role;
select pg_temp.check_mode((:'lr2'::jsonb ->> 'result') = 'late_report' and pg_temp.st(:'c') = 'reconciled_sent', 'F4 the late success from the first sender settles the delivery and cancels the pending re-send');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'c', :'tc2', :'fc2'), 'CP710', 'F5 the worker that held the new lease gets stale_lease (no second send)');
reset role;

-- G. finish outcomes: rejected / transient / unknown / exhaustion -------------------------------------------------------------------------------
-- drive(d): claim exactly d and begin_send it (SECURITY DEFINER test helper so it can also park the other queued rows); returns "token fence"
create function pg_temp.drive(d uuid) returns text security definer language plpgsql as $$
declare cl jsonb; t text; f text;
begin
  perform pg_temp.only(d);
  cl := public.pq_claim_deliveries(current_setting('c07v.ws')::uuid, 6);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'drive: not claimed (%)', cl; end if;
  t := cl -> 0 ->> 'lease_token'; f := cl -> 0 ->> 'fence';
  perform public.pq_begin_send(d, t::uuid, f::bigint);
  return t || ' ' || f;
end $$;
create function pg_temp.settle(d uuid, tok text, fnc text, outcome text, ext text default null, code text default null) returns jsonb security definer language sql as $$
  select public.pq_finish_delivery(d, tok::uuid, fnc::bigint, outcome, ext, code) $$;
select pg_temp.as_user(:'dw');
-- G1 rejected (credential_invalid): dead + DLQ row, never retried
select pg_temp.nd(31, 2) as g1 \gset
select pg_temp.drive(:'g1') as r1 \gset
select split_part(:'r1', ' ', 1) as t1, split_part(:'r1', ' ', 2) as f1 \gset
select pg_temp.check_mode((pg_temp.settle(:'g1', :'t1', :'f1', 'rejected', null, 'credential_invalid') ->> 'state') = 'dead', 'G1 rejected => dead (credential_invalid, no retry)');
select pg_temp.check_mode((select state = 'dead' and last_error_code = 'credential_invalid' and completed_at is null from public.pq_deliveries where id = :'g1')
  and (select outcome = 'rejected' and error_code = 'credential_invalid' and ended_at is not null from public.pq_delivery_attempts where delivery_id = :'g1')
  and (select count(*) = 1 and bool_and(reason_code = 'credential_invalid' and not (final_state ?| array['lease_token', 'fence', 'worker_id'])) from public.pq_dead_letters where delivery_id = :'g1'), 'G2 dead row + attempt + one DLQ row without lease material');
select pg_temp.only(:'g1');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'G3 a dead delivery is never claimed again');
-- G4 unknown outcome (timeout after writing the request): outcome_unknown, attempt left open
select pg_temp.nd(32, 1) as g2 \gset
select pg_temp.drive(:'g2') as r2 \gset
select split_part(:'r2', ' ', 1) as t2, split_part(:'r2', ' ', 2) as f2 \gset
select pg_temp.check_mode((pg_temp.settle(:'g2', :'t2', :'f2', 'unknown', null, 'http_timeout') ->> 'state') = 'outcome_unknown', 'G4 unknown => outcome_unknown (never queued)');
select pg_temp.check_mode((select ended_at is null and outcome = 'unknown' and error_code = 'http_timeout' from public.pq_delivery_attempts where delivery_id = :'g2'), 'G5 attempt stays open for a possible late_report');
-- G6 pre-live transient failure: back to queued later, attempt settled and counted
select pg_temp.nd(33, 1) as g3 \gset
select pg_temp.drive(:'g3') as r3 \gset
select split_part(:'r3', ' ', 1) as t3, split_part(:'r3', ' ', 2) as f3 \gset
select pg_temp.check_mode((pg_temp.settle(:'g3', :'t3', :'f3', 'connect_failed', null, 'connect_failed') ->> 'state') = 'queued', 'G6 connect failure => queued');
select pg_temp.check_mode((select attempt_count = 1 and next_attempt_at > now() and last_error_code = 'connect_failed' from public.pq_deliveries where id = :'g3')
  and (select outcome = 'transient_prelive' and ended_at is not null from public.pq_delivery_attempts where delivery_id = :'g3'), 'G7 retry scheduled in the future, attempt counted and settled');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'G8 not claimable before next_attempt_at');
-- G9 exhaustion: the last allowed attempt failing before the wire => dead + DLQ
select pg_temp.nd(34, 2) as g4 \gset
update public.pq_deliveries set max_attempts = 1 where id = :'g4';
select pg_temp.drive(:'g4') as r4 \gset
select split_part(:'r4', ' ', 1) as t4, split_part(:'r4', ' ', 2) as f4 \gset
select pg_temp.check_mode((pg_temp.settle(:'g4', :'t4', :'f4', 'connect_failed', null, 'connect_failed') ->> 'state') = 'dead', 'G9 max_attempts reached => dead');
select pg_temp.check_mode((select reason_code = 'attempts_exhausted' from public.pq_dead_letters where delivery_id = :'g4'), 'G10 ... with a DLQ row attempts_exhausted');

-- N. Phase 3: conservative classifier, backoff/jitter/retry-after, reconcile (E AND (S OR F)), no caller-supplied generic transient --------------------
reset role;
create function pg_temp.settle2(d uuid, tok text, fnc text, outcome text, ra integer) returns jsonb security definer language sql as $$
  select public.pq_finish_delivery(d, tok::uuid, fnc::bigint, outcome, null, null, ra) $$;
create function pg_temp.nxt(d uuid) returns numeric language sql as $$ select extract(epoch from next_attempt_at - clock_timestamp()) from public.pq_deliveries where id = d $$;
select pg_temp.nd(151, 1) as n1 \gset
select pg_temp.drive(:'n1') as rn1 \gset
select split_part(:'rn1', ' ', 1) as tn1, split_part(:'rn1', ' ', 2) as fn1 \gset
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select pg_temp.settle(%L,%L,%L,%L)', :'n1', :'tn1', :'fn1', 'transient_prelive'), '22023', 'N1 a caller-supplied generic "transient_prelive" outcome is not accepted');
select pg_temp.denied(format('select pg_temp.settle2(%L,%L,%L,%L,30)', :'n1', :'tn1', :'fn1', 'connect_failed'), '22023', 'N2 retry-after is only valid with rate_limited');
select pg_temp.check_mode(pg_temp.st(:'n1') = 'sending', 'N2b rejected reports changed nothing');
-- N3 unverified 429 (platform flag off by default) is NOT proof of "nothing happened" => outcome_unknown, attempt left open
select pg_temp.check_mode((pg_temp.settle2(:'n1', :'tn1', :'fn1', 'rate_limited', 60) ->> 'state') = 'outcome_unknown'
  and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'n1'), 'N3 429 without the verified-provider flag => outcome_unknown (no retry)');
-- N4 with the flag on, a 429 retries no earlier than retry-after
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'provider_429_rejects_telegram', 1) on conflict (workspace_id, key) do update set value = 1;
select pg_temp.nd(152, 2) as n4 \gset
select pg_temp.drive(:'n4') as rn4 \gset
select split_part(:'rn4', ' ', 1) as tn4, split_part(:'rn4', ' ', 2) as fn4 \gset
select pg_temp.settle2(:'n4', :'tn4', :'fn4', 'rate_limited', 120)->>'state' as st_n4 \gset
select pg_temp.check_mode(:'st_n4' = 'queued' and pg_temp.nxt(:'n4') between 110 and 125
  and (select outcome = 'rate_limited' and ended_at is not null from public.pq_delivery_attempts where delivery_id = :'n4'), 'N4 verified 429 => queued, delay >= retry-after (120 s), attempt settled as rate_limited');
select pg_temp.nd(153, 1) as n5 \gset
select pg_temp.drive(:'n5') as rn5 \gset
select split_part(:'rn5', ' ', 1) as tn5, split_part(:'rn5', ' ', 2) as fn5 \gset
select pg_temp.settle2(:'n5', :'tn5', :'fn5', 'rate_limited', 86400)->>'state' as st_n5 \gset
select pg_temp.check_mode(:'st_n5' = 'queued' and pg_temp.nxt(:'n5') between 86390 and 86410, 'N5 a retry-after above the 3600 s backoff cap is honoured in full (never sent earlier than the provider window)');
delete from contentpilot_private.pq_config where workspace_id = :'ws' and key = 'provider_429_rejects_telegram';
-- N6 full jitter: first attempt delay in [5, 30]; after 3 earlier attempts in [5, 240]
select pg_temp.nd(154, 1) as n6 \gset
select pg_temp.drive(:'n6') as rn6 \gset
select split_part(:'rn6', ' ', 1) as tn6, split_part(:'rn6', ' ', 2) as fn6 \gset
select pg_temp.settle2(:'n6', :'tn6', :'fn6', 'connect_failed', null)->>'state' as st_n6 \gset
select pg_temp.check_mode(:'st_n6' = 'queued' and pg_temp.nxt(:'n6') between 3 and 31, 'N6 connect failure: first delay within full-jitter [5, 30] s');
select pg_temp.nd(155, 2) as n7 \gset
update public.pq_deliveries set attempt_count = 3 where id = :'n7';
select pg_temp.drive(:'n7') as rn7 \gset
select split_part(:'rn7', ' ', 1) as tn7, split_part(:'rn7', ' ', 2) as fn7 \gset
select pg_temp.settle2(:'n7', :'tn7', :'fn7', 'connect_failed', null)->>'state' as st_n7 \gset
select pg_temp.check_mode(:'st_n7' = 'queued' and pg_temp.nxt(:'n7') between 3 and 241, 'N7 4th attempt: delay within [5, 240] s (exponential ceiling, jittered)');
-- N8 invalid credentials: dead + DLQ credential_invalid, never retried with the same credential
select pg_temp.nd(156, 1) as n8 \gset
select pg_temp.drive(:'n8') as rn8 \gset
select split_part(:'rn8', ' ', 1) as tn8, split_part(:'rn8', ' ', 2) as fn8 \gset
select pg_temp.settle2(:'n8', :'tn8', :'fn8', 'credential_invalid', null)->>'state' as st_n8 \gset
select pg_temp.check_mode(:'st_n8' = 'dead'
  and (select reason_code = 'credential_invalid' from public.pq_dead_letters where delivery_id = :'n8'), 'N8 credential_invalid => dead + DLQ credential_invalid');

-- P-4 jitter distribution: 1000 samples per attempt number, each a real claim -> begin_send -> finish(connect_failed). Delay = next_attempt_at - clock; bounded between the
-- clock read before and after the call, so the check is exact (no sleep, no tolerance). Each sampled row is cancelled at once (valid edge) so it never competes later.
create temp table p4 (batch integer, lo_gap float8, hi_gap float8);
create function pg_temp.p4_run(batch integer, base integer, w integer, prior integer, k integer) returns void language plpgsql as $$
declare d uuid; r text; t0 timestamptz; t1 timestamptz; nat timestamptz; res jsonb;
begin
  for i in 1..k loop
    d := pg_temp.nd(base + i, w);
    if prior > 0 then update public.pq_deliveries set attempt_count = prior where id = d; end if;
    r := pg_temp.drive(d);
    t0 := clock_timestamp();
    res := pg_temp.settle2(d, split_part(r, ' ', 1), split_part(r, ' ', 2), 'connect_failed', null);
    t1 := clock_timestamp();
    select next_attempt_at into nat from public.pq_deliveries where id = d;
    if res ->> 'state' <> 'queued' then raise exception 'p4: sample % not requeued (%)', i, res; end if;
    insert into p4 values (batch, extract(epoch from nat - t1), extract(epoch from nat - t0)); -- true delay lies in [lo_gap, hi_gap]
    update public.pq_deliveries set state = 'cancelled', completed_at = now() where id = d;
  end loop;
end $$;
select pg_temp.p4_run(1, 10000, 2, 0, 1000);
select pg_temp.p4_run(4, 20000, 2, 3, 1000);
select pg_temp.check_mode((select count(*) = 1000 from p4 where batch = 1) and (select count(*) = 1000 from p4 where batch = 4), 'P4a 1000 samples per attempt number');
-- attempt 1: ceiling min(900, 30 * 2^0) = 30; attempt 4: min(900, 30 * 2^3) = 240; floor 5 for both
select pg_temp.check_mode((select min(hi_gap) >= 5 and max(lo_gap) <= 30 from p4 where batch = 1), 'P4b attempt 1: every delay within [5, 30] s');
select pg_temp.check_mode((select min(hi_gap) >= 5 and max(lo_gap) <= 240 from p4 where batch = 4), 'P4c attempt 4: every delay within [5, 240] s');
-- it is jittered, not a constant or a clamp: spread over the whole window (5 equal bins each get >= 100 of ~200 expected; chance of failure is astronomically small)
select pg_temp.check_mode((select count(*) = 5 and min(c) >= 100 from (select count(*) c from p4 where batch = 1 group by greatest(0, least(4, floor(((lo_gap + hi_gap) / 2 - 5) / 5)))) b), 'P4d attempt 1: delays spread over the window (full jitter)');
select pg_temp.check_mode((select count(*) = 5 and min(c) >= 100 from (select count(*) c from p4 where batch = 4 group by greatest(0, least(4, floor(((lo_gap + hi_gap) / 2 - 5) / 47)))) b), 'P4e attempt 4: delays spread over the window (full jitter)');
select pg_temp.check_mode((select count(distinct round(lo_gap::numeric, 3)) >= 900 from p4 where batch = 1), 'P4f delays are not a few fixed values');
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and repost_epoch >= 10000 and state <> 'cancelled'), 'P4g no sample row is left active');

-- R. reconcile: fail closed ---------------------------------------------------------------------------------------------------------------------
-- g2 (G4) is outcome_unknown with its attempt still open
set role authenticated; select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_reconcile_delivery(%L, %L)', :'g2', 'needs_manual'), '42501', 'R1 a stranger cannot reconcile');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_reconcile_delivery(%L, %L)', :'g2', 'needs_manual'), '42501', 'R2 the delivery worker is not a HUB manager');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.pq_reconcile_delivery(%L, %L)', :'g2', 'requeue'), '42501', 'R3 requeue is Owner-only (a manager is not enough)');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.pq_reconcile_delivery(%L, %L, %L)', :'g2', 'requeue', 'x'), '22023', 'R4 requeue takes no external id');
select pg_temp.denied(format('select public.pq_reconcile_delivery(%L, %L)', :'g2', 'confirm_sent'), '22023', 'R5 confirm_sent needs an external id');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'g2', 'requeue') ->> 'result') = 'refused' and pg_temp.st(:'g2') = 'outcome_unknown'
  and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'g2'), 'R6 requeue without provider evidence is refused: state and open attempt untouched');
reset role;
select pg_temp.check_mode((select count(*) = 1 and bool_and((detail ->> 'e') = 'false') from contentpilot_private.pq_audit_log where action = 'pq_reconcile_refused' and detail ->> 'delivery_id' = :'g2'), 'R7 the refusal is audited with E=false');
-- E AND (S OR F): replace the two provider stubs (disposable DB only), prove each combination, restore the DENY stubs
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'g2', 'requeue') ->> 'result') = 'refused', 'R8 E alone is not enough (an unfinished sender still exists, F unavailable)');
reset role;
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'g2', 'requeue') ->> 'result') = 'requeue' and pg_temp.st(:'g2') = 'queued'
  and (select attempt_count = 1 from public.pq_deliveries where id = :'g2') and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'g2'), 'R9 E AND F => queued; attempt_count and the old open attempt (evidence) are preserved');
reset role;
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
select pg_temp.check_mode(not contentpilot_private.pq_provider_absence_evidence(gen_random_uuid()) and not contentpilot_private.pq_provider_idempotency_enforced(gen_random_uuid()), 'R10 provider evidence stubs restored to fail-closed');
update public.pq_deliveries set next_attempt_at = now() + interval '1 hour' where id = :'g2' and state = 'queued';
-- manager statement with an external id => reconciled_sent (design §4.4 (1)); closes open attempts but keeps them
select pg_temp.as_user(:'dw');
select pg_temp.nd(157, 1) as r11 \gset
select pg_temp.drive(:'r11') as rr11 \gset
select split_part(:'rr11', ' ', 1) as tr11, split_part(:'rr11', ' ', 2) as fr11 \gset
select pg_temp.settle(:'r11', :'tr11', :'fr11', 'unknown', null, 'http_timeout');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'r11', 'needs_manual') ->> 'result') = 'needs_manual' and pg_temp.st(:'r11') = 'needs_manual', 'R11 outcome_unknown -> needs_manual');
select public.pq_reconcile_delivery(:'r11', 'confirm_sent', 'post-r11') ->> 'result' as res12 \gset
select pg_temp.check_mode(:'res12' = 'confirm_sent' and pg_temp.st(:'r11') = 'reconciled_sent'
  and (select external_post_id = 'post-r11' from public.pq_deliveries where id = :'r11')
  and (select count(*) = 1 and bool_and(ended_at is null and error_code = 'http_timeout') from public.pq_delivery_attempts where delivery_id = :'r11'),
  'R12 confirm_sent with external id => reconciled_sent; the attempt row is NOT closed (a statement is no proof that no sender is live)');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'r11', 'needs_manual') ->> 'result') = 'not_reconcilable', 'R13 a settled delivery cannot be reconciled again');
reset role;
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_unresolved_sender' and detail ->> 'delivery_id' = :'r11' and detail ->> 'via' = 'manager_confirm' and (detail ->> 'open_attempts')::int = 1), 'R12b the unresolved sender is audited');
select pg_temp.as_user(:'dw');

-- H. Off: class N stops, class S keeps settling ---------------------------------------------------------------------------------------------------
select pg_temp.nd(41, 1) as h1d, pg_temp.nd(42, 2) as h2d \gset
select pg_temp.only(:'h1d', :'h2d');
select public.pq_claim_deliveries(:'ws', 6)::text as clh \gset
select (:'clh'::jsonb -> 0 ->> 'delivery_id') as ha, (:'clh'::jsonb -> 0 ->> 'lease_token') as hta, (:'clh'::jsonb -> 0 ->> 'fence') as hfa,
       (:'clh'::jsonb -> 1 ->> 'delivery_id') as hb, (:'clh'::jsonb -> 1 ->> 'lease_token') as htb, (:'clh'::jsonb -> 1 ->> 'fence') as hfb \gset
select pg_temp.check_mode(jsonb_array_length(:'clh'::jsonb) = 2, 'H0 two leased (default ceilings: channel 1, HUB 2)');
select public.pq_begin_send(:'hb', :'htb', :'hfb'::bigint);
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', false); select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'ha', :'hta', :'hfa'), 'CP701', 'H1 Off: begin_send refused (no new external call after Off)');
select pg_temp.denied(:'q_claim', 'CP701', 'H2 Off: claim refused');
select pg_temp.denied(:'q_enq', 'CP701', 'H3 Off: enqueue refused');
select pg_temp.check_mode(public.pq_heartbeat(:'ha', :'hta', :'hfa'::bigint) > clock_timestamp(), 'H4 Off: heartbeat (class S) still works');
select pg_temp.check_mode((public.pq_finish_delivery(:'hb', :'htb', :'hfb'::bigint, 'sent', 'post-hb') ->> 'state') = 'sent', 'H5 Off: finish (class S) still settles the call that already left');
reset role;
select pg_temp.expire_lease(:'ha');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode((public.pq_expire_leases(:'ws') ->> 'requeued') = '1', 'H6 Off: expire (class S) still sweeps');
select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); select pg_temp.as_user(:'dw');
reset role;

-- I. H1 is re-read at claim and at begin_send (CP06 changes the active revision / channel) -----------------------------------------------------
select pg_temp.nd(51, 1) as i1 \gset
select pg_temp.only(:'i1');
begin;
update public.cv_variants set active_revision = null, pointer_seq = pointer_seq + 1 where id = :'var1';
select public.pq_claim_deliveries(:'ws', 6)::text as cli \gset
select pg_temp.check_mode(jsonb_array_length(:'cli'::jsonb) = 0 and pg_temp.st(:'i1') = 'held' and (select held_reason = 'h1_stale' from public.pq_deliveries where id = :'i1'), 'I1 claim: the revision is no longer active => held (h1_stale), not leased');
select pg_temp.check_mode((select fence = 1 and lease_token is null from contentpilot_private.pq_leases where delivery_id = :'i1'), 'I2 fence moved on, no lease');
rollback;
select pg_temp.only(:'i1');
begin;
update public.social_channels set credential_version = 2 where id = :'ch1';
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0 and pg_temp.st(:'i1') = 'held', 'I2b claim: credential_version drifted since enqueue => held, not leased');
rollback;
select pg_temp.only(:'i1');
select public.pq_claim_deliveries(:'ws', 6)::text as cli2 \gset
select (:'cli2'::jsonb -> 0 ->> 'lease_token') as ti, (:'cli2'::jsonb -> 0 ->> 'fence') as fi \gset
begin;
update public.social_channels set enabled = false where id = :'ch1';
select pg_temp.check_mode((public.pq_begin_send(:'i1', :'ti', :'fi'::bigint) ->> 'result') = 'held', 'I3 begin_send: channel disabled meanwhile => held (h1_stale), nothing sent');
select pg_temp.check_mode(pg_temp.st(:'i1') = 'held' and not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'i1'), 'I4 no attempt written');
rollback;
select pg_temp.expire_lease(:'i1');
select public.pq_expire_leases(:'ws');

-- K. Stale reports cannot mutate a newer attempt; late reports are bound to the original sender (review items) ------------------------------------
select pg_temp.nd(91, 1) as k \gset
select pg_temp.only(:'k');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as clk1 \gset
select (:'clk1'::jsonb -> 0 ->> 'lease_token') as tk1, (:'clk1'::jsonb -> 0 ->> 'fence') as fk1 \gset
select public.pq_begin_send(:'k', :'tk1', :'fk1'::bigint);
reset role;
select pg_temp.expire_lease(:'k');
set role authenticated; select pg_temp.as_user(:'dw'); select public.pq_expire_leases(:'ws'); reset role;
update public.pq_deliveries set state = 'queued', next_attempt_at = now() - interval '1 minute' where id = :'k'; -- stand-in for a future reconcile
select pg_temp.only(:'k');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as clk2 \gset
select (:'clk2'::jsonb -> 0 ->> 'lease_token') as tk2, (:'clk2'::jsonb -> 0 ->> 'fence') as fk2 \gset
select public.pq_begin_send(:'k', :'tk2', :'fk2'::bigint);
reset role;
select pg_temp.expire_lease(:'k'); -- the newer attempt's lease has lapsed but is not swept: the old stale failure must NOT settle it
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode((public.pq_finish_delivery(:'k', :'tk1', :'fk1'::bigint, 'rejected', null, 'old_fail') ->> 'result') = 'late_failure_ignored', 'K1 a stale failure is ignored');
reset role;
select pg_temp.check_mode(pg_temp.st(:'k') = 'sending' and (select lease_token = :'tk2'::uuid and fence = :'fk2'::bigint from contentpilot_private.pq_leases where delivery_id = :'k')
  and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'k' and attempt_no = 2), 'K2 ... and wrote nothing: the newer sending attempt, its lease and fence are untouched');
-- a different principal that learned the token and fence cannot report late (stored original sender differs)
alter table contentpilot_private.pq_attempt_fences disable trigger pq_attempt_fences_immutable;
update contentpilot_private.pq_attempt_fences set worker_id = :'nope' where delivery_id = :'k' and attempt_no = 1;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_finish_delivery(%L,%L,%s,''sent'',''post-k'')', :'k', :'tk1', :'fk1'), 'CP710', 'K3 late success from a principal other than the original sender => stale_lease');
reset role;
update contentpilot_private.pq_attempt_fences set worker_id = :'dw' where delivery_id = :'k' and attempt_no = 1;
alter table contentpilot_private.pq_attempt_fences enable trigger pq_attempt_fences_immutable;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode((public.pq_finish_delivery(:'k', :'tk1', :'fk1'::bigint, 'sent', 'post-k') ->> 'result') = 'late_report', 'K4 the original sender''s late success is accepted');
reset role;
select pg_temp.check_mode(pg_temp.st(:'k') = 'reconciled_sent'
  and (select outcome = 'late_report' and ended_at is not null from public.pq_delivery_attempts where delivery_id = :'k' and attempt_no = 1)
  and (select ended_at is null and error_code is distinct from 'superseded_late_report' from public.pq_delivery_attempts where delivery_id = :'k' and attempt_no = 2)
  and (select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_unresolved_sender' and detail ->> 'delivery_id' = :'k' and detail ->> 'via' = 'late_report' and (detail ->> 'open_attempts')::int = 1),
  'K5 late success settles only its own attempt; the newer attempt stays open (its sender may be live; fencing is not stopping) and is audited as unresolved');
select pg_temp.check_mode((select lease_token is null from contentpilot_private.pq_leases where delivery_id = :'k'), 'K6 no live lease remains');
-- L. Cancel vs begin_send in both orders (N-16), audit -------------------------------------------------------------------------------------------
-- (the CP08 ALLOW test double is still installed here; J3 restores the DENY stub)
reset role; update contentpilot_private.pq_hub_settings set enabled = true where workspace_id = :'ws' and hub_id = :'hub';
select pg_temp.nd(93, 1) as l1 \gset
select pg_temp.only(:'l1');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_cancel(%L)', :'l1'), '42501', 'L0 the delivery worker is not a HUB manager: cancel refused');
select public.pq_claim_deliveries(:'ws', 6)::text as cl1 \gset
select (:'cl1'::jsonb -> 0 ->> 'delivery_id') as lid, (:'cl1'::jsonb -> 0 ->> 'lease_token') as ltk, (:'cl1'::jsonb -> 0 ->> 'fence') as lfn \gset
select pg_temp.check_mode(:'lid' = :'l1', 'L1 fixture delivery leased');
-- order A: cancel first => begin_send is stale (0 attempts, 0 calls)
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode((public.pq_cancel(:'l1', 'owner_stop') ->> 'result') = 'cancelled' and pg_temp.st(:'l1') = 'cancelled', 'L2 cancel from leased wins');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L,%L,%s)', :'l1', :'ltk', :'lfn'), 'CP710', 'L3 begin_send after cancel => stale_lease');
select pg_temp.check_mode(not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'l1'), 'L4 cancel won: no attempt exists (0 external calls)');
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode((public.pq_cancel(:'l1') ->> 'result') = 'too_late', 'L4b a cancelled delivery answers too_late (no second cancel)');
-- order B: begin_send first => cancel is too_late and changes nothing
reset role; select pg_temp.nd(94, 1) as l2 \gset
select pg_temp.only(:'l2');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_claim_deliveries(:'ws', 6)::text as cl2 \gset
select (:'cl2'::jsonb -> 0 ->> 'lease_token') as ltk2, (:'cl2'::jsonb -> 0 ->> 'fence') as lfn2 \gset
select pg_temp.check_mode((public.pq_begin_send(:'l2', :'ltk2', :'lfn2'::bigint) ->> 'result') = 'sending', 'L5 begin_send wins');
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode((public.pq_cancel(:'l2') ->> 'result') = 'too_late' and pg_temp.st(:'l2') = 'sending'
  and (select count(*) = 1 and bool_and(ended_at is null) from public.pq_delivery_attempts where delivery_id = :'l2'), 'L6 cancel after begin_send => too_late; still sending, attempt untouched');
-- unknown outcome is not cancellable by click either
select pg_temp.as_user(:'dw');
select public.pq_finish_delivery(:'l2', :'ltk2', :'lfn2'::bigint, 'unknown', null, 'timeout_after_write');
select pg_temp.as_user(:'mgr');
select pg_temp.check_mode((public.pq_cancel(:'l2') ->> 'result') = 'too_late' and pg_temp.st(:'l2') = 'outcome_unknown'
  and (select ended_at is null from public.pq_delivery_attempts where delivery_id = :'l2'), 'L7 outcome_unknown: cancel too_late, the open attempt (unknown evidence) is preserved');
reset role;
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_cancel' and detail ->> 'delivery_id' = :'l1' and detail ->> 'reason' = 'owner_stop'), 'L8 the cancel is audited once (no token/fence in detail)');
reset role;

-- M. Generation envelope: separate principal, CP06 owns settlement (state derived, never caller-supplied) ----------------------------------------
-- planned batches: plain valid INSERTs (same selection/story/platform, new chunk) -- no FK or trigger bypass; the CP06 status changes below are the only
-- synthetic step (a disposable-DB stand-in for CP06's own claim/settle RPCs, which are exercised by 99l/99u).
create function pg_temp.jst(j uuid) returns text language sql security definer as $$ select state from public.pq_generation_jobs where id = j $$;
create function pg_temp.jat(j uuid) returns integer language sql security definer as $$ select attempt_count from public.pq_generation_jobs where id = j $$;
create function pg_temp.jdl(j uuid) returns bigint language sql security definer as $$ select count(*) from public.pq_dead_letters where generation_job_id = j $$;
-- scoped to this fixture's :ws/:hub/:sel (never a global "oldest" row: the full suite holds other fixtures' batches); CP06's record_generation_result settled chunk 0 in 99u
select pg_temp.check_mode((select count(*) = 1 from public.cv_generation_batches where workspace_id = :'ws' and hub_id = :'hub' and selection_id = :'sel' and chunk = 0), 'M0a exactly one chunk-0 batch in this fixture scope');
select id as bset from public.cv_generation_batches where workspace_id = :'ws' and hub_id = :'hub' and selection_id = :'sel' and chunk = 0 \gset
select pg_temp.check_mode((select count(*) = 1 and bool_and(status = 'settled') from public.cv_batch_state where (workspace_id, hub_id, batch_id) = (:'ws', :'hub', :'bset')), 'M0b the scoped batch is settled in cv_batch_state');
-- a batch of another workspace/hub (if the full suite has one) for the foreign-scope check
select id as fbatch from public.cv_generation_batches where workspace_id <> :'ws' order by id limit 1 \gset
create function pg_temp.nb(c integer) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.cv_generation_batches (workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, chunk, reason, output_map, status)
    select workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, c, reason, output_map, 'planned' from public.cv_generation_batches where id = current_setting('c07v.bset')::uuid
    returning id into v;
  insert into public.cv_batch_state (batch_id, workspace_id, hub_id) select id, workspace_id, hub_id from public.cv_generation_batches where id = v;
  return v;
end $$;
select set_config('c07v.bset', :'bset', false);
select pg_temp.nb(11) as gb1, pg_temp.nb(12) as gb2, pg_temp.nb(13) as gb3 \gset
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_enqueue_generation(%L,%L,%L)', :'ws', :'hub', :'gb1'), '42501', 'M1 the delivery worker cannot schedule generation (separate principal)');
select pg_temp.as_user(:'gw');
select pg_temp.denied(format('select public.pq_enqueue_delivery(%L,%L,%L,1)', :'ws', :'hub', :'var2'), '42501', 'M1b the generation worker cannot enqueue deliveries');
select pg_temp.denied(format('select public.pq_enqueue_generation(%L,%L,%L)', :'ws', :'hub', :'bset'), 'CP711', 'M2 a batch CP06 already settled cannot be scheduled');
select pg_temp.denied(format('select public.pq_enqueue_generation(%L,%L,%L)', :'ws', :'hub', gen_random_uuid()), 'CP404', 'M2b an unknown batch id in scope: not found');
\if :{?fbatch}
select pg_temp.denied(format('select public.pq_enqueue_generation(%L,%L,%L)', :'ws', :'hub', :'fbatch'), 'CP404', 'M2c a batch of another workspace is invisible: not found (scoped lookup)');
\endif
select (public.pq_enqueue_generation(:'ws', :'hub', :'gb1') ->> 'result') as e1, (public.pq_enqueue_generation(:'ws', :'hub', :'gb1') ->> 'result') as e2 \gset
select pg_temp.check_mode(:'e1' = 'created' and :'e2' = 'existing', 'M3 enqueue is idempotent per batch');
select public.pq_enqueue_generation(:'ws', :'hub', :'gb2'), public.pq_enqueue_generation(:'ws', :'hub', :'gb3');
select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', false); select pg_temp.as_user(:'gw');
select pg_temp.denied(format('select public.pq_claim_generation(%L,5)', :'ws'), 'CP701', 'M4 Off: generation claim refused');
select pg_temp.denied(format('select public.pq_enqueue_generation(%L,%L,%L)', :'ws', :'hub', :'gb1'), 'CP701', 'M4b Off: generation enqueue refused');
select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_claim_generation(%L,5)', :'ws'), '42501', 'M5 the delivery worker cannot claim generation jobs');
select pg_temp.as_user(:'gw');
-- lease only gb1 (park the others an hour out)
reset role; update public.pq_generation_jobs set next_attempt_at = now() + interval '1 hour' where batch_id in (:'gb2', :'gb3');
-- N-18 mock: the model is an external, mocked collaborator. Only a worker that holds a RUNNING lease and has CP06's claim may "call" it, and it does so by inserting here.
reset role; create temp table mock_model_calls (batch_id uuid not null, at timestamptz not null default clock_timestamp());
set role authenticated; select pg_temp.as_user(:'gw');
select public.pq_claim_generation(:'ws', 5)::text as gc1 \gset
select (:'gc1'::jsonb -> 0 ->> 'job_id') as j1, (:'gc1'::jsonb -> 0 ->> 'lease_token') as t1, (:'gc1'::jsonb -> 0 ->> 'fence') as f1 \gset
select pg_temp.check_mode(jsonb_array_length(:'gc1'::jsonb) = 1 and (:'gc1'::jsonb -> 0 ->> 'batch_id') = :'gb1' and pg_temp.jst(:'j1') = 'leased', 'M6 one job leased');
select pg_temp.check_mode((public.pq_begin_generation(:'j1', :'t1', :'f1'::bigint) ->> 'attempt_no') = '1', 'M7 begin_generation: running, attempt 1');
select pg_temp.denied(format('select public.pq_finish_generation(%L,%L,%s)', :'j1', :'t1', :'f1'), 'CP711', 'M8 no caller-supplied success: the CP06 batch is still planned and no error was given => not_settled');
select pg_temp.denied(format('select public.pq_finish_generation(%L,%L,%s)', :'j1', gen_random_uuid(), :'f1'), 'CP710', 'M8b wrong token => stale_lease');
select pg_temp.check_mode((public.pq_finish_generation(:'j1', :'t1', :'f1'::bigint, 'worker_crash') ->> 'state') = 'failed_retryable', 'M9 CP06 never claimed the batch (planned) + infra error => failed_retryable');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_generation(:'ws', 5)) = 0, 'M10 backoff: not claimable immediately');
reset role; update public.pq_generation_jobs set next_attempt_at = now() - interval '1 second' where id = :'j1';
set role authenticated; select pg_temp.as_user(:'gw');
select public.pq_claim_generation(:'ws', 5)::text as gc2 \gset
select (:'gc2'::jsonb -> 0 ->> 'lease_token') as t2, (:'gc2'::jsonb -> 0 ->> 'fence') as f2 \gset
select pg_temp.check_mode((public.pq_begin_generation(:'j1', :'t2', :'f2'::bigint) ->> 'attempt_no') = '2' and (:'f2')::bigint > (:'f1')::bigint, 'M11 retry leased again: attempt 2, fence moved on');
select pg_temp.denied(format('select public.pq_begin_generation(%L,%L,%s)', :'j1', :'t1', :'f1'), 'CP710', 'M11b the old token is dead');
-- CP06 claims the batch (model call may now exist); the worker dies => the lease lapses while `running`
reset role; update public.cv_batch_state set status = 'reserved' where batch_id = :'gb1'; update public.cv_batch_state set status = 'sent', claim_token = gen_random_uuid(), claimed_at = now() where batch_id = :'gb1';
insert into mock_model_calls (batch_id) values (:'gb1'); -- the one and only model call of this batch (attempt 2, CP06 claimed it)
update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where generation_job_id = :'j1';
set role authenticated; select pg_temp.as_user(:'gw');
select pg_temp.check_mode((public.pq_expire_generation(:'ws') ->> 'outcome_unknown')::int = 1 and pg_temp.jst(:'j1') = 'outcome_unknown', 'M12 lapsed running lease => outcome_unknown (never queued)');
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_generation(:'ws', 5)) = 0 and pg_temp.jst(:'j1') = 'outcome_unknown', 'M13 an unknown job is never re-claimed (no blind LLM re-call)');
select pg_temp.denied(format('select public.pq_finish_generation(%L,%L,%s)', :'j1', :'t2', :'f2'), 'CP710', 'M14 the dead worker cannot settle it afterwards');
-- CP06 settles the batch later: only then does the job close, derived from CP06 (sweeper), not from any caller input
reset role; update public.cv_batch_state set status = 'settled' where batch_id = :'gb1';
set role authenticated; select pg_temp.as_user(:'gw');
select pg_temp.check_mode((public.pq_expire_generation(:'ws') ->> 'succeeded')::int = 1 and pg_temp.jst(:'j1') = 'succeeded', 'M15 CP06 settled => job succeeded via the sweeper');
-- N-18: after the lease lapsed while running (outcome_unknown), 12 more claim/expire sweeps issue 0 extra model calls (no blind re-call)
select count(*) as n18_sweeps from generate_series(1, 12) g, lateral (select public.pq_claim_generation(:'ws', 5)) c1, lateral (select public.pq_expire_generation(:'ws')) c2 \gset
reset role;
select pg_temp.check_mode((select count(*) from mock_model_calls) = 1 and (select count(*) from mock_model_calls where batch_id = :'gb1') = 1, 'M15b N-18 mock counter: exactly 1 model call for gb1 across running-expiry, 12 re-claim/expire sweeps and CP06 settlement (0 extra)');
set role authenticated; select pg_temp.as_user(:'gw');
-- a leased (not running) job that lapses goes back to queued: nothing ran
reset role; update public.pq_generation_jobs set next_attempt_at = now() - interval '1 second' where batch_id = :'gb2';
set role authenticated; select pg_temp.as_user(:'gw');
select public.pq_claim_generation(:'ws', 5)::text as gc3 \gset
select (:'gc3'::jsonb -> 0 ->> 'job_id') as j2 \gset
reset role; update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where generation_job_id = :'j2';
set role authenticated; select pg_temp.as_user(:'gw');
select pg_temp.check_mode((public.pq_expire_generation(:'ws') ->> 'requeued')::int = 1 and pg_temp.jst(:'j2') = 'queued' and pg_temp.jat(:'j2') = 0, 'M16 lapsed leased job => queued, no attempt consumed');
-- exhaustion: running + CP06 planned + infra errors until max_attempts => dead + DLQ
reset role; update public.pq_generation_jobs set max_attempts = 1, next_attempt_at = now() - interval '1 second' where id = :'j2';
set role authenticated; select pg_temp.as_user(:'gw');
select public.pq_claim_generation(:'ws', 5)::text as gc4 \gset
select (:'gc4'::jsonb -> 0 ->> 'lease_token') as t4, (:'gc4'::jsonb -> 0 ->> 'fence') as f4 \gset
select public.pq_begin_generation(:'j2', :'t4', :'f4'::bigint);
select pg_temp.check_mode((public.pq_finish_generation(:'j2', :'t4', :'f4'::bigint, 'worker_crash') ->> 'state') = 'dead'
  and pg_temp.jdl(:'j2') = 1, 'M17 attempts exhausted => dead + one DLQ row');
select pg_temp.check_mode(not exists (select 1 from pg_proc p where p.proname like 'pq\_%generation' and pg_get_function_arguments(p.oid) ~* 'outcome|status|state'), 'M18 no generation RPC takes an outcome/status from the caller');
reset role;
select pg_temp.check_mode((select count(*) from mock_model_calls) = 1, 'M19 N-18 mock counter after the whole lifecycle (retry, exhaustion, DLQ): still exactly 1 model call, none for the failed/exhausted attempts');
select pg_temp.check_mode(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','contentpilot_private') and p.proname like 'pq\_%' and regexp_replace(p.prosrc, '--[^\n]*', '', 'g') ~* '(pg_net|net\.http|http_(get|post|request)|dblink|openai|anthropic|llm)'), 'M20 N-18/N-1 no queue RPC or helper (code, comments stripped) contains a network, HTTP or model call');

-- S. Both settlement orders after a SYNTHETIC E/F requeue; unresolved sender evidence is preserved; exhausted attempts are not requeued -----------------
reset role;
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
select pg_temp.as_user(:'dw');
-- S1/S2: live success of the NEW attempt; the older unknown attempt stays open
select pg_temp.nd(160, 1) as s1 \gset
select pg_temp.drive(:'s1') as rs1 \gset
select split_part(:'rs1', ' ', 1) as ts1a, split_part(:'rs1', ' ', 2) as fs1a \gset
select pg_temp.settle(:'s1', :'ts1a', :'fs1a', 'unknown', null, 'http_timeout');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'s1', 'requeue') ->> 'result') = 'requeue', 'S1 synthetic E AND F requeue of an unknown delivery (attempt 1 still open)');
reset role; select pg_temp.as_user(:'dw');
select pg_temp.drive(:'s1') as rs1b \gset
select split_part(:'rs1b', ' ', 1) as ts1b, split_part(:'rs1b', ' ', 2) as fs1b \gset
select pg_temp.settle(:'s1', :'ts1b', :'fs1b', 'sent', 'post-s1');
select pg_temp.check_mode(pg_temp.st(:'s1') = 'sent' and (select count(*) = 1 and bool_and(attempt_no = 1) from public.pq_delivery_attempts where delivery_id = :'s1' and ended_at is null)
  and (select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_unresolved_sender' and detail ->> 'delivery_id' = :'s1' and detail ->> 'via' = 'live'),
  'S2 live success: the older unknown attempt stays OPEN and is audited as an unresolved sender (never implied "no outstanding sender")');
-- S3/S4: the OLD attempt's late success wins; the newer open attempt stays open
select pg_temp.nd(161, 1) as s2 \gset
select pg_temp.drive(:'s2') as rs2 \gset
select split_part(:'rs2', ' ', 1) as ts2a, split_part(:'rs2', ' ', 2) as fs2a \gset
select pg_temp.settle(:'s2', :'ts2a', :'fs2a', 'unknown', null, 'http_timeout');
set role authenticated; select pg_temp.as_user(:'owner');
select public.pq_reconcile_delivery(:'s2', 'requeue');
reset role; select pg_temp.as_user(:'dw');
select pg_temp.drive(:'s2') as rs2b \gset
select split_part(:'rs2b', ' ', 1) as ts2b, split_part(:'rs2b', ' ', 2) as fs2b \gset
select pg_temp.settle(:'s2', :'ts2a', :'fs2a', 'sent', 'post-s2') ->> 'result' as res_s3 \gset
select pg_temp.check_mode(:'res_s3' = 'late_report' and pg_temp.st(:'s2') = 'reconciled_sent'
  and (select count(*) = 1 and bool_and(attempt_no = 2) from public.pq_delivery_attempts where delivery_id = :'s2' and ended_at is null)
  and (select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_unresolved_sender' and detail ->> 'delivery_id' = :'s2' and detail ->> 'via' = 'late_report'),
  'S3 late success of the old attempt: the newer attempt stays open and is audited (fencing is not stopping the external send)');
select pg_temp.denied(format('select pg_temp.settle(%L,%L,%L,%L,%L)', :'s2', :'ts2b', :'fs2b', 'sent', 'post-s2b'), 'CP710', 'S4 the newer sender cannot settle afterwards (fence dropped), its evidence row is untouched');
-- S5: exhausted attempts are never requeued, even with E AND F
select pg_temp.nd(162, 1) as s3 \gset
update public.pq_deliveries set max_attempts = 1 where id = :'s3';
select pg_temp.drive(:'s3') as rs3 \gset
select split_part(:'rs3', ' ', 1) as ts3, split_part(:'rs3', ' ', 2) as fs3 \gset
select pg_temp.settle(:'s3', :'ts3', :'fs3', 'unknown', null, 'http_timeout');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.check_mode((public.pq_reconcile_delivery(:'s3', 'requeue') ->> 'reason') = 'attempts_exhausted' and pg_temp.st(:'s3') = 'outcome_unknown', 'S5 an exhausted delivery is refused even with E AND F (it would never be claimed)');
reset role;
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_reconcile_refused' and detail ->> 'delivery_id' = :'s3' and (detail ->> 'exhausted')::boolean), 'S5b the exhausted refusal is audited');
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
select pg_temp.check_mode(not contentpilot_private.pq_provider_absence_evidence(gen_random_uuid()) and not contentpilot_private.pq_provider_idempotency_enforced(gen_random_uuid()), 'S6 provider evidence stubs restored to fail-closed');

-- R. Rate buckets (N-RL) and fair scheduling (D-10) ------------------------------------------------------------------------------------------------
reset role;
create function pg_temp.bk(k text, key text, tok numeric, refill numeric) returns void language sql as $$
  update contentpilot_private.pq_rate_buckets set capacity = greatest(capacity, tok), tokens = tok, refill_per_sec = refill, updated_at = clock_timestamp()
  where workspace_id = current_setting('c07v.ws')::uuid and scope_kind = k and scope_key = key $$;
create function pg_temp.tok(k text, key text) returns numeric language sql as $$
  select tokens from contentpilot_private.pq_rate_buckets where workspace_id = current_setting('c07v.ws')::uuid and scope_kind = k and scope_key = key $$;
-- start from nothing in flight / queued (cancel is the product path; the owner stands in)
set role authenticated; select pg_temp.as_user(:'owner');
select count(public.pq_cancel(id, 'r_setup')) from public.pq_deliveries where workspace_id = :'ws' and state in ('queued', 'leased', 'held') \gset
reset role;
select pg_temp.as_user(:'dw');
-- R1 shortage: channel bucket below 1 token => nothing leased, no attempt consumed, no debit anywhere, delayed by the bucket's refill time
select pg_temp.bk('channel', :'ch1', 0.5, 0); select pg_temp.bk('bot', :'ch1', 5, 0); select pg_temp.bk('platform', 'telegram', 5, 0);
select pg_temp.nd(170, 1) as r1 \gset
select pg_temp.only(:'r1');
set role authenticated;
select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'R1 channel bucket short => nothing leased');
reset role;
select pg_temp.check_mode(pg_temp.st(:'r1') = 'queued' and (select attempt_count = 0 and next_attempt_at > now() + interval '3500 seconds' from public.pq_deliveries where id = :'r1'),
  'R1b shortage delays the row (refill 0 => the 1 h hard cap) and consumes no attempt');
select pg_temp.check_mode(pg_temp.tok('channel', :'ch1') = 0.5 and pg_temp.tok('bot', :'ch1') = 5 and pg_temp.tok('platform', 'telegram') = 5, 'R1c a refused row debits NO bucket');
select pg_temp.bk('channel', :'ch1', 0, 0.001);
update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id = :'r1';
set role authenticated; select public.pq_claim_deliveries(:'ws', 6); reset role;
select pg_temp.check_mode((select next_attempt_at between now() + interval '800 seconds' and now() + interval '1100 seconds' from public.pq_deliveries where id = :'r1'), 'R1d delay = time until a whole token exists (1/0.001 s)');
-- R2 exact debit of one token per bucket for a row that really gets leased
select pg_temp.bk('channel', :'ch1', 5, 0);
update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id = :'r1';
set role authenticated;
select jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) as r2n \gset
reset role;
select pg_temp.check_mode(:'r2n' = 1 and pg_temp.st(:'r1') = 'leased' and pg_temp.tok('channel', :'ch1') = 4 and pg_temp.tok('bot', :'ch1') = 4 and pg_temp.tok('platform', 'telegram') = 4,
  'R2 leasing debits exactly 1 token from channel, bot and platform');
-- R3 a row refused by ANOTHER bucket (channel 2 dry) debits none, not even the platform bucket the lease above already touched
select pg_temp.bk('channel', :'ch2', 0, 0); select pg_temp.bk('bot', :'ch2', 5, 0);
select pg_temp.nd(171, 2) as r3 \gset
select pg_temp.only(:'r3');
select pg_temp.tok('platform', 'telegram') as plat_before \gset
set role authenticated; select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'R3 channel-2 bucket dry => nothing leased'); reset role;
select pg_temp.check_mode(pg_temp.tok('platform', 'telegram') = :'plat_before'::numeric and pg_temp.tok('bot', :'ch2') = 5, 'R3b the dry row left the platform and bot buckets untouched (debit only for leased rows)');
-- R4 missing bucket => fail-closed
select pg_temp.bk('channel', :'ch2', 5, 0);
delete from contentpilot_private.pq_rate_buckets where workspace_id = :'ws' and scope_kind = 'bot' and scope_key = :'ch2';
update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id = :'r3';
set role authenticated; select pg_temp.check_mode(jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) = 0, 'R4 a missing bot bucket refuses the claim (fail-closed)'); reset role;
select pg_temp.check_mode(pg_temp.st(:'r3') = 'queued' and pg_temp.tok('channel', :'ch2') = 5 and (select attempt_count = 0 from public.pq_deliveries where id = :'r3'), 'R4b nothing debited, no attempt consumed');
-- enqueue provisions the three default buckets and never resets an existing one
select pg_temp.bk('channel', :'ch2', 1, 0);
-- R5 fairness: round-robin over channels. 6 old rows on ch1, 1 newer on ch2; ch1 already has one lease (ceiling 1) so only ch2 can lease
select pg_temp.bk('channel', :'ch2', 5, 0);
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) values (:'ws', 'bot', :'ch2', 5, 5, 0) on conflict do nothing;
select pg_temp.nd(e, 1) from generate_series(172, 177) e;
update public.pq_deliveries set next_attempt_at = now() - interval '30 seconds' where workspace_id = :'ws' and channel_id = :'ch1' and state = 'queued';
update public.pq_deliveries set next_attempt_at = now() - interval '1 second' where id = :'r3';
set role authenticated;
-- RPC result first: one statement would see the pre-call snapshot
select jsonb_array_length(public.pq_claim_deliveries(:'ws', 2)) as r5n \gset
reset role; -- the worker cannot read pq_* tables (RLS): the assertion reads as the superuser
select pg_temp.check_mode(:'r5n' >= 1 and pg_temp.st(:'r3') = 'leased',
  'R5 round-robin: 6 older rows of channel 1 do not starve the single row of channel 2 (candidate limit is 3x the batch)');
reset role;
select pg_temp.check_mode((select served_count >= 2 and last_served_at is not null from contentpilot_private.pq_fair_state where workspace_id = :'ws' and hub_id = :'hub'), 'R5b fair state records the serving of the HUB');
select pg_temp.bk('channel', :'ch1', 1000, 1000); select pg_temp.bk('bot', :'ch1', 1000, 1000); select pg_temp.bk('channel', :'ch2', 1000, 1000); select pg_temp.bk('bot', :'ch2', 1000, 1000); select pg_temp.bk('platform', 'telegram', 1000, 1000);
reset role;

-- R6 fair rank decides who is served, never UUID order (p_limit=1 < candidates; two channels, so both are leasable). Adversarial: the AGED row has the GREATER id.
set role authenticated; select pg_temp.as_user(:'owner');
select count(public.pq_cancel(id, 'r6_setup')) from public.pq_deliveries where workspace_id = :'ws' and state in ('queued', 'leased', 'held') \gset
reset role;
select pg_temp.as_user(:'dw');
select pg_temp.nd(180, 1) as r6a \gset
select pg_temp.nd(181, 2) as r6b \gset
select pg_temp.only(:'r6a'); select pg_temp.only(:'r6b');
select (case when :'r6a'::uuid > :'r6b'::uuid then :'r6a' else :'r6b' end) as r6hi, (case when :'r6a'::uuid > :'r6b'::uuid then :'r6b' else :'r6a' end) as r6lo \gset
update public.pq_deliveries set next_attempt_at = now() - interval '20 minutes' where id = :'r6hi';
update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id = :'r6lo';
set role authenticated;
select jsonb_array_length(public.pq_claim_deliveries(:'ws', 1)) as r6n \gset
reset role;
select pg_temp.check_mode(:'r6n' = 1 and pg_temp.st(:'r6hi') = 'leased' and pg_temp.st(:'r6lo') = 'queued', 'R6 p_limit=1: the aged row wins although its UUID is the greater one (rank, not id order)');

-- R7 shortlist starvation: 520 OLDER due rows of a channel that is at its in-flight ceiling (1) must not fill the 500-row shortlist and starve a younger row of another channel
reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select count(public.pq_cancel(id, 'r7_setup')) from public.pq_deliveries where workspace_id = :'ws' and state in ('queued', 'leased', 'held') \gset
reset role;
select pg_temp.as_user(:'dw');
select pg_temp.nd(190, 1) as r7lease \gset
select pg_temp.only(:'r7lease');
set role authenticated; select jsonb_array_length(public.pq_claim_deliveries(:'ws', 1)) as r7n0 \gset
reset role;
select pg_temp.check_mode(:'r7n0' = 1 and pg_temp.st(:'r7lease') = 'leased', 'R7 setup: channel 1 holds its one in-flight lease');
select pg_temp.nd(10000 + g, 1) from generate_series(1, 520) g;
select pg_temp.nd(199, 2) as r7y \gset
update public.pq_deliveries set next_attempt_at = now() - interval '2 minutes' where workspace_id = :'ws' and channel_id = :'ch1' and state = 'queued';
update public.pq_deliveries set next_attempt_at = now() - interval '1 second' where id = :'r7y';
set role authenticated; select jsonb_array_length(public.pq_claim_deliveries(:'ws', 1)) as r7n1 \gset
reset role;
select pg_temp.check_mode(:'r7n1' = 1 and pg_temp.st(:'r7y') = 'leased' and (select count(*) = 520 from public.pq_deliveries where workspace_id = :'ws' and channel_id = :'ch1' and state = 'queued'),
  'R7b 520 blocked older rows do not starve the younger channel-2 row (500-row shortlist excludes rows at the in-flight ceiling)');
select pg_temp.bk('channel', :'ch1', 1000, 1000);
set role authenticated; select pg_temp.as_user(:'owner');
select count(public.pq_cancel(id, 'r7_cleanup')) from public.pq_deliveries where workspace_id = :'ws' and state in ('queued', 'leased', 'held') \gset
reset role;

-- J. Wrap-up --------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries d join contentpilot_private.pq_leases l on l.delivery_id = d.id
  where d.state in ('sent', 'reconciled_sent', 'dead', 'outcome_unknown') and l.lease_token is not null), 'J1 no settled delivery keeps a live lease token');
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries d where d.attempt_count <> (select count(*) from public.pq_delivery_attempts a where a.delivery_id = d.id) and d.workspace_id = :'ws' and d.id in (:'a', :'b', :'c', :'g1', :'g2', :'g3', :'g4')),
  'J2 attempt_count equals the written attempts (one per begin_send)');
reset role;
do $$ begin execute current_setting('cp08.send_def'); end $$; -- restore the EXACT installed hook (not a re-written stub)
select pg_temp.check_mode((select md5(p.prosrc) = current_setting('cp08.send_md5') and coalesce(p.proacl::text, '') = current_setting('cp08.send_acl') from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'J3 CP08 hook restored: exact installed body + ACL');
select pg_temp.check_mode(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed', 'J3b restored hook still denies an unknown delivery');
\echo CP07 phase 2 RPC tests passed
