\set ON_ERROR_STOP on
-- CP09 checkpoint B: public.cp09_delivery_analytics (additive, SELECT-only, SECURITY DEFINER because authenticated has no grant on pq_deliveries). Fixture ns c7a on committed CP07 data (after 99zj).
-- Disposable database only; ONE transaction ending in ROLLBACK; inert fixtures only (no send, no network, no provider). Fixture events live in 2031-03-10..12 (Asia/Dubai) so committed rows never enter the window.
-- Guards of pq_deliveries / pq_delivery_attempts / cp08_approvals are disabled INSIDE this rolled-back transaction only, to model states (dead, needs_manual, consumed approval) the real workers cannot reach offline.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.denied(stmt text, expected text, m text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', m;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', m, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
-- RPC as the CURRENT role/user for the fixture HUB: (from, to, platform, channel, page)
create function pg_temp.r(f text, t text, plat text default null, ch uuid default null, pg integer default 1) returns jsonb language sql as $$
  select public.cp09_delivery_analytics(current_setting('cp09t.ws')::uuid, current_setting('cp09t.hub')::uuid, f::date, t::date, plat, ch, pg) $$;
create function pg_temp.w() returns jsonb language sql as $$ select pg_temp.r('2031-03-10', '2031-03-12') $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select set_config('cp09t.ws', :'ws', false), set_config('cp09t.hub', :'hub', false);

-- fixture --------------------------------------------------------------------------------------------------------------------------------
alter table public.pq_deliveries disable trigger pq_deliveries_guard;
alter table public.pq_delivery_attempts disable trigger pq_delivery_attempts_guard;
alter table public.cp08_approvals disable trigger cp08_approvals_guard;
create temp table tpl as select distinct on (channel_id) * from public.pq_deliveries where hub_id = :'hub' order by channel_id, created_at, id;
select pg_temp.ok((select count(*) = 2 from tpl), 'fixture: two committed channels with CP07 deliveries to clone FK-valid rows from');
select channel_id as cha from tpl order by channel_id limit 1 \gset
select channel_id as chb from tpl order by channel_id desc limit 1 \gset
create temp table fx (k text primary key, id uuid not null);
grant select on fx to authenticated;
create function pg_temp.mk(k text, ch uuid, epoch integer, st text, done text default null) returns void language plpgsql as $$
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version,
                                    state, attempt_count, external_post_id, completed_at, idempotency_key)
    select t.workspace_id, t.hub_id, t.story_id, t.channel_id, t.platform, t.variant_id, epoch, t.revision, t.snapshot_id, t.asset_id, t.spec_key, t.credential_version,
           st, 3, case when st in ('sent', 'reconciled_sent') then 'fx-' || k end, done::timestamptz,
           encode(sha256(convert_to(t.workspace_id::text || '|' || t.hub_id::text || '|' || t.story_id::text || '|' || t.channel_id::text || '|' || epoch::text, 'UTF8')), 'hex')
      from tpl t where t.channel_id = ch;
  insert into fx select k, d.id from public.pq_deliveries d join tpl t on t.channel_id = d.channel_id and t.story_id = d.story_id where d.repost_epoch = epoch and d.channel_id = ch;
end $$;
create function pg_temp.att(dk text, n integer, started text, o text) returns void language sql as $$
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision, started_at, outcome)
    select d.workspace_id, d.hub_id, d.id, n, d.variant_id, d.revision, started::timestamptz, o from public.pq_deliveries d join fx on fx.id = d.id where fx.k = dk $$;
select pg_temp.mk('d1', :'cha', 1001, 'sent', '2031-03-10 00:00:00+04');           -- Dubai window start: IN
select pg_temp.mk('d2', :'cha', 1002, 'reconciled_sent', '2031-03-11 12:00:00+04'); -- IN
select pg_temp.mk('d3', :'cha', 1003, 'sent', '2031-03-09 23:59:59+04');           -- 1 s before: OUT
select pg_temp.mk('d4', :'cha', 1004, 'sent', '2031-03-13 00:00:00+04');           -- window end (exclusive): OUT
select pg_temp.mk('d5', :'cha', 1005, 'sent', '2031-03-12 23:59:59+04');           -- last second: IN (Semi: consumed approval)
select pg_temp.mk('d6', :'chb', 1006, 'needs_manual');
select pg_temp.mk('d7', :'chb', 1007, 'dead');
select pg_temp.mk('d8', :'chb', 1008, 'outcome_unknown');
select pg_temp.mk('d9', :'chb', 1009, 'cancelled', '2031-03-11 09:00:00+04');
select pg_temp.mk('d10', :'chb', 1010, 'sent', '2031-03-11 10:00:00+04');
select pg_temp.att('d1', 1, '2031-03-10 01:00:00+04', 'rate_limited'); select pg_temp.att('d1', 2, '2031-03-10 02:00:00+04', 'transient_prelive'); select pg_temp.att('d1', 3, '2031-03-10 03:00:00+04', 'sent');
select pg_temp.att('d2', 1, '2031-03-11 11:00:00+04', 'unknown');
select pg_temp.att('d3', 1, '2031-03-09 23:59:59+04', 'sent');
select pg_temp.att('d6', 1, '2031-03-11 08:00:00+04', 'unknown');
insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, dead_at, resolution)
  select d.workspace_id, d.hub_id, d.id, 'fx_reason', '2031-03-11 13:00:00+04'::timestamptz, 'requeued' from public.pq_deliveries d join fx on fx.id = d.id where fx.k = 'd7'
  union all select d.workspace_id, d.hub_id, d.id, 'fx_old', '2031-03-01 13:00:00+04'::timestamptz, null::text from public.pq_deliveries d join fx on fx.id = d.id where fx.k = 'd7';
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256, status, approver_id, revision_author_id, self_approved,
                                   consumed_by_delivery, decided_at, consumed_at)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, repeat('a', 64), 'consumed', :'owner', :'owner', true, d.id,
         '2031-03-12 20:00:00+04', '2031-03-12 23:00:00+04' from public.pq_deliveries d join fx on fx.id = d.id where fx.k = 'd5';
-- model "observed since the past": every HUB delivery created long before the fixture events (still inside this rolled-back transaction, guard disabled above)
update public.pq_deliveries set created_at = '2026-01-01 00:00:00+04' where hub_id = :'hub';
create temp table before_fp as select count(*) n, md5(string_agg(t::text, '|' order by t.id)) h from public.pq_deliveries t;
grant select on before_fp to authenticated;

-- A. catalog / ACL -------------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""'] and has_function_privilege('authenticated', p.oid, 'execute')
      and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)
    from pg_proc p where p.proname = 'cp09_delivery_analytics'), 'A1 SECURITY DEFINER (needed: no table grant) STABLE, search_path pinned, authenticated only (no anon/PUBLIC/service_role)');
select pg_temp.ok((select p.prosrc !~* '(insert |update |delete |set_config|service_role|for update|ciphertext|credential_version|external_post_id|lease_token|worker_id|approver_id|pg_sleep)' from pg_proc p where p.proname = 'cp09_delivery_analytics'),
  'A2 body: no write / lock / credential / post id / user id / worker reference');
select pg_temp.ok((select p.prosrc !~* 'channel_brand_assignments' and p.prosrc ~ 'content_profile_snapshots' from pg_proc p where p.proname = 'cp09_delivery_analytics'),
  'A4 brand is the HISTORICAL snapshot brand (content_profile_snapshots via the delivery FK), never the current channel_brand_assignments');
select pg_temp.ok(not has_table_privilege('authenticated', 'public.pq_deliveries', 'select'), 'A3 premise: authenticated still has NO direct grant on pq_deliveries (no grant added)');

-- B. negative permission / shape ----------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'stranger'); set role authenticated;
select pg_temp.denied($q$select pg_temp.w()$q$, '42501', 'B1 outsider denied');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format($q$select public.cp09_delivery_analytics(%L, gen_random_uuid(), '2031-03-10', '2031-03-12')$q$, :'ws'), '42501', 'B2 unknown HUB = 42501');
select pg_temp.denied(format($q$select public.cp09_delivery_analytics(gen_random_uuid(), %L, '2031-03-10', '2031-03-12')$q$, :'hub'), '42501', 'B3 wrong workspace = 42501');
select pg_temp.denied(format($q$select public.cp09_delivery_analytics(NULL, %L, '2031-03-10', '2031-03-12')$q$, :'hub'), '42501', 'B4 NULL workspace');
select pg_temp.denied($q$select pg_temp.r('2031-03-10', '2031-03-12', null, gen_random_uuid())$q$, '42501', 'B5 channel that does not exist = 42501 (never broadens)');
select pg_temp.denied($q$select pg_temp.r('2031-03-12', '2031-03-10')$q$, '22023', 'B6 inverted window');
select pg_temp.denied($q$select pg_temp.r('2031-03-01', '2031-04-01')$q$, '22023', 'B7 32-day window refused');
select pg_temp.ok(pg_temp.r('2031-03-01', '2031-03-31') is not null, 'B8 31-day window accepted');
select pg_temp.denied($q$select pg_temp.r('2031-03-10', '2031-03-12', 'sms')$q$, '22023', 'B9 bad platform');
select pg_temp.denied($q$select pg_temp.r('2031-03-10', '2031-03-12', null, null, 0)$q$, '22023', 'B10 page 0');
select pg_temp.denied($q$select pg_temp.r('2031-03-10', '2031-03-12', null, null, 501)$q$, '22023', 'B11 page 501');
select pg_temp.denied($q$select pg_temp.r(null, '2031-03-12')$q$, '22023', 'B12 NULL from');
reset role; set role anon;
select pg_temp.denied($q$select pg_temp.w()$q$, '42501', 'B13 anon cannot execute');
reset role;
select pg_temp.as_user(''); set role authenticated;
select pg_temp.denied($q$select pg_temp.w()$q$, '42501', 'B14 no login (empty subject) = 42501');
reset role;
-- a channel of ANOTHER HUB/workspace is refused for this HUB
select c.id as fch from public.social_channels c where c.hub_id <> :'hub' order by c.id limit 1 \gset
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.denied(format($q$select pg_temp.r('2031-03-10', '2031-03-12', null, %L)$q$, :'fch'), '42501', 'B15 channel of another HUB = 42501');
reset role;

-- C. metric contract (manager) -------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.w() as j \gset
reset role;
select pg_temp.ok(:'j'::jsonb #>> '{window,confirmed,total}' = '4' and :'j'::jsonb #>> '{window,confirmed,sent}' = '3' and :'j'::jsonb #>> '{window,confirmed,reconciled_sent}' = '1',
  'C1 confirmed = sent|reconciled_sent by completed_at in the Dubai window; boundary 00:00:00 in, 23:59:59 in, 1 s before / window end out');
select pg_temp.ok(:'j'::jsonb #>> '{window,attempts,total}' = '5' and :'j'::jsonb #>> '{window,attempts,retries}' = '2' and :'j'::jsonb #>> '{window,attempts,deliveries_attempted}' = '3',
  'C2 attempts (5) are their own metric, never added to confirmed (4): 3 attempts of one delivery count once as delivered; retries = attempt_no > 1');
select pg_temp.ok(:'j'::jsonb #>> '{window,attempts,by_outcome,rate_limited}' = '1' and :'j'::jsonb #>> '{window,attempts,by_outcome,unknown}' = '2'
  and :'j'::jsonb #>> '{window,attempts,by_outcome,late_report}' = '0', 'C3 attempts by outcome, zero-filled for an observed window');
select pg_temp.ok(:'j'::jsonb #>> '{window,cancelled}' = '1', 'C4 cancelled counted separately (completed_at), not confirmed');
select pg_temp.ok((:'j'::jsonb #>> '{snapshot,by_state}')::jsonb = (select jsonb_object_agg(s, (select count(*) from public.pq_deliveries d where d.hub_id = :'hub' and d.state = s))
      from unnest(array['held', 'queued', 'leased', 'sending', 'sent', 'outcome_unknown', 'reconciled_sent', 'needs_manual', 'dead', 'cancelled']) s),
  'C5 snapshot = present state of the HUB, all 10 CHECK states, equals a direct count');
select pg_temp.ok((:'j'::jsonb #>> '{snapshot,by_state,needs_manual}')::int >= 1 and (:'j'::jsonb #>> '{snapshot,by_state,outcome_unknown}')::int >= 1 and (:'j'::jsonb #>> '{snapshot,by_state,dead}')::int >= 1,
  'C6 needs_manual / outcome_unknown / dead live only in the snapshot (unresolved: outside confirmed and outside any rate)');
select pg_temp.ok(:'j'::jsonb #>> '{window,dead_letters,total}' = '1' and :'j'::jsonb #>> '{window,dead_letters,by_reason,fx_reason}' = '1' and not (:'j'::jsonb #> '{window,dead_letters,by_reason}') ? 'fx_old',
  'C7 dead letters by dead_at inside the window only; a requeued dead delivery (completed_at null) is never confirmed');
select pg_temp.ok(:'j'::jsonb #>> '{mode,semi_authorized}' = '1' and :'j'::jsonb #>> '{mode,unprovable}' = '3', 'C8 manager: semi_authorized = confirmed with a consumed approval (1); the rest is unprovable (3), NOT Auto');
select pg_temp.ok(:'j'::jsonb #>> '{coverage,status}' = 'partial' and :'j'::jsonb #>> '{coverage,continuity}' = 'unproven' and :'j'::jsonb #>> '{coverage,real_runtime}' = 'unknown' and :'j'::jsonb #>> '{basis}' = 'observed_rows'
  and :'j'::jsonb #>> '{coverage,scope,platform}' is null and :'j'::jsonb #>> '{coverage,scope,hub_id}' = :'hub' and :'j'::jsonb #>> '{timezone}' = 'Asia/Dubai' and :'j'::jsonb #>> '{source}' = 'cp07_queue',
  'C9 a window that ends in the future is only partial (never ok); continuity unproven, runtime unknown, counts labelled observed_rows; scope, source, timezone exposed');
select pg_temp.ok(:'j'::jsonb #>> '{unavailable,success_rate}' = 'no_proven_cohort' and not (:'j'::jsonb #> '{unavailable}') ? 'brand' and :'j'::jsonb #>> '{unavailable,monetary_cost}' = 'no_price_source'
  and :'j'::jsonb #>> '{unavailable,image_ai_calls}' = 'not_instrumented' and :'j'::jsonb #>> '{unavailable,delivery_mode}' = 'no_per_delivery_provenance' and not (:'j'::jsonb ? 'success_rate'),
  'C10 unavailable metrics are explicit (unknown, never 0) and no success-rate field exists');
select pg_temp.ok((select sum((e ->> 'confirmed')::int) = 4 and sum((e ->> 'attempts')::int) = 5 from jsonb_array_elements(:'j'::jsonb -> 'by_platform') e), 'C11 by_platform totals equal the HUB totals');
select pg_temp.ok((select (e ->> 'sent')::int = 2 and (e ->> 'reconciled_sent')::int = 1 and (e ->> 'attempts')::int = 4 from jsonb_array_elements(:'j'::jsonb #> '{by_channel,rows}') e where e ->> 'channel_id' = :'cha')
  and (select (e ->> 'sent')::int = 1 and (e ->> 'attempts')::int = 1 from jsonb_array_elements(:'j'::jsonb #> '{by_channel,rows}') e where e ->> 'channel_id' = :'chb'), 'C12 per-channel confirmed (sent/reconciled) and attempts are separate fields');
select pg_temp.ok(:'j'::jsonb #>> '{by_brand,basis}' = 'snapshot_at_delivery' and (select sum((e ->> 'confirmed')::int) = 4 and sum((e ->> 'attempts')::int) = 5 from jsonb_array_elements(:'j'::jsonb #> '{by_brand,rows}') e)
  and (select array_agg(k order by k) from jsonb_object_keys(:'j'::jsonb #> '{by_brand,rows,0}') k) = array['attempts', 'brand_key', 'confirmed'],
  'C13 by_brand = snapshot brand at delivery time (null = none), partitions confirmed (4) and attempts (5) exactly');
-- a window before any delivery of the HUB is partial; the filters narrow, never broaden
select pg_temp.as_user(:'mgr'); set role authenticated;
-- negative evidence: past empty range, future window, other-channel-only data, infinite / invalid dates
select pg_temp.ok(pg_temp.r('2026-02-01', '2026-02-03') #>> '{coverage,status}' = 'unverified' and pg_temp.r('2026-02-01', '2026-02-03') #>> '{window,confirmed,total}' = '0'
  and pg_temp.r('2026-02-01', '2026-02-03') #>> '{coverage,observed_from}' is not null, 'D0 empty range after observed_from: counts 0 observed rows, status unverified (never ok, never a measured zero)');
select pg_temp.ok(pg_temp.r('2099-01-01', '2099-01-03') #>> '{coverage,status}' = 'partial', 'D0b future window = partial');
select pg_temp.denied($q$select pg_temp.r('infinity', '2031-03-12')$q$, '22023', 'D0c infinite from');
select pg_temp.denied($q$select pg_temp.r('2031-03-10', 'infinity')$q$, '22023', 'D0d infinite to');
select pg_temp.denied($q$select pg_temp.r('-infinity', '2031-03-12')$q$, '22023', 'D0e -infinite from');
select pg_temp.denied($q$select pg_temp.r('2031-02-30', '2031-03-12')$q$, '22008', 'D0f invalid calendar date');
reset role;
insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values (:'ws'::uuid, :'hub'::uuid, 'telegram', 'C09 empty channel', '-1009990000001') returning id as emptych \gset
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok((select r #>> '{coverage,status}' = 'no_data' and r #>> '{coverage,observed_from}' is null and r #>> '{coverage,scope,channel_id}' = :'emptych' and r #>> '{window,confirmed,total}' = '0'
    from (select pg_temp.r('2031-03-10', '2031-03-12', null, :'emptych') r) x), 'D0g a channel without deliveries is no_data although the HUB has data (other channels never leak into or vouch for the scope)');
select pg_temp.ok(pg_temp.r('2020-01-01', '2020-01-03') #>> '{coverage,status}' = 'partial' and pg_temp.r('2020-01-01', '2020-01-03') #>> '{window,confirmed,total}' = '0', 'D1 window before observed_from = partial (a 0 there is not an observed zero)');
select pg_temp.ok(pg_temp.r('2031-03-10', '2031-03-12', null, :'cha') #>> '{window,confirmed,total}' = '3' and jsonb_array_length(pg_temp.r('2031-03-10', '2031-03-12', null, :'cha') #> '{by_channel,rows}') = 1, 'D2 channel filter = that channel only');
select pg_temp.ok((select (r #>> '{window,confirmed,total}')::int from (select pg_temp.r('2031-03-10', '2031-03-12', 'discord') r) x) = 0 and (select (r #>> '{window,confirmed,total}')::int from (select pg_temp.r('2031-03-10', '2031-03-12', 'telegram') r) x) <= 4,
  'D3 platform filter narrows (no fixture row can appear under another platform)');
reset role;
-- HUB without any delivery => no_data (never a fabricated 0%)
select pg_temp.as_user(:'owner'); set role authenticated;
select public.create_hub(:'ws', 'C09 empty', 'c09-empty') as eh \gset
select pg_temp.ok((select r #>> '{coverage,status}' = 'no_data' and r #>> '{window,confirmed,total}' = '0' and r #>> '{coverage,observed_from}' is null
  from (select public.cp09_delivery_analytics(:'ws', :'eh', '2031-03-10', '2031-03-12') r) x), 'D4 HUB without deliveries = no_data');
reset role;

-- E. viewer: operational numbers yes, approval-derived mode no --------------------------------------------------------------------------
select pg_temp.as_user(:'viewer'); set role authenticated;
select pg_temp.w() as v \gset
reset role;
select pg_temp.ok(:'v'::jsonb #>> '{window,confirmed,total}' = '4' and :'v'::jsonb #>> '{mode,restricted}' = 'true' and (:'v'::jsonb #> '{mode,semi_authorized}') = 'null'::jsonb and (:'v'::jsonb #> '{mode,unprovable}') = 'null'::jsonb,
  'E1 viewer sees operational counts; mode is restricted (null, not 0) because cp08_approvals is manager-read');

-- F. payload allowlist ---------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select not (
    :'j'::jsonb::text ~* '(token|credential|secret|lease_token|worker|fence|external_post|content|approver|self_approved|user_id|email|password|fx-)') ), 'F1 payload carries no token/credential/lease/worker/post id/content/user identifier');
select pg_temp.ok((select array_agg(k order by k) from jsonb_object_keys(:'j'::jsonb) k) = array['basis', 'by_brand', 'by_channel', 'by_platform', 'coverage', 'from', 'mode', 'schema', 'snapshot', 'source', 'timezone', 'to', 'unavailable', 'window'],
  'F2 top-level key allowlist');
select pg_temp.ok((select array_agg(k order by k) from jsonb_object_keys(:'j'::jsonb #> '{by_channel,rows,0}') k) = array['attempts', 'channel_id', 'name', 'platform', 'reconciled_sent', 'sent'], 'F3 per-channel row key allowlist');

-- G. channel paging: 50 + has_more, stable (name,id) ---------------------------------------------------------------------------------------
insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref)
  select :'ws'::uuid, :'hub'::uuid, 'telegram', 'Cz ' || lpad(i::text, 3, '0'), '-100' || lpad((9910000 + i)::text, 10, '0') from generate_series(1, 55) i;
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(jsonb_array_length(pg_temp.r('2031-03-10', '2031-03-12', null, null, 1) #> '{by_channel,rows}') = 50 and (pg_temp.r('2031-03-10', '2031-03-12', null, null, 1) #>> '{by_channel,has_more}') = 'true', 'G1 page 1 = 50 rows + has_more');
select pg_temp.ok((select count(*) from (select e ->> 'channel_id' from jsonb_array_elements(pg_temp.r('2031-03-10', '2031-03-12', null, null, 1) #> '{by_channel,rows}') e
    intersect select e ->> 'channel_id' from jsonb_array_elements(pg_temp.r('2031-03-10', '2031-03-12', null, null, 2) #> '{by_channel,rows}') e) z) = 0
  and (pg_temp.r('2031-03-10', '2031-03-12', null, null, 2) #>> '{by_channel,has_more}') = 'false'
  and (select count(*) from jsonb_array_elements(pg_temp.r('2031-03-10', '2031-03-12', null, null, 2) #> '{by_channel,rows}')) = (select count(*) - 50 from public.social_channels where hub_id = :'hub'), 'G2 page 2 continues without overlap or gap; last page has_more = false');
reset role;

-- H. read-only ----------------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select count(*) = b.n and md5(string_agg(t::text, '|' order by t.id)) = b.h from public.pq_deliveries t, before_fp b group by b.n, b.h), 'H1 pq_deliveries unchanged after all RPC calls (SELECT-only)');
rollback;
