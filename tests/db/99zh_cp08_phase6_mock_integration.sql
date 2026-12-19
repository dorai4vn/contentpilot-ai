\set ON_ERROR_STOP on
-- CP08 phase 6 checkpoint A: MOCK-ONLY orchestrator/worker integration (design rev5 s16 phase 6, s19.4). Fixture ns c7a on committed CP07 data (after 99zg).
-- Chain under test, every step the REAL installed RPC: persisted snapshot (cv_variant_revisions.snapshot_id / cv_selection_channels, never re-selected) -> pq_enqueue_delivery -> pq_release
--   -> pq_claim_deliveries -> pq_begin_send (real pq_send_authorization: mode = min(channel config, project mode), timed/persistent Auto, schedule, quota, stop) -> cp08_precall_check
--   -> FAKE PublisherAdapter (pg_temp, deterministic, per-channel scripted result, call counter, stage barriers) -> pq_finish_delivery.
-- The harness (pg_temp.w_* / fp_*) is test-only code that lives and dies with this transaction: no entrypoint, no cron, no provider, no network, no model, no RSS.
-- "Barriers" are the explicit stage boundaries w_claim / w_begin / w_pre / w_call / w_finish: the test acts (stop, mode, config, quota, late report) BETWEEN two stages, deterministically, no sleeps.
-- Real multi-session interleavings (>= 20/200 rounds) are NOT claimed here; they stay in tests/db/concurrency/cp08_phase{4,5}_*.sh. See docs/CP08_ACCEPTANCE.md (phase 6).
-- Disposable database only; ONE transaction ending in ROLLBACK.
begin;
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

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set worker '00000000-0000-0000-0000-0000000c7a11'

-- A. production-like fixture on committed CP07 data (disposable; every statement rolls back) --------------------------------------------------------------
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select v.id as var1 from public.cv_variants v where v.channel_id = :'ch1' and v.workspace_id = :'ws' \gset
select v.id as var2 from public.cv_variants v where v.channel_id = :'ch2' and v.workspace_id = :'ws' \gset
select platform as dpl from public.social_channels where id = :'ch1' \gset
select set_config('c8p.ws', :'ws', false), set_config('c8p.hub', :'hub', false), set_config('c8p.ch1', :'ch1', false), set_config('c8p.ch2', :'ch2', false);
-- fresh epoch-0 slate for the two variants of ONE story (two channels): wipe committed CP07/CP08 runtime rows of this namespace (fixture-only, immutability triggers bypassed)
set session_replication_role = replica;
delete from public.cp08_abort_late_evidence where workspace_id = :'ws';
delete from public.cp08_approvals where workspace_id = :'ws';
delete from contentpilot_private.cp08_quota_events where workspace_id = :'ws';
delete from contentpilot_private.cp08_quota_ledger where workspace_id = :'ws';
delete from contentpilot_private.pq_dedup_tombstones where workspace_id = :'ws';
delete from contentpilot_private.pq_channel_fair_state where workspace_id = :'ws';
delete from public.pq_dead_letters where workspace_id = :'ws';
delete from contentpilot_private.pq_attempt_fences where delivery_id in (select id from public.pq_deliveries where workspace_id = :'ws');
delete from public.pq_delivery_attempts where workspace_id = :'ws';
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where workspace_id = :'ws');
delete from public.pq_deliveries where workspace_id = :'ws';
set session_replication_role = origin;
select count(*) as sel_before from public.cv_selection_channels where workspace_id = :'ws' \gset
select count(*) as snap_before from public.content_profile_snapshots where workspace_id = :'ws' \gset

insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', true) on conflict do nothing;
update contentpilot_private.cp08_hub_settings set send_enabled = true where hub_id = :'hub';
select set_config('request.jwt.claim.sub', :'owner', false); set role authenticated;
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'ch2') as v0 \gset
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
update public.hubs set inert = false where id = :'hub';
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'semi', 5)
  on conflict (workspace_id, project_id) do update set mode = 'semi', daily_quota = 5, destination_id = excluded.destination_id;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 50 union all select :'ws'::uuid, :'hub'::uuid, 'platform', :'dpl', 50
  on conflict do nothing;
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota)
  select :'ws'::uuid, :'hub'::uuid, c, true, 'semi', 3 from unnest(array[:'ch1'::uuid, :'ch2'::uuid]) c
  on conflict (channel_id) do update set participates = true, configured_mode = 'semi', daily_quota = 3, auto_persistent_opt_in = false, window_start_min = null, window_end_min = null, version = public.cp08_channel_automation.version + 1;

-- B. the mock harness (test-only, pg_temp) -----------------------------------------------------------------------------------------------------------------
create temp table fp_script (channel_id uuid primary key, outcome text not null);                  -- per-channel scripted provider result: sent | 5xx | 401
create temp table fp_calls (seq bigserial primary key, channel_id uuid, delivery_id uuid, attempt_no integer, outcome text); -- THE call counter of the fake PublisherAdapter
create temp table fp_net (kind text primary key, n integer not null);                              -- N-14: network / LLM / RSS / real-post counters; NO code path of the harness increments them
insert into fp_net values ('network', 0), ('llm', 0), ('rss', 0), ('real_post', 0);
create temp table w_hist (delivery_id uuid not null, n integer not null, tok uuid, fence bigint, attempt_no integer, resp jsonb, primary key (delivery_id, n));
create function pg_temp.canary() returns text language sql as $$ select 'CANARY-SECRET-8f3a91c4' $$;
create function pg_temp.calls(ch uuid default null) returns integer language sql as $$ select count(*)::integer from fp_calls where ch is null or channel_id = ch $$;
create function pg_temp.script(ch uuid, o text) returns void language sql as $$ insert into fp_script values (ch, o) on conflict (channel_id) do update set outcome = excluded.outcome $$;
-- the FAKE PublisherAdapter: deterministic, records every call, returns a body that carries a canary secret (it must never reach the DB)
create function pg_temp.fp_publish(d uuid, ch uuid, an integer) returns jsonb language plpgsql as $$
declare o text;
begin
  select outcome into o from fp_script where channel_id = ch; o := coalesce(o, 'sent');
  insert into fp_calls (channel_id, delivery_id, attempt_no, outcome) values (ch, d, an, o);
  return jsonb_build_object('class', o, 'external_id', case when o = 'sent' then 'fake-' || left(d::text, 8) || '-' || an end, 'body', pg_temp.canary() || ' token=' || pg_temp.canary());
end $$;
create function pg_temp.as_worker() returns void language sql as $$ select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', false) $$;
create function pg_temp.as_owner() returns void language sql as $$ select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a01', false) $$;
create function pg_temp.st(d uuid) returns text language sql security definer as $$ select state || '/' || attempt_count || '/' || coalesce(held_reason, '-') from public.pq_deliveries where id = d $$;
create function pg_temp.hubused() returns integer language sql security definer as $$
  select coalesce(sum(used + reserved), 0)::integer from contentpilot_private.cp08_quota_ledger where scope_kind = 'hub' and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date $$;
create function pg_temp.ev(d uuid, k text) returns integer language sql security definer as $$ select count(*)::integer from contentpilot_private.cp08_quota_events where delivery_id = d and kind = k $$;
create function pg_temp.fences(d uuid) returns integer language sql security definer as $$ select count(*)::integer from contentpilot_private.pq_attempt_fences where delivery_id = d $$;
create function pg_temp.leasefence(d uuid) returns bigint language sql security definer as $$ select fence from contentpilot_private.pq_leases where delivery_id = d $$;
create function pg_temp.audits(a text) returns integer language sql security definer as $$ select count(*)::integer from contentpilot_private.pq_audit_log where action = a $$;
-- enqueue (real RPC) + exact-version approval of the delivery's own revision/destination/snapshot (the existing approval contract)
create function pg_temp.enq(v uuid) returns uuid language plpgsql as $$
declare r jsonb; d uuid;
begin
  perform pg_temp.as_worker();
  r := public.pq_enqueue_delivery(current_setting('c8p.ws')::uuid, current_setting('c8p.hub')::uuid, v, 1);
  if r ->> 'result' <> 'created' or r ->> 'state' <> 'held' then raise exception 'ASSERTION FAILED: enqueue => %', r; end if;
  return (r ->> 'delivery_id')::uuid;
end $$;
create function pg_temp.approve(d uuid) returns void language plpgsql security definer as $$
declare a uuid;
begin
  insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
    select x.workspace_id, x.hub_id, x.variant_id, x.revision, x.story_id, x.channel_id, x.platform, x.snapshot_id, r.content_sha256
      from public.pq_deliveries x join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (x.workspace_id, x.hub_id, x.variant_id, x.revision) where x.id = d returning id into a;
  update public.cp08_approvals set status = 'approved', approver_id = '00000000-0000-0000-0000-0000000c7a01', revision_author_id = '00000000-0000-0000-0000-0000000c7a02', decided_at = now() where id = a;
end $$;
create function pg_temp.release(d uuid) returns jsonb language plpgsql as $$ begin perform pg_temp.as_owner(); return public.pq_release(d); end $$;
-- stage 1: claim (real pq_claim_deliveries); the token is remembered per attempt so a LATE report can reuse an old one
create function pg_temp.w_claim(d uuid) returns integer security definer language plpgsql as $$
declare cl jsonb; n integer;
begin
  update public.pq_deliveries set next_attempt_at = case when id = d then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued';
  perform pg_temp.as_worker();
  cl := public.pq_claim_deliveries(current_setting('c8p.ws')::uuid, 6);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'claim: not claimed (%)', cl; end if;
  select coalesce(max(h.n), 0) + 1 into n from w_hist h where h.delivery_id = d;
  insert into w_hist (delivery_id, n, tok, fence) values (d, n, (cl -> 0 ->> 'lease_token')::uuid, (cl -> 0 ->> 'fence')::bigint);
  return n;
end $$;
create function pg_temp.hn(d uuid) returns integer language sql as $$ select max(n) from w_hist where delivery_id = d $$;
create function pg_temp.w_begin(d uuid, p_n integer default null) returns jsonb language plpgsql security definer as $$
declare h w_hist; r jsonb;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = coalesce(p_n, pg_temp.hn(d));
  perform pg_temp.as_worker();
  r := public.pq_begin_send(d, h.tok, h.fence);
  update w_hist set attempt_no = (select attempt_count from public.pq_deliveries where id = d) where delivery_id = d and w_hist.n = h.n and r ->> 'result' = 'sending';
  return r;
end $$;
-- stage 3: the worker's final precall authorization; a hard failure (exception) is reported as hard:<sqlstate> and the worker MUST NOT call the provider
create function pg_temp.w_pre(d uuid, p_n integer default null) returns text language plpgsql security definer as $$
declare h w_hist;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = coalesce(p_n, pg_temp.hn(d));
  perform pg_temp.as_worker();
  begin return public.cp08_precall_check(d, h.tok, h.fence);
  exception when others then return 'hard:' || sqlstate; end;
end $$;
-- precall + (recoverable precall deny) abort; mirrors the worker contract of G4: allow => may call; precall-class deny => abort, no call; anything else => NO call, NO abort
create function pg_temp.w_guard(d uuid, p_n integer default null) returns text language plpgsql security definer as $$
declare h w_hist; c text;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = coalesce(p_n, pg_temp.hn(d));
  c := pg_temp.w_pre(d, h.n);
  if c = 'allow' then return 'allow'; end if;
  if left(c, 5) = 'deny:' and substr(c, 6) = any (array['mode_off', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'stopped_hub', 'stopped_group', 'stopped_channel', 'stop_state_missing', 'membership_changed', 'channel_ineligible', 'cp08_off']) then
    perform pg_temp.as_worker();
    perform public.pq_abort_before_call(d, h.tok, h.fence, substr(c, 6));
    return 'aborted:' || substr(c, 6);
  end if;
  return 'nocall:' || c;
end $$;
-- stage 4: THE provider-call boundary. "before" = before this function, "after" = after it and before w_finish
create function pg_temp.w_call(d uuid, p_n integer default null) returns text language plpgsql security definer as $$
declare h w_hist; v_resp jsonb;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = coalesce(p_n, pg_temp.hn(d));
  v_resp := pg_temp.fp_publish(d, (select channel_id from public.pq_deliveries where id = d), h.attempt_no);
  update w_hist set resp = v_resp where delivery_id = d and w_hist.n = h.n;
  return v_resp ->> 'class';
end $$;
-- stage 5: finish; ONLY the class, the external id and a fixed error code cross into the DB (never the response body)
create function pg_temp.w_finish(d uuid, p_n integer default null) returns jsonb language plpgsql security definer as $$
declare h w_hist; c text;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = coalesce(p_n, pg_temp.hn(d));
  c := h.resp ->> 'class';
  perform pg_temp.as_worker();
  return case c
    when 'sent' then public.pq_finish_delivery(d, h.tok, h.fence, 'sent', h.resp ->> 'external_id', null)
    when '401' then public.pq_finish_delivery(d, h.tok, h.fence, 'credential_invalid', null, 'http_401')
    else public.pq_finish_delivery(d, h.tok, h.fence, 'unknown', null, 'http_5xx') end;
end $$;
-- late REPORT of an OLD attempt n (the worker of attempt n called the provider AFTER it reported the abort): the provider call is a SEPARATE step (w_call(d, n), exactly once,
-- response persisted in w_hist); this function NEVER invokes the fake provider, it only replays that stored response with the old token (so a repeat report cannot add a call)
create function pg_temp.w_late(d uuid, p_n integer) returns jsonb language plpgsql security definer as $$
declare h w_hist;
begin
  select * into h from w_hist where delivery_id = d and w_hist.n = p_n;
  if h.resp is null then raise exception 'ASSERTION FAILED: w_late needs a stored provider response for attempt % (call w_call first)', p_n; end if;
  perform pg_temp.as_worker();
  return public.pq_finish_delivery(d, h.tok, h.fence, 'sent', h.resp ->> 'external_id', null);
end $$;
-- the whole chain for one queued delivery, stopping at the first refusal
create function pg_temp.w_run(d uuid) returns text language plpgsql security definer as $$
declare n integer; r jsonb; g text; fr jsonb;
begin
  n := pg_temp.w_claim(d);
  begin r := pg_temp.w_begin(d, n); exception when others then return 'begin_hard:' || sqlstate; end;
  if r ->> 'result' <> 'sending' then return 'begin:' || coalesce(r ->> 'result', '?') || ':' || coalesce(r ->> 'reason', '-'); end if;
  g := pg_temp.w_guard(d, n);
  if g <> 'allow' then return g; end if;
  perform pg_temp.w_call(d, n);
  fr := pg_temp.w_finish(d, n);
  return 'done:' || (fr ->> 'state');
end $$;


create function pg_temp.abort_n1(d uuid) returns integer language plpgsql security definer as $$
declare n integer; r jsonb;
begin
  perform pg_temp.release(d);
  n := pg_temp.w_claim(d); r := pg_temp.w_begin(d, n);
  update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'channel' and scope_id = (select channel_id from public.pq_deliveries where id = d);
  if pg_temp.w_guard(d, n) <> 'aborted:stopped_channel' then raise exception 'ASSERTION FAILED: abort fixture'; end if;
  return n;
end $$;
create function pg_temp.unstop_ch1() returns void language sql security definer as $$ update public.cp08_stops set active = false, version = version + 1 where scope_kind = 'channel' and scope_id = current_setting('c8p.ch1')::uuid $$;
create function pg_temp.nd(e integer) returns uuid security definer language plpgsql as $$ -- a second delivery of the SAME channel/story (repost epoch e) for frequency checks
declare v_id uuid; x public.pq_deliveries;
begin
  select * into x from public.pq_deliveries where channel_id = current_setting('c8p.ch1')::uuid order by created_at limit 1;
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (x.workspace_id, x.hub_id, x.story_id, x.channel_id, x.platform, x.variant_id, e, x.revision, x.snapshot_id, x.asset_id, x.spec_key, x.credential_version,
    encode(sha256(convert_to(x.workspace_id::text || '|' || x.hub_id::text || '|' || x.story_id::text || '|' || x.channel_id::text || '|' || e::text, 'UTF8')), 'hex')) returning id into v_id;
  return v_id;
end $$;

-- N-13: rows of every table that stores audit / DLQ / attempt / delivery / evidence text that contain the canary (provider response body); must always be 0
create function pg_temp.canary_rows() returns integer language plpgsql security definer as $$
declare n integer := 0; t text; k integer;
begin
  foreach t in array array['contentpilot_private.pq_audit_log', 'contentpilot_private.cp08_audit_log', 'public.pq_dead_letters', 'public.pq_delivery_attempts', 'public.pq_deliveries',
                           'public.cp08_abort_late_evidence', 'contentpilot_private.cp08_quota_events', 'contentpilot_private.cp08_quota_ledger', 'contentpilot_private.pq_leases', 'contentpilot_private.pq_attempt_fences'] loop
    execute format('select count(*) from %s x where to_jsonb(x)::text like %L', t, '%' || pg_temp.canary() || '%') into k; n := n + k;
  end loop;
  return n;
end $$;

-- C. P-5 core path with ONE channel, on the persisted snapshot, preserving the existing contracts -----------------------------------------------------
savepoint s0;
select pg_temp.enq(:'var2') as d2 \gset
select pg_temp.ok(pg_temp.st(:'d2') = 'held/0/-'
    and (select r.snapshot_id = d.snapshot_id and exists (select 1 from public.content_profile_snapshots s where s.id = d.snapshot_id and s.channel_id = d.channel_id and s.hub_id = d.hub_id)
                and exists (select 1 from public.cv_selection_channels sc where sc.snapshot_id = d.snapshot_id and sc.channel_id = d.channel_id and sc.hub_id = d.hub_id)
                and d.channel_id = :'ch2' and d.revision = 1
           from public.pq_deliveries d join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id = :'d2'),
  'P-5: pq_enqueue_delivery => held on the PERSISTED snapshot/revision/channel (snapshot row + cv_selection_channels row exist; destination = the snapshot channel)');
select pg_temp.ok((select count(*) from public.cv_selection_channels where workspace_id = :'ws') = :sel_before and (select count(*) from public.content_profile_snapshots where workspace_id = :'ws') = :snap_before,
  'P-5: no channel was re-selected and no snapshot was created by enqueue (selection/snapshot counts unchanged)');
select pg_temp.ok((select public.pq_enqueue_delivery(:'ws', :'hub', :'var2', 1) ->> 'result') = 'existing' and (select count(*) from public.pq_deliveries where workspace_id = :'ws') = 1, 'P-5: re-enqueue of the same variant => existing, no second delivery');
select pg_temp.ok((pg_temp.release(:'d2') ->> 'result') = 'refused' and (pg_temp.release(:'d2') ->> 'reason') = 'approval_required' and pg_temp.st(:'d2') = 'held/0/-' and pg_temp.calls() = 0,
  'P-5 (Semi): release without the exact-version approval is refused (approval_required), still held, 0 provider calls');
select pg_temp.approve(:'d2');
select pg_temp.ok((pg_temp.release(:'d2') ->> 'result') = 'queued' and pg_temp.st(:'d2') = 'queued/0/-', 'P-5: approved exact version => pq_release => queued');
select pg_temp.w_claim(:'d2') as n1 \gset
select pg_temp.ok(pg_temp.st(:'d2') = 'leased/0/-' and pg_temp.calls() = 0, 'P-5: claim => leased, 0 calls');
select pg_temp.ok((pg_temp.w_begin(:'d2') ->> 'result') = 'sending' and pg_temp.st(:'d2') = 'sending/1/-' and pg_temp.calls() = 0 and pg_temp.hubused() = 1, 'P-5: begin_send => sending (attempt 1), quota reserved+consumed once, still 0 provider calls');
select pg_temp.ok(pg_temp.w_guard(:'d2') = 'allow' and pg_temp.calls() = 0, 'P-5: precall allow, 0 calls so far (the check itself never publishes)');
select pg_temp.ok(pg_temp.w_call(:'d2') = 'sent' and pg_temp.calls() = 1 and pg_temp.st(:'d2') = 'sending/1/-', 'P-5: provider boundary crossed exactly once; DB still says sending until finish');
select pg_temp.w_finish(:'d2') ->> 'state' as fin \gset
select pg_temp.ok(:'fin' = 'sent' and pg_temp.st(:'d2') = 'sent/1/-' and pg_temp.calls() = 1
    and (select external_post_id like 'fake-%' and completed_at is not null from public.pq_deliveries where id = :'d2')
    and (select outcome = 'sent' from public.pq_delivery_attempts where (delivery_id, attempt_no) = (:'d2', 1)), 'P-5: finish => sent, exactly 1 fake call, attempt closed sent');
select pg_temp.ok((select approval.status = 'consumed' and approval.consumed_by_delivery = :'d2' from public.cp08_approvals approval where approval.channel_id = :'ch2'), 'P-5: the approval was consumed by exactly this delivery');
rollback to s0;

-- the common start of every scenario below: two channels A (ch1, W1) and B (ch2, W2) of ONE story, both held + approved
select pg_temp.enq(:'var1') as da, pg_temp.enq(:'var2') as db \gset
select pg_temp.approve(:'da'), pg_temp.approve(:'db');
savepoint s_base;

-- D. N-1: Off or missing channel configuration denies; the fake publisher is never called --------------------------------------------------------------
update public.cp08_channel_automation set configured_mode = 'off', version = version + 1 where channel_id = :'ch1';
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'mode_off' and pg_temp.st(:'da') = 'held/0/-', 'N-1: channel configured Off => pq_release refused (mode_off)');
rollback to s_base;
set session_replication_role = replica; delete from public.cp08_channel_automation where channel_id = :'ch1'; set session_replication_role = origin; -- fixture-only: config rows are immutable by trigger
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'mode_off' and pg_temp.st(:'da') = 'held/0/-', 'N-1: MISSING channel configuration => refused (fail closed)');
-- bypass release (fixture-only: force queued) so begin_send itself must deny
update public.pq_deliveries set state = 'queued', held_reason = null where id = :'da';
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.fences(:'da') as f0, pg_temp.leasefence(:'da') as lf0, pg_temp.audits('pq_send_denied') as a0 \gset
select pg_temp.ok((pg_temp.w_begin(:'da') ->> 'result') = 'held' and pg_temp.st(:'da') = 'held/0/mode_off' and pg_temp.calls() = 0, 'N-1/DR-1: begin_send with missing config => held(mode_off), attempt_count 0, 0 fake calls');
select pg_temp.ok(pg_temp.fences(:'da') = :f0 and pg_temp.leasefence(:'da') = :lf0 + 1 and pg_temp.audits('pq_send_denied') = :a0 + 1
    and not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'da') and pg_temp.hubused() = 0 and pg_temp.ev(:'da', 'reserved') = 0,
  'DR-1: recoverable deny committed held + 1 audit; NO attempt, NO new attempt fence, lease fence +1, no quota reserved');
select pg_temp.denied(format('select pg_temp.w_run(%L)', :'da'), 'P0001', 'DR-1: the held delivery is not claimable again (no claim -> deny loop)');
rollback to s_base;
-- project mode Off: same denial from the OTHER side (effective mode = min)
update contentpilot_private.sports_automation_modes set mode = 'off' where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'mode_off', 'N-1: project mode Off (channel config Semi) => effective Off => refused');
rollback to s_base;

-- E. AO-1: stop between stages => precall deny => abort => ZERO provider calls; hard precall failure => no provider, no abort, sweeper => outcome_unknown --------------------
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.w_begin(:'da');
select pg_temp.ok(pg_temp.st(:'da') = 'sending/1/-' and pg_temp.hubused() = 1, 'AO-1 fixture: dA is sending, 1 unit reserved');
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'channel' and scope_id = :'ch1'; -- stop lands AFTER begin_send, BEFORE the provider boundary
select pg_temp.ok(pg_temp.w_guard(:'da') = 'aborted:stopped_channel' and pg_temp.calls() = 0 and pg_temp.st(:'da') = 'held/1/stopped_channel' and pg_temp.hubused() = 0 and pg_temp.ev(:'da', 'released_precall') = 4,
  'AO-1: precall deny:stopped_channel => abort => held, attempt kept, 4 reserved units released, fake publisher calls = 0');
select pg_temp.ok((select a.outcome = 'transient_prelive' and a.error_code = 'aborted_precall' from public.pq_delivery_attempts a where (a.delivery_id, a.attempt_no) = (:'da', 1)), 'AO-1: attempt closed transient_prelive/aborted_precall (never a send outcome)');
rollback to s_base;
-- hard precall failure: the lease lapsed before the call => stale_lease (CP710) is a HARD class: no abort, no provider; the CP07 sweeper settles outcome_unknown
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.w_begin(:'da');
update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id = :'da';
select pg_temp.ok(pg_temp.w_pre(:'da') = 'hard:CP710' and pg_temp.w_guard(:'da') = 'nocall:hard:CP710' and pg_temp.calls() = 0 and pg_temp.st(:'da') = 'sending/1/-' and pg_temp.ev(:'da', 'released_precall') = 0,
  'AO-1: hard precall failure (lapsed lease) => worker makes NO provider call and NO abort; delivery untouched (sending)');
select pg_temp.as_worker();
select public.pq_expire_leases(:'ws');
select pg_temp.ok(pg_temp.st(:'da') like 'outcome_unknown/1/%' and pg_temp.calls() = 0, 'AO-1: sweeper path => outcome_unknown (conservative, unchanged); still 0 calls');
rollback to s_base;

-- F. N-9: channel-local isolation, deterministic 5xx and 401 on A never mutate B --------------------------------------------------------------------------------
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.script(:'ch1', '5xx');
select pg_temp.script(:'ch2', 'sent');
select pg_temp.st(:'db') as bst0, (select (credential_status, credential_version, enabled, status)::text from public.social_channels where id = :'ch2') as bch0 \gset
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'ra' = 'done:outcome_unknown' and pg_temp.calls(:'ch1') = 1 and pg_temp.calls(:'ch2') = 0 and pg_temp.st(:'db') = :'bst0', 'N-9: A scripted 5xx => outcome_unknown (conservative); B untouched (still queued), 0 B calls');
select pg_temp.w_run(:'db') as rb \gset
select pg_temp.ok(:'rb' = 'done:sent' and pg_temp.st(:'db') = 'sent/1/-' and pg_temp.calls(:'ch2') = 1 and pg_temp.calls(:'ch1') = 1 and pg_temp.st(:'da') like 'outcome_unknown/1/%'
    and (select (credential_status, credential_version, enabled, status)::text from public.social_channels where id = :'ch2') = :'bch0', 'N-9: B then sends normally (1 call) while A stays outcome_unknown; B channel row unchanged');
rollback to s_base;
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.script(:'ch1', '401');
select (credential_status, credential_version, enabled, status)::text as bch0 from public.social_channels where id = :'ch2' \gset
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'ra' = 'done:dead' and pg_temp.calls(:'ch1') = 1 and pg_temp.st(:'da') = 'dead/1/-', 'N-9: A scripted 401 => dead (credential_invalid), 1 call');
select pg_temp.w_run(:'db') as rb \gset
select pg_temp.ok(:'rb' = 'done:sent' and pg_temp.calls(:'ch2') = 1 and (select (credential_status, credential_version, enabled, status)::text from public.social_channels where id = :'ch2') = :'bch0'
    and not exists (select 1 from public.pq_dead_letters where delivery_id = :'db') and pg_temp.hubused() = 2, 'N-9: A 401 does not mutate B (sent, channel row identical, no DLQ for B); quota counted per attempt (2)');
select pg_temp.ok(exists (select 1 from public.pq_dead_letters where delivery_id = :'da') and pg_temp.calls() = 2 and pg_temp.canary_rows() = 0, 'N-13: the provider body carrying the canary secret (2 calls) is absent from audit, DLQ (A is dead-lettered), attempts, deliveries, ledgers');
rollback to s_base;

-- G. stop / mode / quota / config changes between EVERY stage ---------------------------------------------------------------------------------------------
-- G1 after claim, before begin_send: HUB stop => DR-1 held, no attempt, 0 calls
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';
select pg_temp.ok((pg_temp.w_begin(:'da') ->> 'result') = 'held' and pg_temp.st(:'da') = 'held/0/stopped_hub' and pg_temp.calls() = 0 and not exists (select 1 from public.pq_delivery_attempts where delivery_id = :'da'),
  'stage claim->begin: HUB stop => held(stopped_hub), no attempt, 0 calls (parent stop layer)');
-- the stop of the parent does not change the channel configuration layer, and the release stays refused while it is active
select pg_temp.ok((select configured_mode = 'semi' and participates from public.cp08_channel_automation where channel_id = :'ch1') and (pg_temp.release(:'da') ->> 'reason') = 'stopped_hub',
  '19.4: three layers stay separate: configuration still Semi/participating, parent stop blocks (stopped_hub) - configuration does not override the stop');
rollback to s_base;
-- G2 mode flips to Off between begin_send and precall => abort(mode_off), 0 calls
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.w_begin(:'da');
update contentpilot_private.sports_automation_modes set mode = 'off' where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok(pg_temp.w_guard(:'da') = 'aborted:mode_off' and pg_temp.calls() = 0, 'stage begin->precall: project mode Off => abort(mode_off), 0 calls');
rollback to s_base;
-- G3 channel configuration removed between begin_send and precall => abort(mode_off)
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.w_begin(:'da');
update public.cp08_channel_automation set participates = false, configured_mode = 'off', version = version + 1 where channel_id = :'ch1';
select pg_temp.ok(pg_temp.w_guard(:'da') = 'aborted:mode_off' and pg_temp.calls() = 0, 'stage begin->precall: channel no longer participates => abort(mode_off), 0 calls');
rollback to s_base;
-- G4 quota = min(project daily_quota, channel daily_quota, HUB cap): the smallest wins, both configured, per-attempt unit, release refunds
select pg_temp.release(:'da'), pg_temp.release(:'db');
update contentpilot_private.sports_automation_modes set daily_quota = 1 where (workspace_id, project_id) = (:'ws', :'proj');   -- project cap 1 < channel cap 3
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'ra' = 'done:sent' and pg_temp.calls() = 1, 'quota min: project cap 1 allows the first attempt');
select pg_temp.w_claim(:'db') as nB \gset
select pg_temp.ok((pg_temp.w_begin(:'db') ->> 'result') = 'held' and pg_temp.st(:'db') = 'held/0/quota_exhausted' and pg_temp.calls() = 1 and pg_temp.hubused() = 1 and pg_temp.ev(:'db', 'reserved') = 0,
  'quota min: effective cap = min(project 1, channel 3) => B denied quota_exhausted (held, no attempt, 0 extra calls, ledger unchanged = no partial reservation)');
rollback to s_base;
select pg_temp.release(:'da'), pg_temp.release(:'db');
update public.cp08_channel_automation set daily_quota = 1, version = version + 1 where channel_id = :'ch1';                       -- channel cap 1 < project cap 5
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.w_run(:'db') as rb \gset
select pg_temp.ok(:'ra' = 'done:sent' and :'rb' = 'done:sent' and pg_temp.calls() = 2, 'quota min: channel cap is per channel (A cap 1 does not limit B cap 3); both send once');
rollback to s_base;

-- H. timed vs persistent Auto, schedule/frequency (effective mode = min; Auto needs source + schedule) -----------------------------------------------------------
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
update public.cp08_channel_automation set configured_mode = 'auto', window_start_min = 0, window_end_min = 1440, days_mask = 127, version = version + 1 where channel_id in (:'ch1', :'ch2');
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'auto_window_expired', 'Auto without any window => refused auto_window_expired (no silent downgrade to allow)');
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '1 hour', now() + interval '2 hours');
savepoint s_h;
select pg_temp.release(:'da') ->> 'result' as rel \gset
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'rel' = 'queued' and :'ra' = 'done:sent' and pg_temp.calls() = 1
    and exists (select 1 from contentpilot_private.cp08_audit_log a where a.action = 'quota_reserved' and a.detail ->> 'kind' = 'auto_timed'), 'Auto timed window (<= 8 h): allowed through the whole chain, audited as auto_timed, 1 call, NO approval needed');
rollback to s_h;
update contentpilot_private.sports_auto_publish_windows set ends_at = now() - interval '1 minute', starts_at = now() - interval '3 hours';   -- window lapsed
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'auto_window_expired', 'Auto timed window EXPIRED => refused (auto_window_expired)');
rollback to s_h;
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1, days_mask = 0, version = version + 1 where channel_id = :'ch1';   -- no allowed day/minute
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'not_scheduled', 'schedule: outside the configured window/days => refused (not_scheduled)');
rollback to s_h;
-- persistent Auto: needs the explicit opt-in AND still obeys schedule; timed window removed
delete from contentpilot_private.sports_auto_publish_windows where workspace_id = :'ws' and project_id = :'proj';
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at, persistent) values (:'ws', :'proj', :'dest', now() - interval '1 hour', 'infinity', true);
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'auto_not_opted_in', 'persistent Auto WITHOUT channel opt-in => refused (auto_not_opted_in)');
update public.cp08_channel_automation set auto_persistent_opt_in = true, version = version + 1 where channel_id = :'ch1';
select pg_temp.release(:'da') ->> 'result' as rel \gset
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'rel' = 'queued' and :'ra' = 'done:sent' and pg_temp.calls() = 1
    and exists (select 1 from contentpilot_private.cp08_audit_log a where a.action = 'quota_reserved' and a.detail ->> 'kind' = 'auto_persistent'), 'persistent Auto WITH opt-in: allowed, audited as auto_persistent (source distinct from auto_timed)');
rollback to s_h;
-- minimum gap (frequency): a second channel-A delivery inside min_gap after a send is not scheduled
update public.cp08_channel_automation set min_gap_minutes = 60, version = version + 1 where channel_id = :'ch1';
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '1 hour', now() + interval '2 hours');
select pg_temp.release(:'da');
select pg_temp.w_run(:'da') as ra \gset
select pg_temp.ok(:'ra' = 'done:sent', 'frequency: first send of the channel inside the gap window is fine');
select pg_temp.nd(1) as dn \gset
select pg_temp.ok((pg_temp.release(:'dn') ->> 'reason') = 'not_scheduled' and pg_temp.calls() = 1, 'frequency: a second delivery of channel A inside min_gap (60 min) is refused, not published (calls stay 1)');
rollback to s_base;

-- I. S-1: the unavoidable stop-after-send-commit boundary: a stop that lands AFTER precall allow and BEFORE the provider boundary does NOT prevent that one call ------------
select pg_temp.release(:'da'), pg_temp.release(:'db');
select pg_temp.w_claim(:'da') as nA \gset
select pg_temp.w_begin(:'da');
select pg_temp.ok(pg_temp.w_guard(:'da') = 'allow', 'S-1: precall allow (stop not yet set)');
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';  -- stop commits between precall and the byte leaving: cannot be recalled
select pg_temp.ok(pg_temp.w_call(:'da') = 'sent' and pg_temp.calls() = 1 and (pg_temp.w_finish(:'da') ->> 'state') = 'sent',
  'S-1: the in-flight call after a LATE stop still happens (1 call, settles sent) - documented boundary, NOT claimed as zero-send');
select pg_temp.w_claim(:'db') as nB \gset
select pg_temp.ok((pg_temp.w_begin(:'db') ->> 'result') = 'held' and pg_temp.calls() = 1 and pg_temp.st(:'db') = 'held/0/stopped_hub', 'S-1: after the stop is OBSERVED no new send starts (B held stopped_hub, calls stay 1)');
rollback to s_base;

-- J. AB-4 / AB-5 / AB-10: provider-boundary call counts around a late success of an aborted attempt ----------------------------------------------------------
-- AB-4: late success BEFORE any newer attempt crossed the provider boundary => exactly 1 call in total
select pg_temp.abort_n1(:'da') as n1 \gset
select pg_temp.ok(pg_temp.calls() = 0 and pg_temp.st(:'da') = 'held/1/stopped_channel', 'AB-4 fixture: attempt 1 aborted precall, 0 calls so far');
-- the explicit contradictory scenario: attempt 1 DID call the provider after reporting its abort (ONE fake call, response persisted), then reports the late success
select pg_temp.ok(pg_temp.w_call(:'da', :n1) = 'sent' and pg_temp.calls() = 1, 'AB-4: the old attempt''s single provider call (fixture step, separate from the report): calls = 1');
select (pg_temp.w_late(:'da', :n1) ->> 'incident_kind') as k4 \gset
select pg_temp.ok(:'k4' = 'late_success_unsent' and pg_temp.calls() = 1 and pg_temp.st(:'da') = 'reconciled_sent/1/-' and pg_temp.ev(:'da', 'reinstated_late_success') = 4 and pg_temp.hubused() = 1,
  'AB-4: late success while held => reconciled_sent, incident late_success_unsent, TOTAL fake calls = 1, original-scope quota reinstated once (4 events)');
select (pg_temp.w_late(:'da', :n1) ->> 'result') as r4b, (select count(*) from public.cp08_abort_late_evidence where delivery_id = :'da') as e4 \gset
select pg_temp.ok(:'r4b' = 'already_recorded' and pg_temp.calls() = 1 and :'e4' = '1' and pg_temp.ev(:'da', 'reinstated_late_success') = 4
    and (select external_post_id = (select resp ->> 'external_id' from w_hist where delivery_id = :'da' and n = :n1) from public.cp08_abort_late_evidence where delivery_id = :'da'),
  'AB-4: the SAME report replayed (no provider call): already_recorded, calls still 1, identical external id, one evidence row, exactly one reinstate (4 events)');
rollback to s_base;

-- J2. AB-5 / AB-10 need a fresh authorization after the abort: use timed Auto (no approval to consume), schedule fully open ------------------------------------------------
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
update public.cp08_channel_automation set configured_mode = 'auto', window_start_min = 0, window_end_min = 1440, days_mask = 127, version = version + 1 where channel_id in (:'ch1', :'ch2');
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '1 hour', now() + interval '2 hours');
savepoint s_auto;
-- AB-5: attempt M crossed the provider boundary FIRST (call #1), then the late success of N (call #2) => 2 calls recorded, NEVER claimed as one
select pg_temp.abort_n1(:'da') as n1 \gset
select pg_temp.unstop_ch1();
select pg_temp.ok((pg_temp.release(:'da') ->> 'result') = 'queued', 'AB-5 fixture: stop cleared, Auto timed => release queued without a new approval');
select pg_temp.w_claim(:'da') as n2 \gset
select pg_temp.ok((pg_temp.w_begin(:'da', :n2) ->> 'result') = 'sending' and pg_temp.st(:'da') = 'sending/2/-' and pg_temp.w_guard(:'da', :n2) = 'allow' and pg_temp.calls() = 0, 'AB-5: attempt M=2 sending, precall allow, still 0 calls (before the boundary)');
select pg_temp.ok(pg_temp.w_call(:'da', :n2) = 'sent' and pg_temp.calls() = 1, 'AB-5: M crossed the provider boundary (call #1), finish not yet reported');
select pg_temp.ok(pg_temp.w_call(:'da', :n1) = 'sent' and pg_temp.calls() = 2, 'AB-5: the old attempt N also called the provider (call #2, distinct attempt => distinct external id)');
select (pg_temp.w_late(:'da', :n1) ->> 'incident_kind') as k5 \gset
select pg_temp.ok(:'k5' = 'possible_duplicate_inflight' and pg_temp.calls() = 2 and pg_temp.st(:'da') like 'reconciled_sent/2/%'
    and (select a.ended_at is null from public.pq_delivery_attempts a where (a.delivery_id, a.attempt_no) = (:'da', 2)), 'AB-5: late success of N after M crossed the boundary => possible_duplicate_inflight, calls=2 (recorded, never "1"); attempt M stays OPEN (evidence kept)');
select pg_temp.w_finish(:'da', :n2) ->> 'result' as fr5 \gset
select pg_temp.ok(:'fr5' = 'late_report_evidence' and pg_temp.calls() = 2
    and (select count(*) = 2 and count(distinct external_post_id) = 2 from public.cp08_abort_late_evidence where delivery_id = :'da')
    and exists (select 1 from public.cp08_abort_late_evidence where delivery_id = :'da' and incident_kind = 'newer_attempt_success_after_settle')
    and (select outcome = 'late_report' from public.pq_delivery_attempts a where (a.delivery_id, a.attempt_no) = (:'da', 2)),
  'AB-5: M then reports sent => evidence-only branch (newer_attempt_success_after_settle): 2 evidence rows with 2 distinct external ids = a duplicate on the provider, explicitly recorded');
select pg_temp.ok(pg_temp.canary_rows() = 0, 'N-13: canary absent after the late-success/duplicate path as well');
rollback to s_auto;
-- AB-10: the controlled boundary of attempt M. BEFORE its provider call: the late success of N flips the delivery, M's precall refuses (not sending) => 1 call, 0 duplicates by construction
select pg_temp.abort_n1(:'da') as n1 \gset
select pg_temp.unstop_ch1();
select pg_temp.release(:'da');
select pg_temp.w_claim(:'da') as n2 \gset
select pg_temp.w_begin(:'da', :n2);
-- N's provider call (call #1) + its late report commit BEFORE M's one and only (final) precall decision; no earlier "allow" precall exists for M
select pg_temp.ok(pg_temp.w_call(:'da', :n1) = 'sent' and pg_temp.calls() = 1, 'AB-10 before: N called the provider once (call #1)');
select (pg_temp.w_late(:'da', :n1) ->> 'incident_kind') as k10 \gset
select pg_temp.w_guard(:'da', :n2) as g_after \gset
select pg_temp.ok(:'k10' = 'possible_duplicate_inflight' and :'g_after' like 'nocall:hard:%' and pg_temp.calls() = 1 and pg_temp.st(:'da') like 'reconciled_sent/2/%',
  'AB-10 (before M boundary): N report committed before M''s first precall => M''s normal guarded path refuses (hard, no abort, no call), TOTAL calls = 1; DB still flags possible_duplicate_inflight because it cannot know M did not call');
-- the "after M's first allow" side cannot be guaranteed by any later check (S-1 gap): it is the AB-5 scenario above (calls = 2, distinct ids) and the real two-session version in concurrency/cp08_phase6_boundary_race.sh
rollback to s_auto;

-- L. persistent Auto stays schedule-denied after an abort; min-gap counts the real send, not the aborted attempt (existing fixtures: persistent window + opt-in) -------------
select pg_temp.abort_n1(:'da') as n1 \gset
select pg_temp.unstop_ch1();
delete from contentpilot_private.sports_auto_publish_windows where workspace_id = :'ws' and project_id = :'proj';
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at, persistent) values (:'ws', :'proj', :'dest', now() - interval '1 hour', 'infinity', true);
update public.cp08_channel_automation set auto_persistent_opt_in = true, window_start_min = 0, window_end_min = 1, days_mask = 0, version = version + 1 where channel_id = :'ch1';
select pg_temp.ok((pg_temp.release(:'da') ->> 'reason') = 'not_scheduled' and pg_temp.st(:'da') like 'held/1/%' and pg_temp.calls() = 0,
  'persistent Auto (opted in) after an abort: the schedule still denies the re-release (not_scheduled), the delivery stays held, 0 calls');
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1440, days_mask = 127, min_gap_minutes = 60, version = version + 1 where channel_id = :'ch1';
select pg_temp.release(:'da') ->> 'result' as rel_l \gset
select pg_temp.w_run(:'da') as ra_l \gset
select pg_temp.nd(1) as dn_l \gset
select pg_temp.ok(:'rel_l' = 'queued' and :'ra_l' = 'done:sent' and pg_temp.calls() = 1 and (pg_temp.release(:'dn_l') ->> 'reason') = 'not_scheduled',
  'min-gap after an abort: the aborted attempt does not start the gap (re-release queued, 1 send), the REAL send does (a second delivery inside 60 min => not_scheduled, calls stay 1)');
rollback to s_auto;

-- K. N-13 (hard 5xx/401 paths already scanned above) and N-14: zero network / model / RSS / real post ---------------------------------------------------------------
-- N-14 honesty: fp_net is a TEST-ONLY counter that no code path increments, so "= 0" alone proves nothing; the real evidence is the static/catalog checks below (no network extension, no pq_/cp08_ function with an HTTP/model reference)
select pg_temp.ok((select sum(n) = 0 from fp_net), 'N-14: test-only harness counters network/llm/rss/real_post are 0 (no harness code increments them; the proof is the catalog + static checks that follow)');
select pg_temp.ok(not exists (select 1 from pg_extension where extname in ('http', 'pg_net', 'dblink', 'postgres_fdw', 'plpython3u', 'plperlu', 'pltclu', 'file_fdw')), 'N-14: no network-capable extension is installed on the disposable database');
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                where n.nspname in ('public', 'contentpilot_private') and p.prokind = 'f' and p.prosrc ~* '(net\.http_|http_(get|post|request)\s*\(|dblink|\mcopy\M[^;]{0,80}\mprogram\M|\mcurl\M|openai|anthropic|api\.telegram)'
                                  and p.proname ~ '^(pq_|cp08_)'),
  'N-14: no pq_*/cp08_* DB function references an HTTP client, dblink, COPY PROGRAM, curl, a model vendor or a provider API');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = pg_my_temp_schema() and p.prosrc ~* '(net\.http_|http_(get|post)\s*\(|dblink|\mcurl\M|openai|anthropic)'), 'N-14: the mock harness itself contains no network/model call');

rollback;
