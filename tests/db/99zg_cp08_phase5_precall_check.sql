\set ON_ERROR_STOP on
-- CP08 phase 5 checkpoints A+B (INCOMPLETE): structural/ACL assertions + focused behavioural AO-1..AO-4/AO-6/AO-7 (precall + pq_abort_before_call). Fixture ns c7a on committed CP07 data (after 99zf).
-- Checkpoint C/D add G4.7 late success (state matrix, idempotency, newer attempt), retention, begin_send attempts_exhausted, AB-2 fail-closed, AB-6. Checkpoint E adds AO-5, AB-7/8/10, FQ-6/7 (limit noted).
-- Races (AO-6/AB-9/C-13/C-14) live in tests/db/concurrency/cp08_phase5_abort_late.sh; the dedicated rollback test is tests/db/rollback/cp08_phase5_rollback.sh. Not covered by this file: provider call counts (Phase 6 mock worker).
-- Disposable database only; ONE transaction ending in ROLLBACK.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.proconfig @> array['search_path=""'] and p.proconfig @> array['lock_timeout=3s']
                     and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
                   from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure), 'precall_check: VOLATILE definer, fixed search_path, lock_timeout, authenticated only');
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.prosrc ~ 'pg_advisory_xact_lock_shared' and p.prosrc ~ 'transaction_isolation'
                     and p.prosrc !~* '\m(insert|update|delete)\s' -- read-only: no write statements in the gate
                     and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
                   from pg_proc p where p.oid = 'contentpilot_private.cp08_precall_gate(uuid)'::regprocedure), 'precall_gate: private, VOLATILE, advisory SHARED, isolation check, no writes');
select pg_temp.ok((select p.prosrc !~* '\m(insert|update|delete)\s' from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure), 'precall_check: no write statements');
-- unauthenticated / unknown delivery: not allowed (42501), never allow
do $$ begin
  begin perform public.cp08_precall_check(gen_random_uuid(), gen_random_uuid(), 1); raise exception 'ASSERTION FAILED: expected 42501';
  exception when sqlstate '42501' then raise notice 'ok - unknown delivery => 42501'; end;
end $$;

-- B. structural: edges, identity re-check after the gate, fresh HUB status, abort shape ----------------------------------------------------------------
select pg_temp.ok(contentpilot_private.pq_delivery_edge_ok('sending', 'held') and contentpilot_private.pq_delivery_edge_ok('held', 'reconciled_sent')
    and not contentpilot_private.pq_delivery_edge_ok('held', 'sent') and not contentpilot_private.pq_delivery_edge_ok('held', 'outcome_unknown') and not contentpilot_private.pq_delivery_edge_ok('held', 'leased')
    and contentpilot_private.pq_delivery_edge_ok('sending', 'queued') and not contentpilot_private.pq_delivery_edge_ok('sent', 'held') and not contentpilot_private.pq_delivery_edge_ok('outcome_unknown', 'held'),
  'AO-7 edges: exactly sending->held and held->reconciled_sent added; sending->queued unchanged; nothing else leaves held');
select pg_temp.ok((select (length(p.prosrc) - length(replace(p.prosrc, 'cp08_precall_identity', ''))) / length('cp08_precall_identity') = 2 and p.prosrc ~ 'cp08_precall_gate\(p_delivery_id\)' from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure)
    and (select (length(p.prosrc) - length(replace(p.prosrc, 'from public.hubs h', ''))) / length('from public.hubs h') = 2 and p.prosrc ~ 'fresh at the eligibility stage' from pg_proc p where p.oid = 'contentpilot_private.cp08_precall_gate(uuid)'::regprocedure),
  'precall: identity verified BEFORE and AFTER the gate; gate re-reads HUB status at the eligibility stage');
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.proconfig @> array['search_path=""'] and p.proconfig @> array['lock_timeout=3s'] and p.prosrc ~ 'pg_advisory_xact_lock_shared' and p.prosrc ~ 'for update'
                     and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute')
                   from pg_proc p where p.oid = 'public.pq_abort_before_call(uuid,uuid,bigint,text)'::regprocedure), 'abort: VOLATILE definer, fixed search_path, finite lock_timeout, advisory SHARED, authenticated only');
select pg_temp.ok((select p.prosrc !~* 'service_role|http|net\.' and p.prosrc ~ 'transient_prelive' and p.prosrc ~ 'aborted_precall' and p.prosrc !~ 'queued' from pg_proc p where p.oid = 'public.pq_abort_before_call(uuid,uuid,bigint,text)'::regprocedure),
  'abort: transient_prelive/aborted_precall, never writes queued (no auto-requeue)');
-- DR-6: the abort allowlist is exactly the 11 precall codes, each also in the precall_check allowlist (as deny:<code>)
select pg_temp.ok((select (select count(*) from regexp_matches(substring(p.prosrc from 'array\[(.*?)\]'), '''[a-z0-9_]+''', 'g')) = 11 from pg_proc p where p.oid = 'public.pq_abort_before_call(uuid,uuid,bigint,text)'::regprocedure)
    and not exists (select 1 from (select (regexp_matches(substring(p.prosrc from 'array\[(.*?)\]'), '''([a-z0-9_]+)''', 'g'))[1] c from pg_proc p where p.oid = 'public.pq_abort_before_call(uuid,uuid,bigint,text)'::regprocedure) t
                     where (select p2.prosrc from pg_proc p2 where p2.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure) not like '%''deny:' || t.c || '''%'),
  'DR-6: abort allowlist = the 11 precall codes, all present in the precall_check allowlist');

-- C. behavioural fixture (disposable; same switches as 99zf) -----------------------------------------------------------------------------------------
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set worker '00000000-0000-0000-0000-0000000c7a11'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
-- active revision only: a superseded revision makes the hook return deny:internal (H1 variant_not_active); random-uuid order turned that into a flake
select d.id as dl from public.pq_deliveries d join public.cv_variants v on (v.workspace_id, v.hub_id, v.id) = (d.workspace_id, d.hub_id, d.variant_id) where d.hub_id = :'hub' and d.channel_id = :'ch1' and v.active_revision = d.revision order by d.id limit 1 \gset
select platform as dpl from public.pq_deliveries where id = :'dl' \gset
select set_config('cp08.dl', :'dl', false), set_config('c08p.ws', :'ws', false);
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', true) on conflict do nothing;
update contentpilot_private.cp08_hub_settings set send_enabled = true where hub_id = :'hub';
select set_config('request.jwt.claim.sub', :'owner', false); set role authenticated;
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx') as v0 \gset
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
update public.hubs set inert = false where id = :'hub';
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'semi', 5)
  on conflict (workspace_id, project_id) do update set mode = 'semi', daily_quota = 5, destination_id = excluded.destination_id;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 50 union all select :'ws'::uuid, :'hub'::uuid, 'platform', :'dpl', 50;
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota) values (:'ws', :'hub', :'ch1', true, 'semi', 3)
  on conflict (channel_id) do update set participates = true, configured_mode = 'semi', daily_quota = 3, version = public.cp08_channel_automation.version + 1;
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, r.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id = :'dl'
  returning id as appr \gset
update public.cp08_approvals set status = 'approved', approver_id = :'owner', revision_author_id = :'mgr', decided_at = now() where id = :'appr';
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
select :'ws', k.kind, k.key, 1000, 1000, 1000 from (values ('channel', :'ch1'), ('bot', :'ch1'), ('platform', :'dpl')) k (kind, key)
on conflict (workspace_id, scope_kind, scope_key) do update set tokens = 1000, capacity = 1000, refill_per_sec = 1000, updated_at = now();
create function pg_temp.used(kind text, day_off integer default 0) returns integer language sql as $$
  select coalesce(sum(used + reserved), 0)::integer from contentpilot_private.cp08_quota_ledger where scope_kind = kind and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date + day_off $$;
create function pg_temp.nd(e integer) returns uuid security definer language plpgsql as $$
declare v_id uuid; x public.pq_deliveries;
begin
  select * into x from public.pq_deliveries where id = current_setting('cp08.dl')::uuid;
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (x.workspace_id, x.hub_id, x.story_id, x.channel_id, x.platform, x.variant_id, e, x.revision, x.snapshot_id, x.asset_id, x.spec_key, x.credential_version,
    encode(sha256(convert_to(x.workspace_id::text || '|' || x.hub_id::text || '|' || x.story_id::text || '|' || x.channel_id::text || '|' || e::text, 'UTF8')), 'hex')) returning id into v_id;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  return v_id;
end $$;
create function pg_temp.claim(d uuid) returns text security definer language plpgsql as $$
declare cl jsonb;
begin
  update public.pq_deliveries set next_attempt_at = case when id = d then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
  cl := public.pq_claim_deliveries(current_setting('c08p.ws')::uuid, 6);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'claim: not claimed (%)', cl; end if;
  return (cl -> 0 ->> 'lease_token') || ' ' || (cl -> 0 ->> 'fence');
end $$;
-- a delivery in state sending with a real begin_send reservation (4 events, 1 unit/scope); cp08.cur / cp08.tok identify it; the session principal is the claiming worker
create function pg_temp.sendn(e integer) returns jsonb security definer language plpgsql as $$
declare d uuid := pg_temp.nd(e); t text := pg_temp.claim(d); r jsonb;
begin
  perform set_config('cp08.cur', d::text, false); perform set_config('cp08.tok', t, false);
  r := public.pq_begin_send(d, split_part(t, ' ', 1)::uuid, split_part(t, ' ', 2)::bigint);
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', false);
  return r;
end $$;
create function pg_temp.tk() returns uuid language sql as $$ select split_part(current_setting('cp08.tok'), ' ', 1)::uuid $$;
create function pg_temp.fc() returns bigint language sql as $$ select split_part(current_setting('cp08.tok'), ' ', 2)::bigint $$;
create function pg_temp.cur() returns uuid language sql as $$ select current_setting('cp08.cur')::uuid $$;
create function pg_temp.st() returns text language sql security definer as $$ select state || '/' || attempt_count || '/' || coalesce(held_reason, '-') from public.pq_deliveries where id = current_setting('cp08.cur')::uuid $$;
create function pg_temp.writes() returns text language sql security definer as $$
  select (select count(*) from contentpilot_private.pq_audit_log) || '/' || (select count(*) from contentpilot_private.cp08_audit_log) || '/' || (select count(*) from contentpilot_private.cp08_quota_events)
      || '/' || (select coalesce(sum(used), 0) from contentpilot_private.cp08_quota_ledger) || '/' || (select count(*) from public.pq_delivery_attempts where ended_at is not null) $$;
create function pg_temp.ev(k text) returns integer language sql security definer as $$ select count(*)::integer from contentpilot_private.cp08_quota_events where delivery_id = current_setting('cp08.cur')::uuid and kind = k $$;
-- run a statement expecting a specific SQLSTATE
create function pg_temp.denied(q text, st text, m text) returns void language plpgsql as $$
begin
  begin execute q; raise exception 'ASSERTION FAILED: % did not raise', m;
  exception when others then if sqlerrm like 'ASSERTION FAILED%' then raise; end if; if sqlstate <> st then raise exception 'ASSERTION FAILED: % raised % (%)', m, sqlstate, sqlerrm; end if; end;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.pc() returns text language sql as $$ select public.cp08_precall_check(pg_temp.cur(), pg_temp.tk(), pg_temp.fc()) $$;
create function pg_temp.ab(code text) returns jsonb language sql as $$ select public.pq_abort_before_call(pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), code) $$;

savepoint s_k;
select (pg_temp.sendn(95001) ->> 'result') as k0 \gset
select pg_temp.ok(:'k0' = 'sending' and pg_temp.st() = 'sending/1/-' and pg_temp.ev('reserved') = 4 and pg_temp.used('hub') = 1, 'fixture: real begin_send => sending, 1 attempt, 4 reserved events, 1 unit on the HUB scope');

-- D. precall (read-only), actual worker -------------------------------------------------------------------------------------------------------------
select pg_temp.writes() as w0 \gset
select pg_temp.ok(pg_temp.pc() = 'allow' and pg_temp.writes() = :'w0' and pg_temp.st() = 'sending/1/-', 'AO precall: current worker + token + fence + live lease + eligible => allow, ZERO writes');
select pg_temp.denied(format('select public.cp08_precall_check(%L, %L, %s)', pg_temp.cur(), gen_random_uuid(), pg_temp.fc()), 'CP710', 'precall: wrong token => stale_lease');
select pg_temp.denied(format('select public.cp08_precall_check(%L, %L, %s)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc() + 1), 'CP710', 'precall: wrong fence => stale_lease');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.cp08_precall_check(%L, %L, %s)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc()), '42501', 'precall: wrong principal (not a delivery worker) => not allowed');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.ok(pg_temp.writes() = :'w0', 'precall refusals: zero writes');
savepoint s_p;
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'channel' and scope_id = :'ch1';
select pg_temp.ok(pg_temp.pc() = 'deny:stopped_channel' and pg_temp.st() = 'sending/1/-', 'precall: channel stop => deny:stopped_channel (recoverable), delivery untouched');
rollback to s_p;
update contentpilot_private.cp08_hub_settings set send_enabled = false where hub_id = :'hub';
select pg_temp.ok(pg_temp.pc() = 'deny:cp08_off', 'precall: CP08 switch OFF => deny:cp08_off (the deliberate precall exception)');
rollback to s_p;
update public.hubs set status = 'archived', archived_at = now(), inert = true where id = :'hub';
select pg_temp.ok(pg_temp.pc() = 'deny:channel_ineligible', 'precall: HUB no longer active => deny:channel_ineligible (HUB status read at the eligibility stage)');
rollback to s_p;
update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = pg_temp.cur();
select pg_temp.denied(format('select public.cp08_precall_check(%L, %L, %s)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc()), 'CP710', 'precall: expired lease => stale_lease, never allow');
rollback to s_p;

-- E. abort refusals: zero writes ---------------------------------------------------------------------------------------------------------------------
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), gen_random_uuid(), pg_temp.fc(), 'mode_off'), 'CP710', 'abort: wrong token => stale_lease');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc() + 1, 'mode_off'), 'CP710', 'abort: wrong/old fence => stale_lease');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'quota_exhausted'), 'CP714', 'abort: recoverable-but-not-precall code quota_exhausted refused (CP714)');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'internal'), 'CP714', 'abort: hard code internal refused');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'allow'), 'CP714', 'abort: code allow refused');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, NULL)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc()), 'CP714', 'abort: NULL code refused');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), '42501', 'abort: wrong principal => not allowed');
select set_config('request.jwt.claim.sub', :'worker', false);
update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = pg_temp.cur();
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP710', 'abort: expired lease => stale_lease');
rollback to s_p;
select pg_temp.ok(pg_temp.writes() = :'w0' and pg_temp.st() = 'sending/1/-' and pg_temp.ev('released_precall') = 0 and pg_temp.used('hub') = 1, 'abort refusals: 0 writes, still sending, quota untouched');
savepoint s_q;
update public.pq_delivery_attempts set ended_at = clock_timestamp(), outcome = 'unknown' where delivery_id = pg_temp.cur();
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP710', 'AO-3: attempt already closed => abort refused');
rollback to s_q;

-- F. AO-1: abort effects ----------------------------------------------------------------------------------------------------------------------------
select l.fence as f0 from contentpilot_private.pq_leases l where l.delivery_id = pg_temp.cur() \gset
select (pg_temp.ab('mode_off') ->> 'result') as a1 \gset
select pg_temp.ok(:'a1' = 'aborted' and pg_temp.st() = 'held/1/mode_off', 'AO-1: abort => state held(mode_off), attempt_count kept (1)');
select pg_temp.ok((select a.outcome = 'transient_prelive' and a.error_code = 'aborted_precall' and a.ended_at is not null and a.external_post_id is null from public.pq_delivery_attempts a where (a.delivery_id, a.attempt_no) = (pg_temp.cur(), 1))
    and (select count(*) = 1 from contentpilot_private.pq_attempt_fences f where f.delivery_id = pg_temp.cur() and f.attempt_no = 1 and f.fence = :f0)
    and (select l.lease_token is null and l.worker_id is null and l.fence = :f0 + 1 from contentpilot_private.pq_leases l where l.delivery_id = pg_temp.cur()),
  'AO-1: attempt closed transient_prelive/aborted_precall; fence row kept; lease dropped, fence+1');
select pg_temp.ok(pg_temp.ev('reserved') = 4 and pg_temp.ev('released_precall') = 4 and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0 and pg_temp.used('platform') = 0 and pg_temp.used('fn12_project_day') = 0,
  'AO-1: exactly the 4 reserved units released (4 released_precall events), ledgers back to 0');
select pg_temp.ok(exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_aborted_precall' and detail ->> 'delivery_id' = pg_temp.cur()::text and detail ->> 'code' = 'mode_off' and (detail ->> 'attempt_no')::int = 1)
    and (select count(*) = 1 and bool_and(contentpilot_private.cp08_detail_ok(detail)) from contentpilot_private.cp08_audit_log where action = 'quota_released' and hub_id = :'hub'),
  'AO-1: audit pq_aborted_precall + quota_released (enum-only detail)');
select pg_temp.ok((select status = 'consumed' from public.cp08_approvals where id = :'appr'), 'AO-4: approval consumed by begin_send is NOT refunded');
select pg_temp.writes() as w1 \gset
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP710', 'repeated abort => stale_lease (lease already dropped)');
select pg_temp.ok(pg_temp.writes() = :'w1' and pg_temp.ev('released_precall') = 4 and pg_temp.used('hub') = 0, 'repeated abort: no second release, no underflow, zero writes');
select pg_temp.denied(format('select public.cp08_precall_check(%L, %L, %s)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc()), 'CP710', 'precall after abort => stale_lease');
select pg_temp.ok(pg_temp.st() = 'held/1/mode_off', 'AO-4: delivery stays held (no automatic requeue)');
rollback to s_k;

-- G. quota release goes to the ORIGINAL scope/day of the reserved events, not "today" -------------------------------------------------------------
savepoint s_g;
select (pg_temp.sendn(95002) ->> 'result') as g0 \gset
set session_replication_role = replica; -- fixture-only: events/ledger identity is immutable by trigger; simulate a reservation made on the previous Dubai day
update contentpilot_private.cp08_quota_ledger set dubai_day = dubai_day - 1 where used > 0 and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date;
update contentpilot_private.cp08_quota_events set dubai_day = dubai_day - 1 where delivery_id = pg_temp.cur() and kind = 'reserved';
set session_replication_role = origin;
select pg_temp.ok(pg_temp.used('hub', -1) = 1 and pg_temp.used('hub') = 0, 'midnight fixture: reservation sits on yesterday, today has no units');
select (pg_temp.ab('stopped_hub') ->> 'released')::int as g1 \gset
select pg_temp.ok(:g1 = 4 and pg_temp.used('hub', -1) = 0 and pg_temp.used('channel', -1) = 0 and pg_temp.used('platform', -1) = 0 and pg_temp.used('fn12_project_day', -1) = 0
    and not exists (select 1 from contentpilot_private.cp08_quota_ledger where dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date and scope_ref in (select scope_ref from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur())),
  'AO-1: release lands on the ORIGINAL (previous) day/scope; no ledger row is created for today');
rollback to s_g;

-- H. all-or-nothing underflow --------------------------------------------------------------------------------------------------------------------------
savepoint s_h;
select (pg_temp.sendn(95003) ->> 'result') as h0 \gset
update contentpilot_private.cp08_quota_ledger set used = 0 where scope_kind = 'hub' and used > 0; -- fixture-only corruption: the HUB unit is already gone
do $$ begin perform pg_temp.ab('mode_off'); raise exception 'ASSERTION FAILED: abort survived an underflow';
exception when sqlstate 'CP714' then if sqlerrm <> 'abort_quota_underflow' then raise; end if; end $$;
select pg_temp.ok(pg_temp.st() = 'sending/1/-' and pg_temp.ev('released_precall') = 0 and pg_temp.used('channel') = 1 and pg_temp.used('fn12_project_day') = 1 and pg_temp.used('platform') = 1
    and (select ended_at is null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 1)) and (select lease_token is not null from contentpilot_private.pq_leases where delivery_id = pg_temp.cur()),
  'underflow: abort raised and rolled back as ONE unit (no partial release, attempt open, lease kept => sweeper settles outcome_unknown)');
rollback to s_h;

-- I. attempts exhaustion: the aborted attempt still counts; release is refused; only cancel leaves held --------------------------------------------------
savepoint s_i;
select (pg_temp.sendn(95004) ->> 'result') as i0 \gset
update public.pq_deliveries set max_attempts = 1 where id = pg_temp.cur();
select (pg_temp.ab('not_scheduled') ->> 'attempts_exhausted')::boolean as i1 \gset
select pg_temp.ok(:'i1' and pg_temp.st() = 'held/1/not_scheduled', 'AO-6 abort at the last attempt: held, attempt_count 1 >= max_attempts 1, reported attempts_exhausted');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.pq_release(%L)', pg_temp.cur()), 'CP714', 'AO-6 pq_release refuses attempts_exhausted (hard)');
update public.pq_deliveries set state = 'cancelled', completed_at = now(), held_reason = null where id = pg_temp.cur();
select pg_temp.ok(pg_temp.st() = 'cancelled/1/-', 'AO-6 held -> cancelled remains the only exit');
rollback to s_i;
rollback to s_k;

-- J. checkpoint C: G4.7 late success of an aborted attempt (actual pq_finish_delivery) --------------------------------------------------------------
create function pg_temp.late(ext text, outcome text default 'sent') returns jsonb language sql as $$
  select public.pq_finish_delivery(pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), outcome, case when outcome = 'sent' then ext end, case when outcome = 'sent' then null else 'x_fail' end) $$;
create function pg_temp.evn() returns integer language sql security definer as $$ select count(*)::integer from public.cp08_abort_late_evidence where delivery_id = current_setting('cp08.cur')::uuid $$;
savepoint s_j;
select (pg_temp.sendn(95010) ->> 'result') as j0 \gset
select (pg_temp.ab('mode_off') ->> 'result') as j1 \gset
select pg_temp.ok(:'j1' = 'aborted' and pg_temp.used('hub') = 0 and pg_temp.ev('released_precall') = 4, 'AB fixture: aborted at held, 4 units released');
select pg_temp.writes() as jw0 \gset
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, %s, %L, %L)', pg_temp.cur(), gen_random_uuid(), pg_temp.fc(), 'sent', 'ext_j'), 'CP710', 'AB: wrong token => stale_lease');
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, %s, %L, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc() + 5, 'sent', 'ext_j'), 'CP710', 'AB: wrong fence => stale_lease');
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, %s, %L, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'sent', 'bad id!'), '22023', 'AB: invalid external id => Invalid request (before any write)');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, %s, %L, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'sent', 'ext_j'), '42501', 'AB: wrong principal => not allowed');
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.ok((pg_temp.late(null, 'connect_failed') ->> 'result') = 'late_failure_ignored' and pg_temp.writes() = :'jw0' and pg_temp.evn() = 0 and pg_temp.st() = 'held/1/mode_off',
  'AB: late FAILURE of an aborted attempt => late_failure_ignored, 0 writes');
select pg_temp.ok(pg_temp.writes() = :'jw0' and pg_temp.evn() = 0, 'AB refusals: 0 writes, no evidence');
select (pg_temp.late('ext_j') ->> 'incident_kind') as j2 \gset
select pg_temp.ok(:'j2' = 'late_success_unsent' and pg_temp.st() = 'reconciled_sent/1/-' and pg_temp.evn() = 1, 'AB-1 held: held->reconciled_sent, evidence + late_success_unsent');
select pg_temp.ok((select e.state_at_report = 'held' and e.external_post_id = 'ext_j' and e.attempt_no = 1 and e.dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date from public.cp08_abort_late_evidence e where e.delivery_id = pg_temp.cur())
    and (select a.outcome = 'transient_prelive' and a.error_code = 'aborted_precall' from public.pq_delivery_attempts a where (a.delivery_id, a.attempt_no) = (pg_temp.cur(), 1))
    and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_late_success_after_abort' and detail ->> 'delivery_id' = pg_temp.cur()::text and detail ->> 'incident_kind' = 'late_success_unsent'),
  'AB: evidence immutable shape; the aborted attempt row is untouched; audit written');
select pg_temp.ok(pg_temp.ev('reinstated_late_success') = 4 and pg_temp.used('hub') = 1 and pg_temp.used('channel') = 1 and pg_temp.used('platform') = 1 and pg_temp.used('fn12_project_day') = 1,
  'AB reinstate: exactly the 4 released units re-added on the original scope/day');
select pg_temp.writes() as jw1 \gset
select pg_temp.ok((pg_temp.late('ext_j') ->> 'result') = 'already_recorded' and pg_temp.writes() = :'jw1' and pg_temp.ev('reinstated_late_success') = 4 and pg_temp.used('hub') = 1 and pg_temp.evn() = 1,
  'AB idempotent: repeated late success => already_recorded, no second evidence/reinstate/audit');
do $$ begin begin update public.cp08_abort_late_evidence set external_post_id = 'x'; raise exception 'ASSERTION FAILED: evidence mutable'; exception when others then if sqlerrm like 'ASSERTION FAILED%' then raise; end if; end; raise notice 'ok - AB evidence immutable'; end $$;
-- retention: evidence/quota events keep a delivery that would otherwise be due
set session_replication_role = replica; update public.pq_deliveries set completed_at = now() - interval '100 days' where id = pg_temp.cur(); set session_replication_role = origin;
select pg_temp.ok(not contentpilot_private.pq_retention_due(pg_temp.cur()), 'retention: a delivery with late-success evidence / quota events is never due');
set session_replication_role = replica;
delete from public.cp08_abort_late_evidence where delivery_id = pg_temp.cur(); delete from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur();
set session_replication_role = origin;
select pg_temp.ok(contentpilot_private.pq_retention_due(pg_temp.cur()), 'retention control: same delivery without evidence/events is due (the guard is what held it)');
rollback to s_j;

-- state matrix (G4.7), table-driven: report after abort, delivery forced into each state (fixture-only, triggers off for the forcing UPDATE only)
savepoint s_m;
select (pg_temp.sendn(95020) ->> 'result') as m0 \gset
select (pg_temp.ab('not_scheduled') ->> 'result') as m1 \gset
do $$
declare r record; v jsonb; d uuid := pg_temp.cur(); f0 bigint;
begin
  for r in select * from (values ('queued', 'late_success_unsent', 'reconciled_sent'), ('leased', 'late_success_unsent', 'reconciled_sent'), ('sending', 'possible_duplicate_inflight', 'reconciled_sent'),
      ('sent', 'duplicate_after_sent', 'sent'), ('reconciled_sent', 'duplicate_after_settled', 'reconciled_sent'), ('dead', 'late_success_after_dead', 'reconciled_sent'),
      ('cancelled', 'late_success_after_cancel', 'cancelled'), ('outcome_unknown', 'possible_duplicate_unknown', 'reconciled_sent'), ('needs_manual', 'possible_duplicate_unknown', 'reconciled_sent')) t (st, kind, nst) loop
    begin
      perform set_config('session_replication_role', 'replica', true);
      update public.pq_deliveries set state = r.st, held_reason = null, completed_at = case when r.st in ('sent', 'reconciled_sent', 'cancelled') then now() end,
             external_post_id = case when r.st in ('sent', 'reconciled_sent') then 'prev_ext' end where id = d;
      perform set_config('session_replication_role', 'origin', true);
      select fence into f0 from contentpilot_private.pq_leases where delivery_id = d;
      v := pg_temp.late('ext_m');
      if v ->> 'incident_kind' is distinct from r.kind or (select state from public.pq_deliveries where id = d) is distinct from r.nst
         or (select incident_kind || state_at_report from public.cp08_abort_late_evidence where delivery_id = d) is distinct from r.kind || r.st
         or (select count(*) from contentpilot_private.cp08_quota_events where delivery_id = d and kind = 'reinstated_late_success') <> 4
         or (select fence from contentpilot_private.pq_leases where delivery_id = d) is distinct from (case when r.st = 'leased' then f0 + 1 else f0 end) then
        raise exception 'ASSERTION FAILED: G4.7 matrix row % got % / %', r.st, v, (select state from public.pq_deliveries where id = d);
      end if;
      raise exception 'iter_rollback';
    exception when others then if sqlerrm <> 'iter_rollback' then raise; end if;
    end;
    raise notice 'ok - G4.7 matrix: % => % / %', r.st, r.kind, r.nst;
  end loop;
end $$;
rollback to s_m;

-- AB-5: a NEWER attempt M (open, sending) is never touched by N's late success; M's own success after the settle is evidence-only
savepoint s_n;
select (pg_temp.sendn(95030) ->> 'result') as n0 \gset
select (pg_temp.ab('stopped_hub') ->> 'result') as n1 \gset
select gen_random_uuid() as tokm \gset
set session_replication_role = replica;
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) select workspace_id, hub_id, id, 2, variant_id, revision from public.pq_deliveries where id = pg_temp.cur();
insert into contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash, worker_id) values (pg_temp.cur(), 2, 777, encode(sha256(convert_to(:'tokm', 'UTF8')), 'hex'), :'worker');
update public.pq_deliveries set state = 'sending', attempt_count = 2, held_reason = null where id = pg_temp.cur();
set session_replication_role = origin;
select pg_temp.used('hub') as nh0 \gset
select (pg_temp.late('ext_n') ->> 'incident_kind') as n2 \gset
select pg_temp.ok(:'n2' = 'possible_duplicate_inflight' and pg_temp.st() = 'reconciled_sent/2/-'
    and (select ended_at is null and outcome = 'unknown' from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 2))
    and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_unresolved_sender' and detail ->> 'delivery_id' = pg_temp.cur()::text),
  'AB-5 sending: N late success settles reconciled_sent, M stays OPEN, unresolved-sender audit');
select pg_temp.ok(pg_temp.used('hub') = :nh0 + 1 and (select count(*) from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur() and attempt_no = 2) = 0, 'AB-5: only attempt N units reinstated; nothing for M');
select pg_temp.writes() as nw0 \gset
select pg_temp.ok((public.pq_finish_delivery(pg_temp.cur(), :'tokm', 777, 'connect_failed', null, 'x_fail') ->> 'result') = 'late_failure_ignored' and pg_temp.writes() = :'nw0'
    and (select ended_at is null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 2)), 'AB-5b: M failure after settle => ignored, M stays open, 0 writes');
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, 777, %L, %L)', pg_temp.cur(), gen_random_uuid(), 'sent', 'ext_x'), 'CP710', 'AB-5b: wrong token for M => stale_lease');
select (public.pq_finish_delivery(pg_temp.cur(), :'tokm', 777, 'sent', 'ext_m') ->> 'result') as n3 \gset
select pg_temp.ok(:'n3' = 'late_report_evidence' and pg_temp.st() = 'reconciled_sent/2/-'
    and (select outcome = 'late_report' and ended_at is not null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 2))
    and (select incident_kind = 'newer_attempt_success_after_settle' from public.cp08_abort_late_evidence where (delivery_id, attempt_no) = (pg_temp.cur(), 2))
    and pg_temp.used('hub') = :nh0 + 1 and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_possible_duplicate_send' and detail ->> 'delivery_id' = pg_temp.cur()::text),
  'AB-5b: M success after reconciled_sent => evidence-only (attempt closed late_report, incident, no state/quota change)');
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, 777, %L, %L)', pg_temp.cur(), :'tokm', 'sent', 'ext_m'), 'CP710', 'AB-5b: repeated M report => stale_lease (attempt closed), no second evidence');
rollback to s_n;

-- G4.7(b) negative: a plain CP07 late settle (reconciled_sent, open attempt, NO abort evidence) keeps CP710 and writes nothing
savepoint s_p;
select (pg_temp.sendn(95035) ->> 'result') as p0 \gset
set session_replication_role = replica; update public.pq_deliveries set state = 'reconciled_sent', completed_at = now(), external_post_id = 'prev' where id = pg_temp.cur(); set session_replication_role = origin;
select pg_temp.writes() as pw0 \gset
select pg_temp.denied(format('select public.pq_finish_delivery(%L, %L, %s, %L, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'sent', 'ext_p'), 'CP710', 'G4.7(b): no abort evidence for an older attempt => legacy CP710');
select pg_temp.ok(pg_temp.writes() = :'pw0' and pg_temp.evn() = 0 and (select ended_at is null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 1)), 'G4.7(b) negative: 0 writes, no evidence, attempt untouched');
rollback to s_p;

-- AB-6: released_precall event absent (G4.7a) => evidence + incident, zero reinstatement
savepoint s_q;
select (pg_temp.sendn(95036) ->> 'result') as q0 \gset
select (pg_temp.ab('mode_off') ->> 'result') as q1 \gset
set session_replication_role = replica; delete from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur() and kind = 'released_precall'; set session_replication_role = origin;
select pg_temp.used('hub') as qh0 \gset
select (pg_temp.late('ext_q') ->> 'reinstated') as q2 \gset
select pg_temp.ok(:'q2'::int = 0 and pg_temp.evn() = 1 and pg_temp.ev('reinstated_late_success') = 0 and pg_temp.used('hub') = :'qh0'
    and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_late_success_after_abort' and detail ->> 'delivery_id' = pg_temp.cur()::text),
  'AB-6: absent released event => evidence + incident, zero reinstatement');
rollback to s_q;

-- begin_send: hard attempts_exhausted at the identity-checked point, 0 writes
savepoint s_x;
select pg_temp.nd(95040) as xd \gset
select pg_temp.claim(:'xd') as xt \gset
select set_config('cp08.cur', :'xd', false), set_config('cp08.tok', :'xt', false);
set session_replication_role = replica; update public.pq_deliveries set attempt_count = max_attempts where id = :'xd'; set session_replication_role = origin;
select pg_temp.writes() as xw0 \gset
select pg_temp.denied(format('select public.pq_begin_send(%L, %L, %s)', :'xd', pg_temp.tk(), pg_temp.fc()), 'CP714', 'begin_send: attempts_exhausted => hard CP714');
select pg_temp.ok(pg_temp.writes() = :'xw0' and (select state = 'leased' from public.pq_deliveries where id = :'xd') and (select count(*) = 0 from public.pq_delivery_attempts where delivery_id = :'xd'), 'begin_send attempts_exhausted: 0 writes, still leased, no attempt/fence/reservation');
rollback to s_x;

-- AB-2: an incomplete / missing reservation can never be aborted (fail closed BEFORE any write)
savepoint s_y;
select (pg_temp.sendn(95050) ->> 'result') as y0 \gset
select pg_temp.writes() as yw0 \gset
set session_replication_role = replica; delete from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur() and scope_kind = 'channel' and kind = 'reserved'; set session_replication_role = origin;
select pg_temp.writes() as yw1 \gset
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP714', 'AB-2: partial reservation (3 of 4 scopes) => abort refused');
select pg_temp.ok(pg_temp.writes() = :'yw1' and pg_temp.st() = 'sending/1/-' and pg_temp.used('hub') = 1 and (select ended_at is null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 1)), 'AB-2: partial reservation: 0 writes, still sending, attempt open, no quota moved');
set session_replication_role = replica; delete from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur(); set session_replication_role = origin;
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP714', 'AB-2: no reserved events at all => abort refused');
rollback to s_y;

-- checkpoint E ---------------------------------------------------------------------------------------------------------------------------------------
-- AO-5: the worker crashes AFTER a successful precall (no abort, no finish): the sweeper settles outcome_unknown, nothing is released (N-ZB: a lapse never proves "not sent")
savepoint s_o;
select (pg_temp.sendn(95070) ->> 'result') as o0 \gset
select pg_temp.ok(pg_temp.pc() = 'allow', 'AO-5: precall allowed, then the worker "crashes" (no abort / finish)');
update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = pg_temp.cur();
select public.pq_expire_leases(:'ws') as o1 \gset
select pg_temp.ok(pg_temp.st() = 'outcome_unknown/1/-' and (select ended_at is null from public.pq_delivery_attempts where (delivery_id, attempt_no) = (pg_temp.cur(), 1))
    and pg_temp.ev('released_precall') = 0 and pg_temp.used('hub') = 1 and pg_temp.ev('reserved') = 4
    and (select status = 'consumed' from public.cp08_approvals where id = :'appr')
    and not exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_aborted_precall' and detail ->> 'delivery_id' = pg_temp.cur()::text),
  'AO-5: sweeper => outcome_unknown, attempt stays open, quota NOT released, approval NOT refunded, no abort audit');
select pg_temp.denied(format('select public.pq_abort_before_call(%L, %L, %s, %L)', pg_temp.cur(), pg_temp.tk(), pg_temp.fc(), 'mode_off'), 'CP710', 'AO-5: the crashed worker cannot abort afterwards (lease gone)');
rollback to s_o;

-- AB-7: TWO aborted attempts (N1 real, N2 forced: the approval is consumed and never refunded, so a second real begin_send is impossible in Semi) report late in order
savepoint s_r;
select (pg_temp.sendn(95080) ->> 'result') as r0 \gset
select (pg_temp.ab('mode_off') ->> 'result') as r1 \gset
select gen_random_uuid() as tok2 \gset
set session_replication_role = replica;
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision, ended_at, outcome, error_code)
  select workspace_id, hub_id, id, 2, variant_id, revision, clock_timestamp(), 'transient_prelive', 'aborted_precall' from public.pq_deliveries where id = pg_temp.cur();
insert into contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash, worker_id) values (pg_temp.cur(), 2, 888, encode(sha256(convert_to(:'tok2', 'UTF8')), 'hex'), :'worker');
insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind)
  select e.workspace_id, e.hub_id, e.project_id, e.delivery_id, 2, e.scope_kind, e.scope_ref, e.dubai_day, k.kind from contentpilot_private.cp08_quota_events e, (values ('reserved'), ('released_precall')) k (kind)
   where e.delivery_id = pg_temp.cur() and e.attempt_no = 1 and e.kind = 'reserved';
update public.pq_deliveries set attempt_count = 2 where id = pg_temp.cur();
set session_replication_role = origin;
select (pg_temp.late('ext_n1') ->> 'incident_kind') as r2 \gset
select pg_temp.ok(:'r2' is not null and pg_temp.st() = 'reconciled_sent/2/-' and pg_temp.used('hub') = 1 and pg_temp.ev('reinstated_late_success') = 4, 'AB-7: N1 late success first => reconciled_sent, N1 units reinstated once (4 events)');
select (public.pq_finish_delivery(pg_temp.cur(), :'tok2', 888, 'sent', 'ext_n2') ->> 'incident_kind') as r3 \gset
select pg_temp.ok(:'r3' = 'duplicate_after_settled' and pg_temp.evn() = 2 and pg_temp.ev('reinstated_late_success') = 8 and pg_temp.used('hub') = 2
    and (select count(*) = 4 from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur() and attempt_no = 2 and kind = 'reinstated_late_success')
    and (select array_agg(attempt_no order by attempt_no) = array[1, 2] from public.cp08_abort_late_evidence where delivery_id = pg_temp.cur()),
  'AB-7: N2 late success next => its own evidence (duplicate_after_settled) + its own 4 reinstated units; two evidence rows');
select pg_temp.writes() as r4 \gset
select pg_temp.ok((pg_temp.late('ext_n1') ->> 'result') = 'already_recorded' and (public.pq_finish_delivery(pg_temp.cur(), :'tok2', 888, 'sent', 'ext_n2') ->> 'result') = 'already_recorded' and pg_temp.writes() = :'r4',
  'AB-7: both repeated reports => already_recorded, 0 writes');
-- AB-8: evidence RLS (manager/Owner read; viewer / outsider nothing), no API write, no content/credential column or leak
set role authenticated;
select set_config('request.jwt.claim.sub', :'mgr', false);
select pg_temp.ok((select count(*) = 2 from public.cp08_abort_late_evidence where delivery_id = pg_temp.cur()), 'AB-8: HUB manager reads the evidence');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.ok((select count(*) = 2 from public.cp08_abort_late_evidence where delivery_id = pg_temp.cur()), 'AB-8: Owner reads the evidence');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a03', false);
select pg_temp.ok((select count(*) = 0 from public.cp08_abort_late_evidence), 'AB-8: HUB viewer reads nothing');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7aa1', false);
select pg_temp.ok((select count(*) = 0 from public.cp08_abort_late_evidence), 'AB-8: user outside the workspace reads nothing');
select set_config('request.jwt.claim.sub', :'owner', false);
select pg_temp.denied('delete from public.cp08_abort_late_evidence', '42501', 'AB-8: no API delete grant');
select pg_temp.denied($$insert into public.cp08_abort_late_evidence select * from public.cp08_abort_late_evidence limit 1$$, '42501', 'AB-8: no API insert grant');
reset role;
select set_config('request.jwt.claim.sub', :'worker', false);
select pg_temp.ok((select array_agg(column_name::text order by column_name) = array['attempt_no', 'delivery_id', 'dubai_day', 'external_post_id', 'hub_id', 'incident_kind', 'project_id', 'reported_at', 'state_at_report', 'workspace_id']
                     from information_schema.columns where table_schema = 'public' and table_name = 'cp08_abort_late_evidence')
    and not exists (select 1 from contentpilot_private.pq_audit_log where detail::text like '%' || :'tok2' || '%' or detail::text like '%' || pg_temp.tk()::text || '%')
    and not exists (select 1 from contentpilot_private.cp08_audit_log where detail::text like '%ext_n%'),
  'AB-8: evidence has no content/credential column; audits never carry a lease token or the provider id');
rollback to s_r;

-- AB-10: newer-attempt provider boundary. BEFORE M reaches the provider (N reported while held): the delivery is reconciled, the old lease can never begin_send => 0 duplicate possible.
-- AFTER M is sending (provider boundary crossed): N's report is possible_duplicate_inflight evidence, M stays open. DB boundary only; adapter call counts belong to the Phase 6 mock worker.
savepoint s_t;
select (pg_temp.sendn(95090) ->> 'result') as t0 \gset
select (pg_temp.ab('mode_off') ->> 'result') as t1 \gset
select (pg_temp.late('ext_t') ->> 'incident_kind') as t2 \gset
select pg_temp.writes() as tw0 \gset
do $$ begin
  begin perform public.pq_begin_send(pg_temp.cur(), pg_temp.tk(), pg_temp.fc()); raise exception 'ASSERTION FAILED: begin_send allowed after reconciled_sent';
  exception when others then if sqlerrm like 'ASSERTION FAILED%' then raise; end if; if sqlstate not in ('CP710', 'CP714') then raise exception 'ASSERTION FAILED: unexpected %', sqlstate; end if; end;
  raise notice 'ok - AB-10 before: no begin_send after the late success reconciled the delivery';
end $$;
select pg_temp.ok(:'t2' = 'late_success_unsent' and pg_temp.writes() = :'tw0' and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = pg_temp.cur()), 'AB-10 before: reconciled, no second attempt, begin_send refused with 0 writes (0 duplicate possible)');
rollback to s_t;

-- FQ-6: a route/mode change after the abort does not move the reinstatement; a next-day late report touches the OLD Dubai day only
savepoint s_u;
select (pg_temp.sendn(95100) ->> 'result') as u0 \gset
select (pg_temp.ab('mode_off') ->> 'result') as u1 \gset
set session_replication_role = replica;
update contentpilot_private.cp08_quota_ledger set dubai_day = dubai_day - 1 where dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date and (workspace_id, scope_kind, scope_ref) in (select workspace_id, scope_kind, scope_ref from contentpilot_private.cp08_quota_events where delivery_id = pg_temp.cur());
update contentpilot_private.cp08_quota_events set dubai_day = dubai_day - 1 where delivery_id = pg_temp.cur();
update contentpilot_private.sports_delivery_routes set channel_id = :'ch1', version = version + 1 where (workspace_id, project_id) = (:'ws', :'proj'); -- route switch (fixture-only)
set session_replication_role = origin;
select pg_temp.ok(pg_temp.used('hub', -1) = 0 and pg_temp.used('hub') = 0, 'FQ-6 fixture: units released on yesterday; today empty');
select (pg_temp.late('ext_u') ->> 'reinstated')::int as u2 \gset
select pg_temp.ok(:u2 = 4 and pg_temp.used('hub', -1) = 1 and pg_temp.used('channel', -1) = 1 and pg_temp.used('platform', -1) = 1 and pg_temp.used('fn12_project_day', -1) = 1 and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0
    and (select e.dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date - 1 from public.cp08_abort_late_evidence e where e.delivery_id = pg_temp.cur())
    and not exists (select 1 from contentpilot_private.cp08_quota_events r join contentpilot_private.cp08_quota_events o using (delivery_id, attempt_no, scope_kind, scope_ref)
                     where r.delivery_id = pg_temp.cur() and r.kind = 'reinstated_late_success' and o.kind = 'reserved' and r.dubai_day <> o.dubai_day),
  'FQ-6: next-day late success reinstates the OLD day/scope only (current route/day never consulted); evidence carries the old day');
-- FQ-7 (limit): the repo has no test clock; the Dubai-day expression itself is checked at the UTC+4 midnight edge, the quota path never reads "today" (events carry their day)
select pg_temp.ok(((timestamptz '2026-12-18 19:59:59+00') at time zone 'Asia/Dubai')::date = date '2026-12-18' and ((timestamptz '2026-12-18 20:00:00+00') at time zone 'Asia/Dubai')::date = date '2026-12-19',
  'FQ-7: Dubai-day boundary of the shared expression (UTC 19:59:59 vs 20:00:00); exact in-process clock pinning is NOT available (no production clock bypass added)');
rollback to s_u;

rollback to s_k;

rollback;
