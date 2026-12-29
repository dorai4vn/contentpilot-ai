\set ON_ERROR_STOP on
-- CP08 phase 4 (design rev. 5 §6.1-6.3, §6.4 G3, §8, §15): real pq_send_authorization, default OFF. Fixture ns c7a on committed CP07 data (after 99ze).
-- Disposable database only; ONE transaction ending in ROLLBACK; scenarios isolated with savepoints. Mock = fixture switches only (send_enabled row, caps, windows), never a real send.
-- Covers (SQL level): P-1/P-2/P-6/P-8, N-1/N-3/N-4/N-5/N-7/N-10/N-12, AT-1..AT-5, FQ-1/FQ-4 (single session), DR-6 (allowlist), C-11 (fault => no allow). Races (C-12/FQ-8) = concurrency/cp08_phase4_authorization.sh.
-- Also: step 5 system-limit recompute, exact-hash approval, G2 read-only release preflight, real pq_begin_send (AT-1..5, P-1/P-2, outer insert failure), private cap read/write/missing/zero.
-- NOT covered here (phase 5/6): precall, abort, late evidence, worker/orchestrator, UI; C-12/FQ-8 5-session races (concurrency suite, separate continuation); non-system profile limits.
-- earlier suites (99v/99z/99zd) restore the EXACT installed hook definition + ACL (captured with pg_get_functiondef) after their test doubles: nothing is re-applied here.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.auth(d uuid) returns text language sql as $$ select contentpilot_private.pq_send_authorization(d) $$;
create function pg_temp.used(kind text) returns integer language sql as $$
  select coalesce(sum(used + reserved), 0)::integer from contentpilot_private.cp08_quota_ledger where scope_kind = kind and dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
-- active revision only: a superseded revision makes the hook return deny:internal (H1 variant_not_active); random-uuid order turned that into a flake
select d.id as dl from public.pq_deliveries d join public.cv_variants v on (v.workspace_id, v.hub_id, v.id) = (d.workspace_id, d.hub_id, d.variant_id) where d.hub_id = :'hub' and d.channel_id = :'ch1' and v.active_revision = d.revision order by d.id limit 1 \gset
select count(*) as n_sent0 from public.pq_deliveries where state in ('sending', 'sent') \gset
select count(*) as n_caps0 from contentpilot_private.cp08_quota_caps \gset
select pg_temp.ok(:n_caps0 = 0, 'fixture: no positive default cap exists before the suite');

-- A. catalog: signature/ACL/search_path preserved, VOLATILE, one allow return, shared advisory key -----------------------------------------------------
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.proconfig = array['search_path=""'] and pg_get_function_result(p.oid) = 'text' and p.prolang = (select oid from pg_language where lanname = 'plpgsql')
    from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'A1 hook: VOLATILE, SECURITY DEFINER, search_path pinned, (uuid) returns text');
select pg_temp.ok((select not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)
    from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'A2 N-12: no API role / PUBLIC can execute the hook (private)');
select pg_temp.ok((select (length(p.prosrc) - length(replace(p.prosrc, 'return ''allow''', ''))) / length('return ''allow''') = 1 and p.prosrc ~ 'pg_advisory_xact_lock_shared\(hashtextextended\(''automation:'''
      and p.prosrc !~* '(service_role|http|net\.)' from pg_proc p where p.oid = 'contentpilot_private.cp08_authorize(uuid,boolean)'::regprocedure), 'A3 exactly ONE return allow; shared advisory automation:<ws><project>; no service_role/network');
select pg_temp.ok((select p.prosrc !~ 'cp08_quota' from pg_proc p where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure) ,
  'A4 begin_send untouched (no quota call), phase 5 precall/abort are asserted in 99zg');
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.proconfig @> array['lock_timeout=3s'] and p.proconfig @> array['search_path=""'] and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
    from pg_proc p where p.oid = 'contentpilot_private.cp08_authorize(uuid,boolean)'::regprocedure), 'A3b finite lock timeout (3s) on the shared implementation, private, VOLATILE');
select pg_temp.ok((select p.prosrc ~ 'cp08_authorize\(p_delivery_id, true\)' and p.provolatile = 'v' and not has_function_privilege('authenticated', p.oid, 'execute') from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure)
    and (select p.prosrc ~ 'cp08_authorize\(p_delivery_id, false\)' and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure),
  'A3c send hook = consume wrapper, release hook = read-only wrapper, both private');
-- DR-6: every deny:<code> literal of the hook is in the design §6.4 G1 table (recoverable or hard)
select pg_temp.ok(not exists (select 1 from (select (regexp_matches(p.prosrc, 'deny:([a-z0-9_]+)', 'g'))[1] c from pg_proc p where p.oid = 'contentpilot_private.cp08_authorize(uuid,boolean)'::regprocedure) t
    where t.c <> all (array['mode_off', 'approval_required', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'quota_exhausted', 'stopped_', 'stop_state_missing', 'membership_changed', 'channel_ineligible', 'profile_limit',
      'image_gate', 'duplicate', 'cp08_off', 'cp08_not_installed', 'internal', 'isolation_level_invalid'])), 'A5 DR-6: every hook deny code is classified in the G1 table');

-- B. default OFF ----------------------------------------------------------------------------------------------------------------------------------
select pg_temp.ok(pg_temp.auth(gen_random_uuid()) = 'deny:cp08_not_installed' and pg_temp.auth(null) = 'deny:cp08_not_installed', 'B1 unknown/NULL delivery => legacy hard deny');
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:cp08_off', 'B2 N-1: no cp08_hub_settings row => deny:cp08_off (default closed)');
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values (:'ws', :'hub', false);
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:cp08_off', 'B3 send_enabled=false => deny:cp08_off');
update contentpilot_private.cp08_hub_settings set send_enabled = true where hub_id = :'hub'; -- disposable fixture switch only

select set_config('cp08.dl', :'dl', false);
-- fixture (disposable): dynamic route, FN12 mode row, explicit caps, participating channel
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:mode_off', 'C1 enabled but no mode row / no channel config => deny:mode_off (absent = Off)');
select set_config('request.jwt.claim.sub', :'owner', false); set role authenticated;
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx') as v0 \gset
reset role;
select destination_id as dest from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj') \gset
-- the committed CP07 HUB is inert (no automation); the disposable fixture lifts that inside this rolled-back transaction only
update public.hubs set inert = false where id = :'hub';
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values (:'ws', :'proj', :'dest', 'semi', 5)
  on conflict (workspace_id, project_id) do update set mode = 'semi', daily_quota = 5, destination_id = excluded.destination_id;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap)
  select :'ws'::uuid, :'hub'::uuid, 'hub', null::text, 50 union all select :'ws'::uuid, :'hub'::uuid, 'platform', d.platform, 50 from public.pq_deliveries d where d.id = :'dl';
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota) values (:'ws', :'hub', :'ch1', true, 'semi', 3)
  on conflict (channel_id) do update set participates = true, configured_mode = 'semi', daily_quota = 3, version = public.cp08_channel_automation.version + 1;
-- diagnostic only (assertion unchanged): the failure message carries the actual hook return and the picked delivery
select pg_temp.auth(:'dl') as c2 \gset
select pg_temp.ok(:'c2' = 'deny:approval_required', 'C2 N-3: Semi without an approved approval => deny:approval_required (got ' || :'c2' || ', delivery ' || :'dl' || ')');

-- D. stops (N-4)
savepoint s_stop;
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:stopped_hub', 'D1 HUB stop => deny:stopped_hub');
rollback to s_stop;
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'channel' and scope_id = :'ch1';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:stopped_channel', 'D2 channel stop => deny:stopped_channel');
rollback to s_stop;
alter table public.cp08_stops disable trigger cp08_stops_no_delete;
delete from public.cp08_stops where scope_kind = 'channel' and scope_id = :'ch1';
alter table public.cp08_stops enable trigger cp08_stops_no_delete;
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:stop_state_missing', 'D3 missing stop row => deny:stop_state_missing (never "no stop")');
rollback to s_stop;

-- approved approval for the delivery's exact (variant, revision, channel, snapshot)
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, r.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id = :'dl'
  returning id as appr \gset
update public.cp08_approvals set status = 'approved', approver_id = :'owner', revision_author_id = :'mgr', decided_at = now() where id = :'appr';

-- E. AT-1 / AT-3 / AT-4 / AT-5: refusals leave NOTHING behind
savepoint s_at;
update contentpilot_private.cp08_quota_caps set daily_cap = 1 where scope_kind = 'hub' and hub_id = :'hub';
insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, hub_id, dubai_day, cap, used) values (:'ws', 'hub', :'hub', (clock_timestamp() at time zone 'Asia/Dubai')::date, 1, 1);
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:quota_exhausted', 'E1 AT-1/AT-3: HUB scope full (channel/FN12 had room) => deny:quota_exhausted');
select pg_temp.ok((select status = 'approved' and consumed_by_delivery is null from public.cp08_approvals where id = :'appr') and pg_temp.used('channel') = 0 and pg_temp.used('fn12_project_day') = 0 and pg_temp.used('platform') = 0
    and not exists (select 1 from contentpilot_private.cp08_quota_events where delivery_id = :'dl') and not exists (select 1 from contentpilot_private.cp08_audit_log where action = 'approval_consumed' and hub_id = :'hub'),
  'E2 AT-1/AT-3: approval still approved, earlier scopes NOT incremented, 0 events, 0 audit');
rollback to s_at;
create function pg_temp.boom() returns trigger language plpgsql as $$ begin raise exception 'injected fault'; end $$;
create trigger boom before update on public.cp08_approvals for each row execute function pg_temp.boom();
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:internal', 'E3 AT-4/C-11: fault after the quota reserve => hard deny:internal, never allow');
drop trigger boom on public.cp08_approvals;
select pg_temp.ok((select status = 'approved' from public.cp08_approvals where id = :'appr') and pg_temp.used('channel') = 0 and pg_temp.used('hub') = 0 and not exists (select 1 from contentpilot_private.cp08_quota_events where delivery_id = :'dl'),
  'E4 AT-4: the fault rolled the quota reserve back too (single subtransaction)');
rollback to s_at;
do $$ begin
  if pg_temp.auth(current_setting('cp08.dl')::uuid) <> 'allow' then raise exception 'ASSERTION FAILED: expected allow'; end if;
  raise exception 'outer_failure';
exception when others then if sqlerrm <> 'outer_failure' then raise; end if;
end $$;
select pg_temp.ok((select status = 'approved' from public.cp08_approvals where id = :'appr') and pg_temp.used('channel') = 0 and not exists (select 1 from contentpilot_private.cp08_quota_events where delivery_id = :'dl'),
  'E5 AT-5: allow followed by an outer failure rolls back quota + consume');
rollback to s_at;

-- F. allow (P-2/P-6/N-16): ONE unit on 4 scopes, approval consumed, audit enum-only
select pg_temp.ok(pg_temp.auth(:'dl') = 'allow', 'F1 P-2: Semi + exact approval + quota => allow');
select pg_temp.ok((select status = 'consumed' and consumed_by_delivery = :'dl' from public.cp08_approvals where id = :'appr')
    and pg_temp.used('channel') = 1 and pg_temp.used('hub') = 1 and pg_temp.used('platform') = 1 and pg_temp.used('fn12_project_day') = 1
    and (select count(*) = 4 from contentpilot_private.cp08_quota_events where delivery_id = :'dl' and attempt_no = (select x.attempt_count + 1 from public.pq_deliveries x where x.id = :'dl') and kind = 'reserved')
    and (select count(*) = 1 and bool_and(contentpilot_private.cp08_detail_ok(detail)) from contentpilot_private.cp08_audit_log where action = 'approval_consumed' and hub_id = :'hub'),
  'F2 P-2/P-6: approval consumed by this delivery, exactly 1 unit on channel/platform/HUB/project-day, 4 exact events, audit canary-free');
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:approval_required' and pg_temp.used('hub') = 1, 'F3 N-3: the consumed approval cannot be reused (and nothing else is charged)');
rollback to s_at;

-- G. min mode + Auto sources (P-8)
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.auth(:'dl') as g1 \gset
select pg_temp.ok(:'g1' = 'allow' and (select status = 'consumed' from public.cp08_approvals where id = :'appr'), 'G1 (got ' || :'g1' || ') effective mode = min(project auto, channel semi) = semi: the approval path ran and consumed it');
rollback to s_at;
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
update public.cp08_channel_automation set configured_mode = 'auto', version = version + 1 where channel_id = :'ch1';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:auto_window_expired', 'G2 Auto without any window => deny:auto_window_expired');
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values (:'ws', :'proj', :'dest', now() - interval '1 hour', now() + interval '2 hours');
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:not_scheduled', 'G2b design §4/§19: a timed window does NOT skip the channel schedule (no schedule configured => deny:not_scheduled)');
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1440, days_mask = 127, version = version + 1 where channel_id = :'ch1';
set session_replication_role = replica;
update public.pq_deliveries set updated_at = now() - interval '2 days' where channel_id = :'ch1' and id <> :'dl';
set session_replication_role = origin;
select pg_temp.auth(:'dl') as g3 \gset
select pg_temp.ok(:'g3' = 'allow' and (select detail ->> 'kind' = 'auto_timed' from contentpilot_private.cp08_audit_log where action = 'quota_reserved' and hub_id = :'hub' order by id desc limit 1),
  'G3 (got ' || :'g3' || ') P-8: Auto with a timed (<= 8 h) window => allow, audit auto_timed (no approval)');
rollback to s_at;
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id, project_id) = (:'ws', :'proj');
update public.cp08_channel_automation set configured_mode = 'auto', version = version + 1 where channel_id = :'ch1';
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at, persistent) values (:'ws', :'proj', :'dest', now() - interval '1 hour', 'infinity', true);
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:auto_not_opted_in', 'G4 P-8: persistent window without the channel opt-in => deny:auto_not_opted_in');
update public.cp08_channel_automation set auto_persistent_opt_in = true, version = version + 1 where channel_id = :'ch1';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:not_scheduled', 'G5 P-8: opted in but no schedule => deny:not_scheduled (persistent never skips the schedule)');
update public.cp08_channel_automation set window_start_min = 0, window_end_min = 1440, days_mask = 127, version = version + 1 where channel_id = :'ch1';
-- the min-gap rule sees the freshly created CP07 fixture deliveries of this channel: age them (fixture only, triggers bypassed inside this rolled-back tx)
set session_replication_role = replica;
update public.pq_deliveries set updated_at = now() - interval '2 days' where channel_id = :'ch1' and id <> :'dl';
set session_replication_role = origin;
select pg_temp.auth(:'dl') as g6 \gset
select pg_temp.ok(:'g6' = 'allow' and (select detail ->> 'kind' = 'auto_persistent' from contentpilot_private.cp08_audit_log where action = 'quota_reserved' and hub_id = :'hub' order by id desc limit 1),
  'G6 (got ' || :'g6' || ') P-8: opt-in + schedule => allow, audit auto_persistent');
rollback to s_at;

-- G7. route (both hooks, fail closed): dynamic route + destination = mode destination; the route's channel is NOT compared to the delivery channel
savepoint s_route;
set session_replication_role = replica; -- fixture-only: the route/mode guard triggers would refuse this state
update contentpilot_private.sports_delivery_routes set route = 'legacy', channel_id = null, destination_id = null where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:channel_ineligible' and contentpilot_private.pq_release_authorization(:'dl') = 'deny:channel_ineligible', 'G7a legacy route never releases (send AND release hooks): deny:channel_ineligible');
rollback to s_route;
set session_replication_role = replica;
delete from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj');
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:channel_ineligible' and contentpilot_private.pq_release_authorization(:'dl') = 'deny:channel_ineligible', 'G7b missing route row => deny:channel_ineligible (both hooks)');
rollback to s_route;
set session_replication_role = replica;
update contentpilot_private.sports_automation_modes set destination_id = gen_random_uuid() where (workspace_id, project_id) = (:'ws', :'proj'); -- FK/guard bypassed (replica) fixture-only
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:channel_ineligible' and contentpilot_private.pq_release_authorization(:'dl') = 'deny:channel_ineligible', 'G7c mode destination != route destination => deny:channel_ineligible (both hooks)');
set session_replication_role = origin;
rollback to s_route;
select pg_temp.ok((select r.channel_id from contentpilot_private.sports_delivery_routes r where (r.workspace_id, r.project_id) = (:'ws', :'proj')) is distinct from :'ch1'::uuid and pg_temp.auth(:'dl') is distinct from 'deny:channel_ineligible',
  'G7d the route channel differs from the delivery channel and that is NOT a deny (multi-channel snapshot, no reselect)');

-- H. eligibility (N-5) and API roles (N-12)
update public.social_channels set enabled = false where id = :'ch1';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:channel_ineligible', 'H1 N-5: disabled channel => deny:channel_ineligible (no fallback channel)');
rollback to s_at;
-- I. step 5 system limits, exact approval hash, G2 read-only preflight, private caps ---------------------------------------------------------------------
select d.platform as dpl, (d.asset_id is not null) as dimg, case d.platform when 'telegram' then case when d.asset_id is not null then 1024 else 4096 end when 'discord' then 2000 else 60000 end as lim from public.pq_deliveries d where d.id = :'dl' \gset
select pg_temp.ok(:lim <= 3999, 'I0 fixture: the delivery platform has a limit testable inside the 4000-char revision column (' || :'dpl' || ' ' || :lim || ')');
select d.workspace_id as dws, d.variant_id as dvar, d.revision as drev from public.pq_deliveries d where d.id = :'dl' \gset
create function pg_temp.rel(d uuid) returns text language sql as $$ select contentpilot_private.pq_release_authorization(d) $$;
savepoint s_i;
set session_replication_role = replica; -- fixture-only: revision rows are immutable by trigger
update public.cv_variant_revisions set rendered_text = repeat('a', :lim + 1), content_sha256 = encode(sha256(convert_to(repeat('a', :lim + 1), 'UTF8')), 'hex') where (variant_id, revision) = (:'dvar', :drev);
set session_replication_role = origin;
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:profile_limit' and pg_temp.used('hub') = 0 and (select status = 'approved' from public.cp08_approvals where id = :'appr'), 'I1 step 5: revision one UTF-16 unit over the system limit => deny:profile_limit, nothing written');
rollback to s_i;
set session_replication_role = replica;
update public.cv_variant_revisions set rendered_text = repeat('a', :lim), content_sha256 = encode(sha256(convert_to(repeat('a', :lim), 'UTF8')), 'hex') where (variant_id, revision) = (:'dvar', :drev);
set session_replication_role = origin;
select pg_temp.ok(pg_temp.auth(:'dl') <> 'deny:profile_limit', 'I2 step 5: exactly the limit passes step 5 (boundary)');
rollback to s_i;
set session_replication_role = replica;
update public.cv_variant_revisions set rendered_text = repeat(chr(128512), :lim / 2 + 1), content_sha256 = encode(sha256(convert_to(repeat(chr(128512), :lim / 2 + 1), 'UTF8')), 'hex') where (variant_id, revision) = (:'dvar', :drev);
set session_replication_role = origin;
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:profile_limit', 'I3 step 5 counts UTF-16 units (astral characters count twice), not code points');
rollback to s_i;
set session_replication_role = replica;
update public.cp08_approvals set content_sha256 = repeat('0', 64) where id = :'appr';
set session_replication_role = origin;
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:approval_required' and pg_temp.used('hub') = 0 and (select status = 'approved' from public.cp08_approvals where id = :'appr'), 'I4 approval whose content hash differs from the revision => deny:approval_required, approval untouched');
rollback to s_i;
-- G2 preflight: same checks, ZERO writes
select count(*) as n_aud0 from contentpilot_private.cp08_audit_log \gset
select pg_temp.ok(pg_temp.rel((:'dl')::uuid) = 'allow' and pg_temp.rel(gen_random_uuid()) = 'deny:cp08_not_installed', 'I5 G2 preflight: exact approval => allow; unknown delivery => legacy hard deny');
select pg_temp.ok((select status = 'approved' and consumed_by_delivery is null from public.cp08_approvals where id = :'appr') and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0
    and not exists (select 1 from contentpilot_private.cp08_quota_events where delivery_id = :'dl') and (select count(*) = :n_aud0 from contentpilot_private.cp08_audit_log), 'I6 G2 preflight consumed nothing, reserved nothing, audited nothing');
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';
select pg_temp.ok(pg_temp.rel((:'dl')::uuid) = 'deny:stopped_hub', 'I7 G2 preflight honours stops');
rollback to s_i;
update public.cp08_approvals set status = 'revoked' where id = :'appr';
select pg_temp.ok(pg_temp.rel((:'dl')::uuid) = 'deny:approval_required', 'I8 G2 preflight: no live approval => deny:approval_required');
rollback to s_i;
update contentpilot_private.cp08_hub_settings set send_enabled = false where hub_id = :'hub';
select pg_temp.ok(pg_temp.rel((:'dl')::uuid) = 'deny:cp08_off', 'I9 G2 preflight: gate off => deny:cp08_off');
rollback to s_i;
-- private caps: unreachable by API roles; missing / zero cap fails closed with no write (OD-4)
select pg_temp.ok(not has_table_privilege('authenticated', 'contentpilot_private.cp08_quota_caps', 'select') and not has_table_privilege('authenticated', 'contentpilot_private.cp08_quota_caps', 'insert')
    and not has_table_privilege('anon', 'contentpilot_private.cp08_quota_caps', 'select') and not has_table_privilege('service_role', 'contentpilot_private.cp08_quota_caps', 'update'), 'I10 caps table: no API-role read or write');
delete from contentpilot_private.cp08_quota_caps where scope_kind = 'hub' and hub_id = :'hub';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:quota_exhausted' and pg_temp.used('channel') = 0 and (select status = 'approved' from public.cp08_approvals where id = :'appr'), 'I11 missing HUB cap => deny:quota_exhausted, no write');
rollback to s_i;
delete from contentpilot_private.cp08_quota_caps where scope_kind = 'platform' and hub_id = :'hub';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:quota_exhausted' and pg_temp.used('hub') = 0, 'I12 missing platform cap => deny:quota_exhausted, no write');
rollback to s_i;
update contentpilot_private.cp08_quota_caps set daily_cap = 0 where hub_id = :'hub' and scope_kind = 'platform';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:quota_exhausted' and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0, 'I13 zero cap => deny:quota_exhausted, no write');
rollback to s_i;

-- J. real public.pq_begin_send with the real hook (AT-1..AT-5, P-1/P-2) --------------------------------------------------------------------------------
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
select :'ws', k.kind, k.key, 1000, 1000, 1000 from (values ('channel', :'ch1'), ('bot', :'ch1'), ('platform', :'dpl')) k (kind, key)
on conflict (workspace_id, scope_kind, scope_key) do update set tokens = 1000, capacity = 1000, refill_per_sec = 1000, updated_at = now();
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
select set_config('c08p.ws', :'ws', false);
create function pg_temp.bs(e integer) returns jsonb security definer language plpgsql as $$
declare d uuid := pg_temp.nd(e); t text := pg_temp.claim(d);
begin
  perform set_config('cp08.cur', d::text, false);
  return public.pq_begin_send(d, split_part(t, ' ', 1)::uuid, split_part(t, ' ', 2)::bigint);
end $$;
create function pg_temp.cur_state() returns text language sql security definer as $$ select state || '/' || attempt_count || '/' || coalesce(held_reason, '-') from public.pq_deliveries where id = current_setting('cp08.cur')::uuid $$;
create function pg_temp.n_att() returns integer language sql security definer as $$ select count(*)::integer from public.pq_delivery_attempts where delivery_id = current_setting('cp08.cur')::uuid $$;
savepoint s_j;
-- AT-1/AT-3 via begin_send: HUB scope full => recoverable held(quota_exhausted), committed audit, nothing consumed
update contentpilot_private.cp08_quota_caps set daily_cap = 0 where scope_kind = 'hub' and hub_id = :'hub';
select pg_temp.bs(90001) ->> 'reason' as j1 \gset
select pg_temp.ok(:'j1' = 'quota_exhausted' and pg_temp.cur_state() = 'held/0/quota_exhausted' and pg_temp.n_att() = 0 and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0
    and (select status = 'approved' from public.cp08_approvals where id = :'appr') and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_send_denied' and detail ->> 'delivery_id' = current_setting('cp08.cur') and detail ->> 'code' = 'quota_exhausted'),
  'J1 AT-1/AT-3: quota deny via begin_send => held(quota_exhausted) + audit, 0 attempt, approval still approved, 0 counters');
rollback to s_j;
-- step 5 via begin_send
set session_replication_role = replica;
update public.cv_variant_revisions set rendered_text = repeat('a', :lim + 1), content_sha256 = encode(sha256(convert_to(repeat('a', :lim + 1), 'UTF8')), 'hex') where (variant_id, revision) = (:'dvar', :drev);
set session_replication_role = origin;
select pg_temp.bs(90002) ->> 'reason' as j2 \gset
select pg_temp.ok(:'j2' = 'profile_limit' and pg_temp.cur_state() = 'held/0/profile_limit' and pg_temp.n_att() = 0, 'J2 profile_limit via begin_send => recoverable held, no attempt');
rollback to s_j;
-- P-1/P-2: allow => sending + 1 attempt + approval consumed + 4 quota units + audit, in one transaction
select pg_temp.bs(90003) ->> 'result' as j3 \gset
select pg_temp.ok(:'j3' = 'sending' and pg_temp.cur_state() = 'sending/1/-' and pg_temp.n_att() = 1 and (select status = 'consumed' and consumed_by_delivery = current_setting('cp08.cur')::uuid from public.cp08_approvals where id = :'appr')
    and pg_temp.used('hub') = 1 and pg_temp.used('channel') = 1 and pg_temp.used('platform') = 1 and pg_temp.used('fn12_project_day') = 1
    and (select count(*) = 4 from contentpilot_private.cp08_quota_events where delivery_id = current_setting('cp08.cur')::uuid and attempt_no = 1 and kind = 'reserved'),
  'J3 P-1/P-2: allow => sending, attempt 1, approval consumed, exactly 1 unit on 4 scopes with 4 events');
rollback to s_j;
-- AT-5: allow, then the attempt insert fails => the whole begin_send transaction (incl. consume + quota) rolls back; nothing persists
create function pg_temp.boom2() returns trigger language plpgsql as $$ begin raise exception 'injected outer fault'; end $$;
create trigger boom2 before insert on public.pq_delivery_attempts for each row execute function pg_temp.boom2();
select pg_temp.nd(90004) as j4d \gset
select pg_temp.claim(:'j4d') as j4t \gset
select set_config('cp08.cur', :'j4d', false), set_config('cp08.tok', :'j4t', false);
do $$ begin perform public.pq_begin_send(current_setting('cp08.cur')::uuid, split_part(current_setting('cp08.tok'), ' ', 1)::uuid, split_part(current_setting('cp08.tok'), ' ', 2)::bigint); raise exception 'ASSERTION FAILED: begin_send survived the injected fault'; exception when others then if sqlerrm not like '%injected outer fault%' then raise; end if; end $$;
drop trigger boom2 on public.pq_delivery_attempts;
select pg_temp.ok((select status = 'approved' and consumed_by_delivery is null from public.cp08_approvals where id = :'appr') and pg_temp.used('hub') = 0 and pg_temp.used('channel') = 0
    and not exists (select 1 from contentpilot_private.cp08_quota_events where delivery_id = current_setting('cp08.cur')::uuid) and pg_temp.n_att() = 0 and pg_temp.cur_state() = 'leased/0/-', 'J4 AT-5: outer insert failure after allow rolled back consume + quota');
rollback to s_j;
-- gate off is HARD through begin_send (CP714, 0 writes), the legacy behaviour
update contentpilot_private.cp08_hub_settings set send_enabled = false where hub_id = :'hub';
do $$ begin perform pg_temp.bs(90005); raise exception 'ASSERTION FAILED: begin_send did not raise'; exception when sqlstate 'CP714' then null; end $$;
rollback to s_j;
select set_config('request.jwt.claim.sub', :'owner', false);

set role authenticated;
do $$ begin perform contentpilot_private.cp08_quota_reserve(current_setting('cp08.dl')::uuid, 7); raise exception 'ASSERTION FAILED: reserve callable'; exception when insufficient_privilege then null; end $$;
reset role;
select pg_temp.ok((select count(*) = :n_sent0 from public.pq_deliveries where state in ('sending', 'sent')), 'Z1 no send happened (hook only returns text; no provider/network)');
rollback;
