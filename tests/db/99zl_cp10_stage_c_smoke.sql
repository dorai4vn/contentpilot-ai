\set ON_ERROR_STOP on
-- CP10 Stage C2: smoke of ONE Auto + ONE Semi delivery on the installed CP08 authorization (docs/architecture/CP10_DESIGN.md s10). Fresh namespace c10, built with real RPCs.
-- Runs in psql AUTOCOMMIT (no wrapping transaction, no ROLLBACK): the cp08_precall_check commit is real before the mock publisher is called.
-- MEASURED PATH = real RPCs only, as real identities (set role authenticated + request.jwt.claim.sub). ZERO DML on approval/attempt/lease/ledger rows, no session_replication_role,
-- no RLS disable, no hook stub, no service role, no provider, no network. The mock publisher is a pg_temp call counter bumped only after a committed 'allow'.
-- Setup-only DML is confined to the c10 namespace and listed in the PR (S0 shim users/memberships/worker registry, S1 cp06_generation_config, S2/S3 hub send switch + inert, S4 quota caps).
-- Leftover committed rows stay in the c10 namespace (workspace c1000000-...). Disposable database only.
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.denied(q text, st text, m text) returns void language plpgsql as $$
begin
  begin execute q; raise exception 'ASSERTION FAILED: % did not raise', m;
  exception when others then if sqlerrm like 'ASSERTION FAILED%' then raise; end if; if sqlstate <> st then raise exception 'ASSERTION FAILED: % raised % (%)', m, sqlstate, sqlerrm; end if; end;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
create function pg_temp.item(oid text, claim text, txt text, qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', txt, 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', 'pass', 'reason_code', null))))
$$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;
-- the mock publisher: a counter only (no network); callers bump it ONLY after a committed 'allow'
create temp table mock_calls (seq bigserial primary key, delivery_id uuid not null);
create function pg_temp.mock_publish(d uuid) returns void language sql as $$ insert into mock_calls (delivery_id) values (d) $$;
create function pg_temp.mock_n(d uuid) returns integer language sql as $$ select count(*)::integer from mock_calls where delivery_id = d $$;

\set ws 'c1000000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c1001'
\set mgr '00000000-0000-0000-0000-0000000c1002'
\set worker '00000000-0000-0000-0000-0000000c1011'
\set stranger '00000000-0000-0000-0000-0000000c1021'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'

-- S0 (setup DML, exactly as 99u/99v): shim users, workspace membership, delivery-worker registry; CP06 qc rule (idempotent, shared with CP07 fixtures)
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;
insert into auth.users (id, email) select u::uuid, 'c10-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'worker', 3), (:'stranger', 4)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP10 smoke WS', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'worker', 'member');
insert into contentpilot_private.pq_delivery_workers (workspace_id, user_id) values (:'ws', :'worker');

-- 1. two fresh HUBs (one project each), real RPC chain; A = Auto, B = Semi ----------------------------------------------------------------------------------
\set hn 'C10 Auto Hub'
\set hslug 'c10-auto'
\set tg '-1006100000001'
\set n '1'
\set mode 'auto'
\ir lib/cp10_chain.sql
select :'hub' as "hubA", :'proj' as "projA", :'ch' as "chA", :'var' as "varA", :'dest' as "destA" \gset
\set hn 'C10 Semi Hub'
\set hslug 'c10-semi'
\set tg '-1006100000002'
\set n '2'
\set mode 'semi'
\ir lib/cp10_chain.sql
select :'hub' as "hubB", :'proj' as "projB", :'ch' as "chB", :'var' as "varB", :'dest' as "destB" \gset

-- 2. cap readback (nothing is lifted; FN12 max 120 untouched) ------------------------------------------------------------------------------------------------
select pg_temp.ok((select count(*) = 2 and bool_and(daily_cap = 1) from contentpilot_private.cp08_quota_caps where hub_id in (:'hubA', :'hubB') and scope_kind = 'hub')
    and (select count(*) = 2 and bool_and(daily_cap = 1) from contentpilot_private.cp08_quota_caps where hub_id in (:'hubA', :'hubB') and scope_kind = 'platform' and platform = 'telegram'),
  'R1 caps readback: HUB cap = Telegram platform cap = 1 on both HUBs');
select pg_temp.ok((select count(*) = 2 and bool_and(daily_quota = 1) from contentpilot_private.sports_automation_modes where project_id in (:'projA', :'projB'))
    and (select mode from contentpilot_private.sports_automation_modes where project_id = :'projA') = 'auto'
    and (select mode from contentpilot_private.sports_automation_modes where project_id = :'projB') = 'semi',
  'R2 FN12 project daily = 1, project modes auto / semi read back');
select pg_temp.ok((select count(*) = 2 and bool_and(daily_quota = 1 and participates) from public.cp08_channel_automation where channel_id in (:'chA', :'chB'))
    and (select configured_mode from public.cp08_channel_automation where channel_id = :'chA') = 'auto'
    and (select configured_mode from public.cp08_channel_automation where channel_id = :'chB') = 'semi'
    and (select auto_persistent_opt_in from public.cp08_channel_automation where channel_id = :'chA'),
  'R3 channel daily_quota = 1, configured modes auto (opted in) / semi read back');
select pg_temp.ok((select enabled from public.social_channels where id = :'chA') and (select enabled from public.social_channels where id = :'chB'), 'R4 both channels enabled through the real route RPC');
select pg_temp.ok((select tgenabled = 'O' from pg_trigger where tgname = 'social_channels_enabled_guard' and tgrelid = 'public.social_channels'::regclass), 'R5 enabled-guard trigger untouched (tgenabled = O)');

-- 3. negative matrix on the real RPC surface (before the positive path; every refusal writes nothing) ------------------------------------------------------
reset role;
select version as "verB" from public.cp08_channel_automation where channel_id = :'chB' \gset
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.denied(format($q$select public.cp08_request_approval(%L, 1)$q$, :'varB'), '42501', 'N1 worker cannot request an approval');
select pg_temp.denied(format($q$select public.pq_enqueue_delivery(%L, %L, %L, 1)$q$, '00000000-0000-0000-0000-00000000dead', :'hubB', :'varB'), '42501', 'N2 enqueue with a mismatching workspace refused');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format($q$select public.pq_claim_deliveries(%L, 1)$q$, :'ws'), '42501', 'N3 a non-worker cannot claim');
select pg_temp.denied(format($q$select public.set_sports_automation_mode(%L, %L, %L, 'semi', 1)$q$, :'ws', :'projB', :'destB'), '42501', 'N4 stranger cannot change the project mode');
select pg_temp.as_user(:'worker');
select pg_temp.denied(format($q$select public.set_sports_automation_mode(%L, %L, %L, 'semi', 1)$q$, :'ws', :'projB', :'destB'), '42501', 'N5 a plain member cannot change the project mode');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, %s, '{"configured_mode":"auto"}')$q$, :'chB', :'verB'), '42501', 'N6 manager cannot enter Auto (Owner act, OD-1)');
select pg_temp.denied(format($q$select public.cp08_set_channel_automation(%L, %s, '{"daily_quota":121}')$q$, :'chB', :'verB'), '22023', 'N7 channel quota above the FN12 range refused');
select pg_temp.denied($q$select public.cp08_approve_bulk('[]'::jsonb)$q$, '22023', 'N8 bulk approve with 0 items refused (1..50)');
select pg_temp.denied(format($q$select public.cp08_approve_bulk((select jsonb_agg(jsonb_build_object('approval_id', gen_random_uuid())) from generate_series(1, 51)))$q$), '22023', 'N9 bulk approve with 51 items refused (1..50)');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format($q$select public.set_sports_automation_mode(%L, %L, %L, 'semi', 121)$q$, :'ws', :'projB', :'destB'), '22023', 'N10 project daily quota above 120 refused (FN12 maximum never lifted)');
select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'varB', 99) ->> 'reason' = 'revision_not_active' as n11 \gset
select pg_temp.ok(:'n11', 'N11 request_approval for a non-active revision => refused revision_not_active');
reset role;
select pg_temp.ok((select count(*) = 0 from public.cp08_approvals where workspace_id = :'ws'), 'N12 no approval row written by any refused call');

-- 4. AUTO positive path (measured): enqueue(worker) -> release(manager) -> claim -> begin_send -> committed precall -> mock -> finish -----------------------
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_enqueue_delivery(:'ws', :'hubA', :'varA', 1) as "enqA" \gset
reset role;
select pg_temp.ok(:'enqA'::jsonb ->> 'result' = 'created' and :'enqA'::jsonb ->> 'state' = 'held', 'A1 Auto enqueue => created/held (got ' || :'enqA' || ')');
select (:'enqA'::jsonb ->> 'delivery_id') as "dA" \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select public.pq_release(:'dA') as "relA" \gset
reset role;
select pg_temp.ok(:'relA'::jsonb ->> 'result' = 'queued', 'A2 Auto release => queued, no approval row (got ' || :'relA' || ')');
select pg_temp.ok((select count(*) = 0 from public.cp08_approvals where hub_id = :'hubA'), 'A3 Auto path created no approval row');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_claim_deliveries(:'ws', 6) as "clA" \gset
reset role;
select (:'clA'::jsonb -> 0 ->> 'delivery_id') as "clAd", (:'clA'::jsonb -> 0 ->> 'lease_token') as "tokA", (:'clA'::jsonb -> 0 ->> 'fence') as "fenA" \gset
select pg_temp.ok(:'clAd' = :'dA', 'A4 claim returned the Auto delivery (got ' || :'clA' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_begin_send(:'dA', :'tokA', :'fenA'::bigint) as "bsA" \gset
reset role;
select pg_temp.ok(:'bsA'::jsonb ->> 'result' = 'sending', 'A5 begin_send => sending (got ' || :'bsA' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select public.cp08_precall_check(:'dA', :'tokA', :'fenA'::bigint) as "pcA" \gset
reset role;
select pg_temp.ok(pg_temp.mock_n(:'dA') = 0, 'A6 mock not called before the precall result is acted on');
select (:'pcA' = 'allow') as "allowA" \gset
\if :allowA
  select pg_temp.mock_publish(:'dA');
\endif
select pg_temp.ok(:'allowA'::boolean and pg_temp.mock_n(:'dA') = 1, 'A7 committed precall allow (got ' || :'pcA' || ') => exactly 1 mock call');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_finish_delivery(:'dA', :'tokA', :'fenA'::bigint, 'sent', 'mock-c10-auto', null) as "finA" \gset
reset role;
select pg_temp.ok(:'finA'::jsonb ->> 'result' = 'settled' and :'finA'::jsonb ->> 'state' = 'sent', 'A8 finish(sent) => exactly {result: settled, state: sent} (pq_finish_delivery, 20261213100000_cp07_queue_rpcs.sql:346) (got ' || :'finA' || ')');
select pg_temp.ok((select state = 'sent' from public.pq_deliveries where id = :'dA'), 'A9 Auto delivery final state = sent');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubA' and scope_kind = 'hub' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'A10 HUB ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubA' and scope_kind = 'platform' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'A11 platform ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubA' and scope_kind = 'channel' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'A12 channel ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where project_id = :'projA' and scope_kind = 'fn12_project_day' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'A13 FN12 project-day ledger used=1 reserved=0');
-- negatives after the send: no duplicate, no resend
set role authenticated; select pg_temp.as_user(:'worker');
select jsonb_array_length(public.pq_claim_deliveries(:'ws', 6)) as "clAn" \gset
reset role;
-- delivery count as superuser so RLS cannot hide rows
select pg_temp.ok(:'clAn'::integer = 0 and (select count(*) = 0 from public.pq_deliveries where id = :'dA' and state in ('queued', 'held', 'leased')), 'A14 nothing left to claim: no duplicate send of the Auto delivery (superuser count)');
select pg_temp.ok(pg_temp.mock_n(:'dA') = 1, 'A15 exactly 1 mock call for the Auto delivery');
-- stale token/fence after finish: repeat finish is refused (state sent is not live; pq_finish_delivery:351 => stale_lease CP710), ledger unchanged
select concat_ws(',', count(*), sum(used), sum(reserved)) as "ldgA" from contentpilot_private.cp08_quota_ledger where hub_id = :'hubA' or project_id = :'projA' \gset
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.denied(format($q$select public.pq_finish_delivery(%L::uuid, %L::uuid, %s, 'sent', 'mock-c10-auto', null)$q$, :'dA', :'tokA', :'fenA'), 'CP710', 'A16 repeat finish with the same token/fence refused stale_lease CP710 (pq_finish_delivery:351)');
select pg_temp.denied(format($q$select public.pq_begin_send(%L::uuid, %L::uuid, %s)$q$, :'dA', :'tokA', :'fenA'), 'CP710', 'A17 begin_send with the stale fence/lease after finish refused CP710 (pq_begin_send phase5:362-364)');
select pg_temp.denied(format($q$select public.cp08_precall_check(%L::uuid, %L::uuid, %s)$q$, :'dA', :'tokA', :'fenA'), 'CP710', 'A18 precall_check with the stale fence/lease after finish refused CP710 (cp08_precall_check phase5:106)');
reset role;
select pg_temp.ok((select state = 'sent' from public.pq_deliveries where id = :'dA')
    and (select concat_ws(',', count(*), sum(used), sum(reserved)) from contentpilot_private.cp08_quota_ledger where hub_id = :'hubA' or project_id = :'projA') = :'ldgA'
    and pg_temp.mock_n(:'dA') = 1, 'A19 after the repeated calls: still sent, ledger unchanged (' || :'ldgA' || '), still exactly 1 mock call');

-- 5. SEMI positive path (measured): enqueue(worker) -> request/approve(manager) -> release -> claim -> begin_send -> committed precall -> mock -> finish -------
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_enqueue_delivery(:'ws', :'hubB', :'varB', 1) as "enqB" \gset
reset role;
select pg_temp.ok(:'enqB'::jsonb ->> 'result' = 'created' and :'enqB'::jsonb ->> 'state' = 'held', 'S-1 Semi enqueue => created/held (got ' || :'enqB' || ')');
select (:'enqB'::jsonb ->> 'delivery_id') as "dB" \gset
-- release before approval is refused and does not queue the delivery
set role authenticated; select pg_temp.as_user(:'mgr');
select public.pq_release(:'dB') as "relB0" \gset
reset role;
select pg_temp.ok(:'relB0'::jsonb ->> 'result' = 'refused' and (select state = 'held' from public.pq_deliveries where id = :'dB'), 'N13 Semi release without an approval => refused, stays held (got ' || :'relB0' || ')');
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'varB', 1) as "reqB" \gset
reset role;
select pg_temp.ok(:'reqB'::jsonb ->> 'result' = 'requested', 'S-2 request_approval => requested (got ' || :'reqB' || ')');
select (:'reqB'::jsonb ->> 'approval_id') as "apB", (:'reqB'::jsonb ->> 'snapshot_id') as "snB", (:'reqB'::jsonb ->> 'content_sha256') as "shB", (:'reqB'::jsonb ->> 'channel_id') as "chBr" \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_approve(:'apB', 1, :'chBr', :'snB', pg_temp.sha('wrong')) ->> 'reason' as bm \gset
select pg_temp.ok(:'bm' = 'binding_mismatch', 'N14 approve with a wrong content hash => refused binding_mismatch');
select public.cp08_approve(:'apB', 1, :'chBr', :'snB', :'shB') as "apprB" \gset
reset role;
select pg_temp.ok(:'apprB'::jsonb ->> 'result' = 'approved', 'S-3 exact-version approve => approved (got ' || :'apprB' || ')');
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_approve(:'apB', 1, :'chBr', :'snB', :'shB') ->> 'reason' as np \gset
reset role;
select pg_temp.ok(:'np' = 'not_pending', 'N15 second approve of the same approval => refused not_pending');
set role authenticated; select pg_temp.as_user(:'mgr');
select public.pq_release(:'dB') as "relB" \gset
reset role;
select pg_temp.ok(:'relB'::jsonb ->> 'result' = 'queued', 'S-4 Semi release => queued (got ' || :'relB' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_claim_deliveries(:'ws', 6) as "clB" \gset
reset role;
select (:'clB'::jsonb -> 0 ->> 'delivery_id') as "clBd", (:'clB'::jsonb -> 0 ->> 'lease_token') as "tokB", (:'clB'::jsonb -> 0 ->> 'fence') as "fenB" \gset
select pg_temp.ok(:'clBd' = :'dB', 'S-5 claim returned the Semi delivery (got ' || :'clB' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_begin_send(:'dB', :'tokB', :'fenB'::bigint) as "bsB" \gset
reset role;
select pg_temp.ok(:'bsB'::jsonb ->> 'result' = 'sending', 'S-6 begin_send => sending (got ' || :'bsB' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select public.cp08_precall_check(:'dB', :'tokB', :'fenB'::bigint) as "pcB" \gset
reset role;
select pg_temp.ok(pg_temp.mock_n(:'dB') = 0, 'S-7 mock not called before the precall result is acted on');
select (:'pcB' = 'allow') as "allowB" \gset
\if :allowB
  select pg_temp.mock_publish(:'dB');
\endif
select pg_temp.ok(:'allowB'::boolean and pg_temp.mock_n(:'dB') = 1, 'S-8 committed precall allow (got ' || :'pcB' || ') => exactly 1 mock call');
select pg_temp.ok((select status = 'consumed' and consumed_by_delivery = :'dB' from public.cp08_approvals where id = :'apB'), 'S-9 the exact-version approval was consumed by this delivery');
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_finish_delivery(:'dB', :'tokB', :'fenB'::bigint, 'sent', 'mock-c10-semi', null) as "finB" \gset
reset role;
select pg_temp.ok((select state = 'sent' from public.pq_deliveries where id = :'dB'), 'S-10 Semi delivery final state = sent (finish => ' || :'finB' || ')');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubB' and scope_kind = 'hub' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'S-11 HUB ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubB' and scope_kind = 'platform' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'S-12 platform ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where hub_id = :'hubB' and scope_kind = 'channel' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'S-13 channel ledger used=1 reserved=0');
select pg_temp.ok((select used = 1 and reserved = 0 from contentpilot_private.cp08_quota_ledger where project_id = :'projB' and scope_kind = 'fn12_project_day' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date), 'S-14 FN12 project-day ledger used=1 reserved=0');
-- consumed approval is never resurrected
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'varB', 1) ->> 'reason' as ac \gset
reset role;
select pg_temp.ok(:'ac' = 'already_consumed', 'N16 request_approval on the consumed binding => refused already_consumed');
select pg_temp.ok(pg_temp.mock_n(:'dB') = 1 and (select count(*) = 2 from mock_calls), 'S-15 exactly 1 mock call per positive mode (2 in total)');
-- same stale-call checks for the Semi delivery
select concat_ws(',', count(*), sum(used), sum(reserved)) as "ldgB" from contentpilot_private.cp08_quota_ledger where hub_id = :'hubB' or project_id = :'projB' \gset
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.denied(format($q$select public.pq_finish_delivery(%L::uuid, %L::uuid, %s, 'sent', 'mock-c10-semi', null)$q$, :'dB', :'tokB', :'fenB'), 'CP710', 'S-16 repeat finish with the same token/fence refused stale_lease CP710');
select pg_temp.denied(format($q$select public.pq_begin_send(%L::uuid, %L::uuid, %s)$q$, :'dB', :'tokB', :'fenB'), 'CP710', 'S-17 begin_send with the stale fence/lease after finish refused CP710');
select pg_temp.denied(format($q$select public.cp08_precall_check(%L::uuid, %L::uuid, %s)$q$, :'dB', :'tokB', :'fenB'), 'CP710', 'S-18 precall_check with the stale fence/lease after finish refused CP710');
reset role;
select pg_temp.ok((select state = 'sent' from public.pq_deliveries where id = :'dB')
    and (select concat_ws(',', count(*), sum(used), sum(reserved)) from contentpilot_private.cp08_quota_ledger where hub_id = :'hubB' or project_id = :'projB') = :'ldgB'
    and (select count(*) = 2 from mock_calls), 'S-19 after the repeated calls: still sent, ledger unchanged (' || :'ldgB' || '), still 2 mock calls in total');

-- 6. TEARDOWN through the real RPC (no DML): the Owner turns the Auto project Off so no persistent window stays open for the later GLOBAL counts (automation_modes.sh:60) ----
select pg_temp.ok((select count(*) >= 1 from contentpilot_private.sports_auto_publish_windows where workspace_id = :'ws' and project_id = :'projA' and persistent and ends_at = 'infinity'), 'T0 the c10 persistent Auto window exists before teardown (so T2 can fail)');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_automation_mode(:'ws', :'projA', :'destA', 'off', 1) as "offA" \gset
reset role;
select pg_temp.ok((select mode = 'off' from contentpilot_private.sports_automation_modes where project_id = :'projA'), 'T1 Auto project turned Off by the Owner through the real RPC');
select pg_temp.ok((select count(*) = 0 from contentpilot_private.sports_auto_publish_windows where workspace_id = :'ws' and persistent and ends_at > clock_timestamp()), 'T2 no open persistent Auto window remains in the c10 workspace');
select pg_temp.ok((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and state in ('held', 'queued', 'leased', 'sending')), 'T3 no open/queued c10 delivery remains');
