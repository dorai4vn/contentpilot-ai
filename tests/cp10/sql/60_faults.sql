-- Stage D fault matrix F1-F7 on real RPCs. Setup DML only on pq_config rows of the fresh c10 workspace. Needs the variables set by stage_d.mjs (ws/owner/mgr/worker + ws2/.. + 1-suffixed copies) and items 1..8, 901, 902, 903.
\set pmode auto
-- Earlier cases leave leases on purpose (F1 re-claim, F2b retry in 'sending', F3 requeue). Defaults inflight_hub=2 / inflight_platform=4 would then starve later cases (F4 item 6 never claimed), so the fault workspace lifts the ceilings (setup DML on pq_config, like lease_leased_s). Caps under test are quota/stop/approval, not in-flight.
reset role;
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'inflight_hub', 8), (:'ws', 'inflight_platform', 16) on conflict (workspace_id, key) do update set value = excluded.value;
-- ===== F1 crash / lease expiry (lease_leased_s=1 BEFORE claim, setup DML; pq_cfg reads it) =====
reset role;
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'lease_leased_s', 1) on conflict (workspace_id, key) do update set value = 1;
\set pn 1
\i :dir/45_up.sql
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_claim(:'ws'); reset role;
select d as "dF1", tok as "tok1", fence as "fen1" from items where n = 1 \gset
select pg_temp.ok(:'tok1' <> '' and :'dF1' <> '', 'F1 delivery claimed with a 1 s lease');
select pg_sleep(2);
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_expire_leases(:'ws') ->> 'requeued' as "rq" \gset
select pg_temp.ok(:'rq'::int >= 1, 'F1 pq_expire_leases requeued the expired lease (requeued=' || :'rq' || ')');
select pg_temp.w_claim_has(:'ws', :'dF1') as "re1" \gset
reset role;
select tok as "tok2", fence as "fen2" from items where n = 1 \gset
select pg_temp.ok(:'re1'::boolean and :'fen2'::bigint > :'fen1'::bigint and :'tok2' <> :'tok1', 'F1 reclaim bumped the fence (' || :'fen1' || ' -> ' || :'fen2' || ')');
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.denied(format($q$select public.pq_begin_send(%L::uuid, %L::uuid, %s)$q$, :'dF1', :'tok1', :'fen1'), 'CP710', 'F1 old token refused by pq_begin_send (CP710)');
select pg_temp.denied(format($q$select public.pq_finish_delivery(%L::uuid, %L::uuid, %s, 'sent', 'mock-x', null)$q$, :'dF1', :'tok1', :'fen1'), 'CP710', 'F1 old token refused by pq_finish_delivery (CP710)');
reset role;
select pg_temp.ok(pg_temp.mock_n(:'dF1') <= 1 and (select count(*) <= 1 from contentpilot_private.cp08_quota_ledger l where l.hub_id = (select hub from items where n = 1) and l.scope_kind = 'channel' and l.used > 1), 'F1 MOCK <= 1 for the delivery, no channel ledger above 1');
delete from contentpilot_private.pq_config where workspace_id = :'ws' and key = 'lease_leased_s';
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'lease_leased_s', 120);

-- ===== F2a 429 without the provider flag: unknown, never resent =====
\set pn 2
\i :dir/45_up.sql
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_claim(:'ws'); select pg_temp.w_begin(2); select pg_temp.w_pre(2); reset role;
select pg_temp.mock_publish(2) where (select pc = 'allow' from items where n = 2);
select d as "d2", tok as "t2", fence as "f2" from items where n = 2 \gset
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_finish_delivery(:'d2', :'t2', :'f2'::bigint, 'rate_limited', null, 'http_429', 5) ->> 'state' as "st2" \gset
select pg_temp.w_claim_has(:'ws', :'d2') as "c2" \gset
reset role;
select pg_temp.ok(:'st2' = 'outcome_unknown' and not :'c2'::boolean and pg_temp.mock_n(:'d2') = 1, 'F2a 429 without flag => outcome_unknown, not claimable, MOCK stays 1 (state ' || :'st2' || ')');

-- ===== F2b 429 with provider_429_rejects_telegram=1: retry not before retry_after =====
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'provider_429_rejects_telegram', 1) on conflict (workspace_id, key) do update set value = 1;
\set pn 3
-- one attempt = one quota unit (CP08 phase 3), so the retry after the 429 needs a second unit on this channel (else held:quota_exhausted)
select i.ch as "ch3", (select a.version from public.cp08_channel_automation a where a.channel_id = i.ch) as "v3" from items i where i.n = 3 \gset
set role authenticated; select pg_temp.as_user(case when :'pmode' = 'auto' then :'owner' else :'mgr' end);
select public.cp08_set_channel_automation(:'ch3', :'v3'::integer, (case when :'pmode' = 'auto'
  then '{"participates":true,"configured_mode":"auto","auto_persistent_opt_in":true,"window_start_min":0,"window_end_min":1440,"days_mask":127,"daily_quota":2}'
  else '{"participates":true,"configured_mode":"semi","daily_quota":2}' end)::jsonb);
reset role;
\i :dir/45_up.sql
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_claim(:'ws'); select pg_temp.w_begin(3); select pg_temp.w_pre(3); reset role;
select pg_temp.mock_publish(3) where (select pc = 'allow' from items where n = 3);
select d as "d3", tok as "t3", fence as "f3" from items where n = 3 \gset
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_finish_delivery(:'d3', :'t3', :'f3'::bigint, 'rate_limited', null, 'http_429', 3) ->> 'state' as "st3" \gset
select pg_temp.w_claim_has(:'ws', :'d3') as "early3" \gset
-- 429 requeue delay = greatest(retry_after, 5 + random()*25) s on attempt 1 (pq_finish_delivery): sleep until the stored next_attempt_at (+0.5 s), never a fixed 4 s
reset role; -- read next_attempt_at as superuser (RLS hides the row from the worker role)
select pg_sleep(least(31, greatest(0, extract(epoch from next_attempt_at - clock_timestamp()) + 0.5))) from public.pq_deliveries where id = :'d3';
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.w_claim_has(:'ws', :'d3') as "late3" \gset
select pg_temp.w_begin(3) where :'late3'::boolean;
reset role;
select pg_temp.ok(:'st3' = 'queued' and not :'early3'::boolean and :'late3'::boolean, 'F2b 429 with flag => queued, not claimable before retry_after, claimable after (state ' || :'st3' || ')');
select pg_temp.ok((select count(*) = 2 from public.pq_delivery_attempts where delivery_id = :'d3') and pg_temp.mock_n(:'d3') = 1, 'F2b exactly one extra attempt row, MOCK still 1 (no duplicate send)');
delete from contentpilot_private.pq_config where workspace_id = :'ws' and key = 'provider_429_rejects_telegram';

-- ===== F3 uncertain outcome never resent; only explicit reconcile/requeue re-enters =====
\set pn 4
\i :dir/45_up.sql
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_claim(:'ws'); select pg_temp.w_begin(4); select pg_temp.w_pre(4); reset role;
select pg_temp.mock_publish(4) where (select pc = 'allow' from items where n = 4);
select d as "d4", tok as "t4", fence as "f4" from items where n = 4 \gset
set role authenticated; select pg_temp.as_user(:'worker');
select public.pq_finish_delivery(:'d4', :'t4', :'f4'::bigint, 'unknown', null, 'unknown') ->> 'state' as "st4" \gset
select pg_temp.w_claim_has(:'ws', :'d4') as "c4a" \gset
select pg_temp.as_user(:'mgr');
select public.pq_release(:'d4') ->> 'result' as "rel4" \gset
select pg_temp.as_user(:'worker');
select public.pq_expire_leases(:'ws');
select pg_temp.w_claim_has(:'ws', :'d4') as "c4b" \gset
reset role;
select pg_temp.ok(:'st4' = 'outcome_unknown' and not :'c4a'::boolean and not :'c4b'::boolean and pg_temp.mock_n(:'d4') = 1
  and (select state = 'outcome_unknown' from public.pq_deliveries where id = :'d4'), 'F3 unknown never re-enters via claim/release (' || :'rel4' || ')/expire; MOCK stays 1');
set role authenticated; select pg_temp.as_user(:'mgr');
select public.pq_reconcile_delivery(:'d4', 'needs_manual') ->> 'result' as "rc4" \gset
select pg_temp.as_user(:'worker'); select pg_temp.w_claim_has(:'ws', :'d4') as "c4c" \gset
select pg_temp.as_user(:'owner'); select public.pq_reconcile_delivery(:'d4', 'requeue') ->> 'result' as "rq4" \gset
reset role;
select pg_temp.ok(not :'c4c'::boolean and pg_temp.mock_n(:'d4') = 1, 'F3 needs_manual not claimable; explicit Owner requeue = ' || :'rq4' || '; still exactly 1 MOCK');

-- ===== F4 stop set: channel scope isolates, hub scope denies; clear lifts =====
select ch as "ch5" from items where n = 5 \gset
select version as "v5" from public.cp08_stops where scope_kind = 'channel' and scope_id = :'ch5' \gset
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_set_stop('channel', :'ch5', :'v5'::int, 'incident') ->> 'result' as "ss5" \gset
reset role;
select pg_temp.ok(:'ss5' = 'stopped', 'F4 channel stop set (' || :'ss5' || ')');
\set pn 5
\i :dir/45_up.sql
\i :dir/50_path.sql
\set pn 6
\i :dir/45_up.sql
\i :dir/50_path.sql
select pg_temp.ok((select mock = 0 and fin is null from items where n = 5), 'F4 stopped channel: zero MOCK (bs=' || coalesce((select bs from items where n = 5), '-') || ' pc=' || coalesce((select pc from items where n = 5), '-') || ')');
select pg_temp.ok((select mock = 1 and fin like 'settled:%' from items where n = 6), 'F4 unaffected sibling channel still follows the normal path (sent)');
set role authenticated; select pg_temp.as_user(:'mgr');
select public.cp08_clear_stop('channel', :'ch5', :'v5'::int + 1) ->> 'result' as "cs5" \gset
select coalesce(public.cp08_effective_stop(:'ch5') ->> 'code', '') as "es5" \gset
reset role;
select pg_temp.ok(:'cs5' = 'cleared' and :'es5' = '', 'F4 channel stop cleared; effective stop none');
select hub as "hub7", ch as "ch7" from items where n = 7 \gset
select version as "v7" from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub7' \gset
set role authenticated; select pg_temp.as_user(:'mgr'); select public.cp08_set_stop('hub', :'hub7', :'v7'::int, 'incident') ->> 'result' as "hs7" \gset
reset role;
\set pn 7
\i :dir/45_up.sql
\i :dir/50_path.sql
select pg_temp.ok(:'hs7' = 'stopped' and (select mock = 0 and fin is null from items where n = 7), 'F4 hub stop: zero MOCK (bs=' || coalesce((select bs from items where n = 7), '-') || ' pc=' || coalesce((select pc from items where n = 7), '-') || ')');
set role authenticated; select pg_temp.as_user(:'owner');
select public.cp08_clear_stop('hub', :'hub7', :'v7'::int + 1) ->> 'result' as "hc7" \gset
select coalesce(public.cp08_effective_stop(:'ch7') ->> 'code', '') as "he7" \gset
reset role;
select pg_temp.ok(:'hc7' = 'cleared' and :'he7' = '', 'F4 hub stop cleared by the Owner; effective stop none');

-- ===== F5 stale approval after a revision change (Semi hub) =====
\set pn 901
\set pmode semi
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_enq(901);
select pg_temp.as_user(:'mgr'); select pg_temp.w_req(901); select pg_temp.w_appr(901);
reset role;
select pg_temp.ok((select appr like 'approved%' from items where n = 901), 'F5 exact-version approval granted before the revision change (' || (select appr from items where n = 901) || ')');
select var as "var901" from items where n = 901 \gset
-- real revision change (as 99zd pg_temp.bump): new revision 2 + asset binding, then the real CP06 pointer writer moves active_revision 1 -> 2.
-- psql variables are not expanded inside $$ bodies, so the variant id goes through a session GUC.
select set_config('c10.var901', :'var901', false);
do $r$ declare vr uuid := current_setting('c10.var901')::uuid; r public.cv_variant_revisions; t text := 'c10 f5 revision 2';
begin
  select * into r from public.cv_variant_revisions where variant_id = vr and revision = 1;
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
  values (r.workspace_id, r.hub_id, vr, 2, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, 'human_edit', t, '[]'::jsonb, encode(sha256(convert_to(t, 'UTF8')), 'hex'), r.qc_code_version);
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
    select b.workspace_id, b.hub_id, vr, 2, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id = vr and b.revision = 1;
  perform contentpilot_private.cv_set_active_revision(vr, (select pointer_seq from public.cv_variants where id = vr), 2);
end $r$;
select pg_temp.ok((select active_revision = 2 from public.cv_variants where id = :'var901'), 'F5 active_revision moved 1 -> 2');
set role authenticated; select pg_temp.as_user(:'worker'); -- pq_supersede_revision is a delivery-worker RPC (can_run_delivery_worker)
select public.pq_supersede_revision(:'var901') ::text as "sup901" \gset
select pg_temp.as_user(:'mgr');
-- a stale approval is refused by pq_release with an exception (release_denied): record it instead of aborting the script
do $$ begin perform pg_temp.w_rel(901); exception when others then update items set rel = 'raised:' || sqlerrm where n = 901; end $$;
reset role;
select 'F5 supersede=' || :'sup901' || ' release=' || coalesce((select rel from items where n = 901), '-') as m \gset
select pg_temp.info(:'m');
\i :dir/50_path.sql
select pg_temp.ok((select rel like 'raised:release_denied%' from items where n = 901), 'F5 release of the stale approval refused (' || coalesce((select rel from items where n = 901), '-') || ')');
select pg_temp.ok((select mock = 0 and fin is null from items where n = 901), 'F5 stale approval: zero MOCK (bs=' || coalesce((select bs from items where n = 901), '-') || ' pc=' || coalesce((select pc from items where n = 901), '-') || ')');
\set pmode auto

-- ===== F6 missing cap: HUB/platform cap rows absent (fixture hub 902 built with :nocap=1) =====
\set pn 902
\i :dir/45_up.sql
\i :dir/50_path.sql
select pg_temp.ok((select mock = 0 and fin is null from items where n = 902), 'F6 missing cap denied before MOCK; DB returned bs=' || coalesce((select bs from items where n = 902), '-') || ' pc=' || coalesce((select pc from items where n = 902), '-'));

-- ===== F7 real cross-tenant: W2 has its own HUB/identities; every cross call refused; W2 own item succeeds =====
\set ws :ws2
\set owner :owner2
\set mgr :mgr2
\set worker :worker2
\set pn 903
\i :dir/45_up.sql
\i :dir/50_path.sql
select pg_temp.ok((select mock = 1 and fin like 'settled:%' from items where n = 903), 'F7 W2 own item succeeds with its own caps (sent)');
select d as "d903", hub as "hub903" from items where n = 903 \gset
select d as "d2x" from items where n = 2 \gset
\set ws :ws1
\set owner :owner1
\set mgr :mgr1
\set worker :worker1
set role authenticated; select pg_temp.as_user(:'worker1');
select pg_temp.denied(format($q$select public.pq_claim_deliveries(%L, 1)$q$, :'ws2'), '42501', 'F7 W1 worker cannot claim in W2');
select pg_temp.ok((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws2'::uuid), 'F7 W1 reads no W2 delivery row');
select pg_temp.as_user(:'mgr1');
select pg_temp.denied(format($q$select public.pq_release(%L::uuid)$q$, :'d903'), '42501', 'F7 W1 manager cannot release a W2 delivery');
select pg_temp.as_user(:'owner1');
select pg_temp.denied(format($q$select public.cp08_set_stop('hub', %L::uuid, 1, 'incident')$q$, :'hub903'), '42501', 'F7 W1 owner cannot stop a W2 HUB');
select pg_temp.as_user(:'worker2');
select pg_temp.denied(format($q$select public.pq_claim_deliveries(%L, 1)$q$, :'ws1'), '42501', 'F7 W2 worker cannot claim in W1');
select pg_temp.as_user(:'mgr2');
select pg_temp.denied(format($q$select public.pq_release(%L::uuid)$q$, :'d2x'), '42501', 'F7 W2 manager cannot release a W1 delivery');
reset role;
select pg_temp.ok((select coalesce(sum(used), 0) = 1 from contentpilot_private.cp08_quota_ledger where hub_id = :'hub903' and scope_kind = 'hub'), 'F7 W2 HUB ledger independent (used = 1)');
