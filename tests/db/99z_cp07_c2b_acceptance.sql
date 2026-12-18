\set ON_ERROR_STOP on
-- CP07 Batch C.2b checkpoint 1 (fixture ns c7a, runs after 99y on committed data): N-9 cross-channel chaos, N-8 string scan, N-14 named FK RESTRICT,
-- P-3 delivery isolation with a full generation backlog, N-1 explicit mock send counter. Disposable database only; no network, no provider, no real credential.
-- The CP08 ALLOW hook below is a test double inside this disposable DB and is restored (DENY stub) at the end. Epochs 30001+ are unique to this file.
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

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set gw '00000000-0000-0000-0000-0000000c7a12'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
select story_id as story from public.cv_variants where id = :'var1' \gset
select snapshot_id as snap1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snap2 from public.cv_variant_revisions where variant_id = :'var2' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select selection_id as sel from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select set_config('c07z.ws', :'ws', false), set_config('c07z.hub', :'hub', false), set_config('c07z.story', :'story', false), set_config('c07z.asset', :'asset1', false),
  set_config('c07z.ch1', :'ch1', false), set_config('c07z.ch2', :'ch2', false), set_config('c07z.var1', :'var1', false), set_config('c07z.var2', :'var2', false),
  set_config('c07z.snap1', :'snap1', false), set_config('c07z.snap2', :'snap2', false);
select pg_temp.check_mode((select count(*) = 2 from public.cv_variants where id in (:'var1', :'var2') and active_revision = 1), 'fixture: both variants active at revision 1 (left so by 99y Z0)');

-- fixture helpers (same shape as 99v: a QUEUED delivery stands in for what CP08's release will one day produce)
create function pg_temp.nd(e integer, w integer) returns uuid security definer language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c07z.ws')::uuid, current_setting('c07z.hub')::uuid, current_setting('c07z.story')::uuid, current_setting('c07z.ch' || w)::uuid, 'telegram',
    current_setting('c07z.var' || w)::uuid, e, 1, current_setting('c07z.snap' || w)::uuid, current_setting('c07z.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to(current_setting('c07z.ws') || '|' || current_setting('c07z.hub') || '|' || current_setting('c07z.story') || '|' || current_setting('c07z.ch' || w) || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  return v_id;
end $$;
create function pg_temp.only(variadic ids uuid[]) returns void language sql as $$
  update public.pq_deliveries set next_attempt_at = case when id = any (ids) then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued' $$;
create function pg_temp.st(d uuid) returns text security definer language sql as $$ select state from public.pq_deliveries where id = d $$;
create function pg_temp.age(d uuid, iv interval) returns void language plpgsql as $$ -- disposable DB only: the guard trigger would stamp updated_at := now()
begin
  alter table public.pq_deliveries disable trigger pq_deliveries_guard;
  update public.pq_deliveries set updated_at = now() - iv, unknown_since = case when unknown_since is null then null else now() - iv end where id = d;
  alter table public.pq_deliveries enable trigger pq_deliveries_guard;
end $$;
create function pg_temp.expire_lease(d uuid) returns void language sql as $$
  update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = d $$;
-- every RPC result the mock worker sees is kept so the N-8 scan covers return values too
create temp table rets (j jsonb not null);
grant all on rets to public;
create temp table mock_sends (delivery_id uuid not null, at timestamptz not null default clock_timestamp());
grant all on mock_sends to public;
-- the mock publisher: the ONLY thing that "sends" in this file; it is called only after begin_send answered `sending`
create function pg_temp.mock_send(d uuid) returns void security definer language sql as $$ insert into mock_sends (delivery_id) values (d) $$;
create function pg_temp.sends(d uuid) returns bigint security definer language sql as $$ select count(*) from mock_sends where delivery_id = d $$;
create function pg_temp.drive(d uuid) returns text security definer language plpgsql as $$
declare cl jsonb; t text; f text;
begin
  perform pg_temp.only(d);
  cl := public.pq_claim_deliveries(current_setting('c07z.ws')::uuid, 6);
  insert into rets values (cl);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'drive: not claimed (%)', cl; end if;
  t := cl -> 0 ->> 'lease_token'; f := cl -> 0 ->> 'fence';
  insert into rets select public.pq_begin_send(d, t::uuid, f::bigint);
  return t || ' ' || f;
end $$;
create function pg_temp.settle(d uuid, tok text, fnc text, outcome text, ext text default null, code text default null) returns jsonb security definer language plpgsql as $$
declare r jsonb;
begin
  r := public.pq_finish_delivery(d, tok::uuid, fnc::bigint, outcome, ext, code);
  insert into rets values (r);
  return r;
end $$;
create function pg_temp.nclaim(d uuid) returns integer security definer language plpgsql as $$ -- due-claim attempt for d only; returns how many rows came back
declare cl jsonb;
begin
  perform pg_temp.only(d);
  cl := public.pq_claim_deliveries(current_setting('c07z.ws')::uuid, 6);
  insert into rets values (cl);
  return jsonb_array_length(cl);
end $$;

select set_config('cp08.send_def', pg_get_functiondef(p.oid), false), set_config('cp08.send_md5', md5(p.prosrc), false), set_config('cp08.send_acl', coalesce(p.proacl::text, ''), false) from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure;
create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as $$ select 'allow'::text $$;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;
-- 99y's fixture row s1 (epoch 510) was walked by direct valid edges to `sending` WITHOUT a lease, so it occupies channel 1's in-flight slot and no sweeper can settle it.
-- Take its own valid edge sending -> outcome_unknown (its attempt stays open: evidence kept) so the channel cap does not mask this file's checks. Disposable DB only.
select pg_temp.check_mode((select count(*) = 1 from public.pq_deliveries where workspace_id = :'ws' and state = 'sending' and repost_epoch = 510), 'fixture: exactly one lease-less sending row left by 99y (epoch 510)');
update public.pq_deliveries set state = 'outcome_unknown' where workspace_id = :'ws' and state = 'sending' and repost_epoch = 510;
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and state in ('leased', 'sending')), 'fixture: nothing is in flight in this workspace before the checks start');

-- Q. N-9: 401 => dead(credential_invalid), 4xx => no retry, a 5xx/401 on channel 1 changes nothing on channel 2 (cross-channel chaos, AC10) ------------------------
-- b1 is channel 2's job and is mid-send (sending, mock sent once) while channel 1 is hit with 401, 400 and 503
select pg_temp.as_user(:'dw');
set role authenticated;
select pg_temp.nd(30001, 2) as b1 \gset
select pg_temp.drive(:'b1') as rb1 \gset
select split_part(:'rb1', ' ', 1) as tb1, split_part(:'rb1', ' ', 2) as fb1 \gset
select pg_temp.mock_send(:'b1');
reset role;
create function pg_temp.snap(d uuid, c1 uuid, c2 uuid) returns text security definer language sql as $$
  select md5(coalesce((select to_jsonb(x)::text from public.pq_deliveries x where x.id = d), '') || '|'
    || coalesce((select string_agg(to_jsonb(a)::text, ',' order by a.attempt_no) from public.pq_delivery_attempts a where a.delivery_id = d), '') || '|'
    || coalesce((select to_jsonb(l)::text from contentpilot_private.pq_leases l where l.delivery_id = d), '') || '|'
    || coalesce((select string_agg(to_jsonb(s)::text, ',' order by s.id) from public.social_channels s where s.id in (c1, c2)), '')) $$;
select pg_temp.snap(:'b1', :'ch1', :'ch2') as s0 \gset
select pg_temp.check_mode(pg_temp.st(:'b1') = 'sending' and pg_temp.sends(:'b1') = 1, 'Q0 channel 2 job b1 is sending and the mock has sent it exactly once');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30002, 1) as a1 \gset
select pg_temp.drive(:'a1') as ra1 \gset
select split_part(:'ra1', ' ', 1) as ta1, split_part(:'ra1', ' ', 2) as fa1 \gset
select pg_temp.check_mode((pg_temp.settle(:'a1', :'ta1', :'fa1', 'credential_invalid') ->> 'state') = 'dead', 'Q1 401 on channel 1 => dead');
reset role;
select pg_temp.check_mode((select reason_code = 'credential_invalid' from public.pq_dead_letters where delivery_id = :'a1')
  and (select attempt_count = 1 and last_error_code = 'credential_invalid' from public.pq_deliveries where id = :'a1')
  and pg_temp.nclaim(:'a1') = 0 and pg_temp.st(:'a1') = 'dead', 'Q1b dead(credential_invalid) with one DLQ row, one attempt, never claimable again (no retry)');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30003, 1) as a2 \gset
select pg_temp.drive(:'a2') as ra2 \gset
select split_part(:'ra2', ' ', 1) as ta2, split_part(:'ra2', ' ', 2) as fa2 \gset
select pg_temp.check_mode((pg_temp.settle(:'a2', :'ta2', :'fa2', 'rejected', null, 'http_400') ->> 'state') = 'dead', 'Q2 a 4xx rejection on channel 1 => dead');
reset role;
select pg_temp.check_mode((select attempt_count = 1 and last_error_code = 'http_400' from public.pq_deliveries where id = :'a2') and pg_temp.nclaim(:'a2') = 0 and pg_temp.st(:'a2') = 'dead', 'Q2b the 4xx is never retried (one attempt, not claimable)');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30004, 1) as a3 \gset
select pg_temp.drive(:'a3') as ra3 \gset
select split_part(:'ra3', ' ', 1) as ta3, split_part(:'ra3', ' ', 2) as fa3 \gset
select pg_temp.check_mode((pg_temp.settle(:'a3', :'ta3', :'fa3', 'unknown', null, 'http_503') ->> 'state') = 'outcome_unknown', 'Q3 a 5xx on channel 1 after the request was written => outcome_unknown (no automatic retry)');
reset role;
select pg_temp.check_mode(pg_temp.nclaim(:'a3') = 0 and pg_temp.st(:'a3') = 'outcome_unknown', 'Q3b ... and it is not claimable');
select pg_temp.check_mode(pg_temp.snap(:'b1', :'ch1', :'ch2') = :'s0', 'Q4 channel 2 job b1 (row, attempts, lease) and both channel rows are byte-identical after the channel-1 401/4xx/5xx chaos');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.check_mode((pg_temp.settle(:'b1', :'tb1', :'fb1', 'sent', 'ext-c7z-b1') ->> 'state') = 'sent', 'Q5 channel 2 still completes normally with its own lease: sent');
reset role;
select pg_temp.check_mode(pg_temp.sends(:'b1') = 1 and pg_temp.sends(:'a1') = 0 and pg_temp.sends(:'a2') = 0 and pg_temp.sends(:'a3') = 0, 'Q6 mock send counts: b1 once, the failed channel-1 jobs never sent by the queue itself');

-- R. N-1 explicit mock counter: sender dies after `sending`; lease lapses; clock rewound by lease_sending + http_timeout + 24h => still outcome_unknown / needs_manual, 0 more sends
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30010, 1) as u1 \gset
select pg_temp.drive(:'u1') as ru1 \gset
select pg_temp.mock_send(:'u1');
reset role;
select pg_temp.check_mode(pg_temp.st(:'u1') = 'sending' and pg_temp.sends(:'u1') = 1, 'R0 u1 is sending and the mock sent it once, then the worker "crashes" (no finish)');
select pg_temp.expire_lease(:'u1');
-- mock worker loop: expire, claim, and send whatever begin_send lets through (the ALLOW hook would let a requeued row through)
create function pg_temp.worker_loop(d uuid, rounds integer) returns void security definer language plpgsql as $$
declare i integer; cl jsonb; r jsonb;
begin
  for i in 1..rounds loop
    insert into rets select public.pq_expire_leases(current_setting('c07z.ws')::uuid);
    perform pg_temp.only(d);
    cl := public.pq_claim_deliveries(current_setting('c07z.ws')::uuid, 6);
    insert into rets values (cl);
    for r in select * from jsonb_array_elements(cl) loop
      if (r ->> 'delivery_id')::uuid = d then
        insert into rets select public.pq_begin_send(d, (r ->> 'lease_token')::uuid, (r ->> 'fence')::bigint);
        perform pg_temp.mock_send(d);
      end if;
    end loop;
  end loop;
end $$;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.worker_loop(:'u1', 3);
reset role;
select pg_temp.check_mode(pg_temp.st(:'u1') = 'outcome_unknown' and pg_temp.sends(:'u1') = 1
  and (select attempt_count = 1 and (select count(*) = 1 and bool_and(ended_at is null) from public.pq_delivery_attempts where delivery_id = :'u1') from public.pq_deliveries where id = :'u1'),
  'R1 lapsed sending lease => outcome_unknown; three worker rounds later the mock still counted exactly 1 send, one open attempt, no requeue');
-- simulated clock: lease_sending (90 s) + http_timeout + 24 h (the DB clock cannot be rewound, so the row's own clock is moved back; disposable DB only)
select pg_temp.age(:'u1', interval '26 hours');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_sweep_needs_manual(:'ws');
select pg_temp.worker_loop(:'u1', 3);
reset role;
select pg_temp.check_mode(pg_temp.st(:'u1') = 'needs_manual' and pg_temp.sends(:'u1') = 1 and (select attempt_count = 1 and next_attempt_at is not null from public.pq_deliveries where id = :'u1')
  and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'u1'), 'R2 after +26 h: needs_manual, mock send count still 1, no new attempt, never queued');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.worker_loop(:'u1', 2);
reset role;
select pg_temp.check_mode(pg_temp.st(:'u1') = 'needs_manual' and pg_temp.sends(:'u1') = 1, 'R3 needs_manual does not leave by time or by worker activity: 0 requeue, 0 further sends');

-- P3. job generation and delivery are independent: a full generation backlog does not stop delivery, and a busy delivery lane does not stop generation ----------------
create function pg_temp.nb(c integer) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.cv_generation_batches (workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, chunk, reason, output_map, status)
    select workspace_id, hub_id, selection_id, story_id, platform, compat_key, attempt, c, reason, output_map, 'planned' from public.cv_generation_batches
     where workspace_id = current_setting('c07z.ws')::uuid and hub_id = current_setting('c07z.hub')::uuid and selection_id = current_setting('c07z.sel')::uuid and chunk = 0
    returning id into v;
  insert into public.cv_batch_state (batch_id, workspace_id, hub_id) select id, workspace_id, hub_id from public.cv_generation_batches where id = v;
  return v;
end $$;
select set_config('c07z.sel', :'sel', false);
select pg_temp.check_mode((select count(*) = 1 from public.cv_generation_batches where workspace_id = :'ws' and hub_id = :'hub' and selection_id = :'sel' and chunk = 0), 'P3-0 exactly one chunk-0 template batch in this fixture scope');
create temp table gen_batches (id uuid not null);
grant all on gen_batches to public;
insert into gen_batches select pg_temp.nb(c) from generate_series(101, 140) c;
create function pg_temp.gstat() returns text security definer language sql as $$
  select string_agg(state || '=' || n, ',' order by state) from (select state, count(*) n from public.pq_generation_jobs where batch_id in (select id from gen_batches) group by 1) x $$;
set role authenticated; select pg_temp.as_user(:'gw');
select count(*) filter (where (public.pq_enqueue_generation(:'ws', :'hub', id) ->> 'result') = 'created') as gen_created from gen_batches \gset
select jsonb_array_length(public.pq_claim_generation(:'ws', 6)) as gen_claimed \gset
reset role;
select pg_temp.check_mode(:'gen_created' = 40 and :'gen_claimed' = 6 and pg_temp.gstat() = 'leased=6,queued=34', 'P3-1 generation pool is saturated: 40 jobs enqueued, 6 leased (claim_batch), 34 waiting');
select pg_temp.gstat() as g0 \gset
select count(*) as dq0 from public.pq_deliveries where workspace_id = :'ws' \gset
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30020, 2) as p1 \gset
select pg_temp.drive(:'p1') as rp1 \gset
select split_part(:'rp1', ' ', 1) as tp1, split_part(:'rp1', ' ', 2) as fp1 \gset
select pg_temp.mock_send(:'p1');
select pg_temp.check_mode((pg_temp.settle(:'p1', :'tp1', :'fp1', 'sent', 'ext-c7z-p1') ->> 'state') = 'sent', 'P3-2 with the generation queue full, a delivery still goes claimed -> sending -> sent');
reset role;
select pg_temp.check_mode(pg_temp.gstat() = :'g0' and pg_temp.sends(:'p1') = 1, 'P3-3 the delivery lane did not touch any generation job (same state counts) and the mock sent once');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.nd(30021, 1) as p2 \gset
select pg_temp.drive(:'p2') as rp2 \gset
set role authenticated; select pg_temp.as_user(:'gw');
select jsonb_array_length(public.pq_claim_generation(:'ws', 6)) as gen_claimed2 \gset
reset role;
select pg_temp.check_mode(:'gen_claimed2' = 6 and pg_temp.st(:'p2') = 'sending', 'P3-4 with a delivery mid-send, generation still claims its next 6 jobs and the delivery stays sending');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.settle(:'p2', split_part(:'rp2', ' ', 1), split_part(:'rp2', ' ', 2), 'unknown', null, 'http_timeout');
reset role;

-- N14. FK RESTRICT on cv_variant_revisions, by name ----------------------------------------------------------------------------------------------------
select pg_temp.check_mode((select count(*) = 2 and bool_and(confdeltype = 'r' and confupdtype in ('a', 'r') and not condeferrable) from pg_constraint
  where contype = 'f' and confrelid = 'public.cv_variant_revisions'::regclass and conname in ('pq_deliveries_revision_fkey', 'pq_delivery_attempts_revision_fkey')),
  'N14-1 pq_deliveries_revision_fkey and pq_delivery_attempts_revision_fkey exist: ON DELETE RESTRICT, ON UPDATE NO ACTION (immediate, not deferrable)');
-- behaviour: remove every OTHER referencer and the immutability trigger inside a subtransaction (disposable DB), so only the CP07 FKs stand between the delete/update and success.
create function pg_temp.fk_probe(op text) returns text language plpgsql as $$
declare v uuid := current_setting('c07z.var1')::uuid; cname text;
begin
  begin
    set local session_replication_role = replica; -- skips FK and user triggers for the cleanup below only
    delete from public.cv_variant_revision_facts where variant_id = v and revision = 1;
    delete from public.cv_channel_outcomes where variant_id = v and revision = 1;
    delete from public.cv_variant_qc_results where variant_id = v and revision = 1;
    delete from public.cv_variant_asset_bindings where variant_id = v and revision = 1;
    delete from public.cv_differentiation_verdicts where variant_id = v and revision = 1;
    delete from public.cv_regression_warnings where variant_id = v and revision = 1;
    update public.cv_variants set active_revision = 2 where id = v; -- no FK check in replica mode; no row references revision 1 any more except the CP07 ones
    set local session_replication_role = origin;
    alter table public.cv_variant_revisions disable trigger cv_variant_revisions_immutable;
    if op = 'delete' then delete from public.cv_variant_revisions where variant_id = v and revision = 1;
    else update public.cv_variant_revisions set revision = 50 where variant_id = v and revision = 1; end if;
    raise exception 'probe: % succeeded', op using errcode = 'P0001';
  exception when foreign_key_violation or restrict_violation then
    get stacked diagnostics cname = constraint_name;
    return cname; -- the subtransaction (cleanup, trigger disable) is rolled back by the handler
  end;
end $$;
select pg_temp.check_mode(pg_temp.fk_probe('delete') in ('pq_deliveries_revision_fkey', 'pq_delivery_attempts_revision_fkey'), 'N14-2 deleting a revision still referenced by a delivery/attempt is stopped by the CP07 FK (RESTRICT), nothing else in the way');
select pg_temp.check_mode(pg_temp.fk_probe('update') in ('pq_deliveries_revision_fkey', 'pq_delivery_attempts_revision_fkey'), 'N14-3 renumbering such a revision is stopped by the CP07 FK as well');
select pg_temp.check_mode((select count(*) = 1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1)
  and (select active_revision = 1 from public.cv_variants where id = :'var1')
  and (select tgenabled = 'O' from pg_trigger where tgrelid = 'public.cv_variant_revisions'::regclass and tgname = 'cv_variant_revisions_immutable')
  and (select count(*) >= 1 from public.cv_channel_outcomes where variant_id = :'var1' and revision = 1), 'N14-4 the probes rolled back completely: revision 1, its outcomes, the active pointer and the immutability trigger are intact');

-- S. N-8 string scan with synthetic canaries over every CP07 row and every RPC result seen in this file ---------------------------------------------------------
-- canaries = this fixture's own synthetic channel credential envelopes and the variants' synthetic body text; a positive control proves the scanner can see a planted value
create temp table canaries (kind text not null, v text not null);
grant all on canaries to public;
insert into canaries select 'credential', ciphertext from public.channel_credentials where hub_id = :'hub' and ciphertext is not null;
insert into canaries select 'body', rendered_text from public.cv_variant_revisions where variant_id in (:'var1', :'var2') and char_length(rendered_text) >= 15;
create function pg_temp.leaks(c text) returns bigint security definer language sql as $$
  select count(*) from (
    select to_jsonb(t)::text s from public.pq_deliveries t
    union all select to_jsonb(t)::text from public.pq_delivery_attempts t
    union all select to_jsonb(t)::text from public.pq_dead_letters t
    union all select to_jsonb(t)::text from public.pq_generation_jobs t
    union all select to_jsonb(t)::text from contentpilot_private.pq_audit_log t
    union all select to_jsonb(t)::text from contentpilot_private.pq_leases t
    union all select to_jsonb(t)::text from contentpilot_private.pq_dedup_tombstones t
    union all select j::text from rets
  ) x where position(c in s) > 0 $$;
select pg_temp.check_mode((select count(*) filter (where kind = 'credential') >= 2 and count(*) filter (where kind = 'body') >= 2 from canaries), 'S0 canary set: >= 2 synthetic credential envelopes and >= 2 synthetic body texts');
select pg_temp.check_mode((select count(*) from rets) >= 20 and (select count(*) from public.pq_dead_letters where workspace_id = :'ws') >= 3, 'S1 the scan covers real traffic: >= 20 captured RPC results and DLQ rows from this workspace');
select pg_temp.check_mode(pg_temp.leaks((select idempotency_key from public.pq_deliveries where id = :'a1')) >= 1 and pg_temp.leaks((select lease_token::text from rets, lateral (select (rets.j -> 0 ->> 'lease_token') lease_token) q where lease_token is not null limit 1)) >= 1,
  'S2 positive control: a planted idempotency key and a known lease token ARE found by the scanner');
select pg_temp.check_mode((select count(*) = 0 from canaries c where pg_temp.leaks(c.v) > 0 and c.kind = 'credential'), 'S3 no credential envelope appears in any job, attempt, DLQ, generation job, audit, lease, tombstone row or RPC result');
select pg_temp.check_mode((select count(*) = 0 from canaries c where pg_temp.leaks(c.v) > 0 and c.kind = 'body'), 'S4 no variant body text appears in any job, attempt, DLQ, generation job, audit, lease, tombstone row or RPC result');

-- Z. restore the DENY hook (N-6 fail-closed) and leave no in-flight row of this file behind -------------------------------------------------------------------
do $$ begin execute current_setting('cp08.send_def'); end $$; -- restore the EXACT installed hook (not a re-written stub)
select pg_temp.check_mode((select md5(p.prosrc) = current_setting('cp08.send_md5') and coalesce(p.proacl::text, '') = current_setting('cp08.send_acl') from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'Z0 CP08 hook restored: exact installed body + ACL');
select pg_temp.check_mode(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed', 'Z0b restored hook still denies an unknown delivery');
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and state in ('leased', 'sending') and repost_epoch between 30001 and 30100), 'Z1 no leased/sending row of this file is left behind');
select 'CP07 C.2b checkpoint 1 tests passed' as result;
