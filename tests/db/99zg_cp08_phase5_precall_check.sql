\set ON_ERROR_STOP on
-- CP08 phase 5 checkpoints A+B (INCOMPLETE): structural/ACL assertions + focused behavioural AO-1..AO-4/AO-6/AO-7 (precall + pq_abort_before_call). Fixture ns c7a on committed CP07 data (after 99zf).
-- NOT covered yet: late success/retention (G4.7, AB-4..AB-10), C-13/C-14 races (concurrency), begin_send attempts_exhausted guard, stale-identity-during-gate race.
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
select d.id as dl from public.pq_deliveries d where d.hub_id = :'hub' and d.channel_id = :'ch1' order by d.id limit 1 \gset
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

rollback;
