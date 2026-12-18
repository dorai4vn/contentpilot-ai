\set ON_ERROR_STOP on
-- CP08 phase 4 (design rev. 5 §6.1-6.3, §6.4 G3, §8, §15): real pq_send_authorization, default OFF. Fixture ns c7a on committed CP07 data (after 99ze).
-- Disposable database only; ONE transaction ending in ROLLBACK; scenarios isolated with savepoints. Mock = fixture switches only (send_enabled row, caps, windows), never a real send.
-- Covers (SQL level): P-1/P-2/P-6/P-8, N-1/N-3/N-4/N-5/N-7/N-10/N-12, AT-1..AT-5, FQ-1/FQ-4 (single session), DR-6 (allowlist), C-11 (fault => no allow). Races (C-12/FQ-8) = concurrency/cp08_phase4_authorization.sh.
-- NOT covered here (phase 5/6): precall, abort, late evidence, worker/orchestrator, UI; pq_release preflight (release hook stays the exact stub); profile-limit step 5.
-- earlier suites (99v/99z/99zd) restore the DENY stub text for their own assertions: re-apply the phase-4 migration (CREATE OR REPLACE, idempotent) to test the shipped hook
\ir ../../supabase/migrations/20261220090000_cp08_phase4_send_authorization.sql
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
select d.id as dl from public.pq_deliveries d where d.hub_id = :'hub' and d.channel_id = :'ch1' order by d.id limit 1 \gset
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
      and p.prosrc !~* '(service_role|http|net\.)' from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure), 'A3 exactly ONE return allow; shared advisory automation:<ws><project>; no service_role/network');
select pg_temp.ok((select p.prosrc !~ 'cp08_quota' from pg_proc p where p.oid = 'public.pq_begin_send(uuid,uuid,bigint)'::regprocedure) and not exists (select 1 from pg_proc p where p.proname ~ '^(pq_abort|cp08_precall)'),
  'A4 begin_send untouched (no quota call), no precall/abort function (phase 5)');
-- DR-6: every deny:<code> literal of the hook is in the design §6.4 G1 table (recoverable or hard)
select pg_temp.ok(not exists (select 1 from (select (regexp_matches(p.prosrc, 'deny:([a-z0-9_]+)', 'g'))[1] c from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure) t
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
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:approval_required', 'C2 N-3: Semi without an approved approval => deny:approval_required');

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

-- H. eligibility (N-5) and API roles (N-12)
update public.social_channels set enabled = false where id = :'ch1';
select pg_temp.ok(pg_temp.auth(:'dl') = 'deny:channel_ineligible', 'H1 N-5: disabled channel => deny:channel_ineligible (no fallback channel)');
rollback to s_at;
set role authenticated;
do $$ begin perform contentpilot_private.cp08_quota_reserve(current_setting('cp08.dl')::uuid, 7); raise exception 'ASSERTION FAILED: reserve callable'; exception when insufficient_privilege then null; end $$;
reset role;
select pg_temp.ok((select count(*) = :n_sent0 from public.pq_deliveries where state in ('sending', 'sent')), 'Z1 no send happened (hook only returns text; no provider/network)');
rollback;
