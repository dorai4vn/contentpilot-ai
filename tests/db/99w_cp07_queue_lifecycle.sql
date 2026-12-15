\set ON_ERROR_STOP on
-- CP07 phase 3d (fixture ns c7a, runs right after 99v on its committed data): needs_manual sweep, audited DLQ requeue, retention + tombstones.
-- Disposable database only. Rows are built with the superuser through VALID state edges only (the triggers still run); the only guard bypass is
-- `pg_temp.age` (disables the updated_at trigger to move a row's clock back) and the tombstone/fixture purge, both isolated to this disposable database.
-- The E/F provider stubs are replaced by constants inside this file and restored at the end (checked).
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
create function pg_temp.refused(stmt text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlerrm like 'ASSERTION FAILED%' then raise; end if;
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
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
select story_id as story from public.cv_variants where id = :'var1' \gset
select snapshot_id as snap1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snap2 from public.cv_variant_revisions where variant_id = :'var2' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select set_config('c07w.ws', :'ws', false), set_config('c07w.hub', :'hub', false), set_config('c07w.story', :'story', false), set_config('c07w.asset', :'asset1', false),
  set_config('c07w.ch1', :'ch1', false), set_config('c07w.ch2', :'ch2', false), set_config('c07w.var1', :'var1', false), set_config('c07w.var2', :'var2', false),
  set_config('c07w.snap1', :'snap1', false), set_config('c07w.snap2', :'snap2', false);

-- A delivery on channel/variant w (1|2) at epoch e, walked through valid edges to `target`: unknown | dead | sent | cancelled.
-- unknown: one open attempt (the sender is unresolved). dead: one rejected, ended attempt. sent: one sent attempt + external id.
create function pg_temp.mk(e integer, w integer, target text) returns uuid language plpgsql as $$
declare v_id uuid; ws uuid := current_setting('c07w.ws')::uuid; hb uuid := current_setting('c07w.hub')::uuid; vr uuid := current_setting('c07w.var' || w)::uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (ws, hb, current_setting('c07w.story')::uuid, current_setting('c07w.ch' || w)::uuid, 'telegram', vr, e, 1, current_setting('c07w.snap' || w)::uuid,
    current_setting('c07w.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to(ws::text || '|' || hb::text || '|' || current_setting('c07w.story') || '|' || current_setting('c07w.ch' || w) || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  if target = 'cancelled' then
    update public.pq_deliveries set state = 'cancelled', completed_at = now() where id = v_id;
    return v_id;
  end if;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  update public.pq_deliveries set state = 'leased' where id = v_id;
  update public.pq_deliveries set state = 'sending', attempt_count = 1 where id = v_id;
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (ws, hb, v_id, 1, vr, 1);
  if target = 'unknown' then
    update public.pq_deliveries set state = 'outcome_unknown' where id = v_id;
  elsif target = 'dead' then
    update public.pq_delivery_attempts set outcome = 'rejected', error_code = 'rejected', ended_at = now() where delivery_id = v_id and attempt_no = 1;
    update public.pq_deliveries set state = 'dead', last_error_code = 'rejected' where id = v_id;
    insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state) values (ws, hb, v_id, 'rejected', '{}'::jsonb);
  elsif target = 'sent' then
    update public.pq_delivery_attempts set outcome = 'sent', external_post_id = 'ext-' || v_id::text, ended_at = now() where delivery_id = v_id and attempt_no = 1;
    update public.pq_deliveries set state = 'sent', external_post_id = 'ext-' || v_id::text, completed_at = now() where id = v_id;
  else raise exception 'bad target';
  end if;
  return v_id;
end $$;
-- move a row's clock back (disposable DB only: the guard trigger would stamp updated_at := now())
create function pg_temp.age(d uuid, iv interval) returns void language plpgsql as $$
begin
  alter table public.pq_deliveries disable trigger pq_deliveries_guard;
  update public.pq_deliveries set updated_at = now() - iv, unknown_since = case when unknown_since is null then null else now() - iv end,
    completed_at = case when completed_at is null then null else now() - iv end where id = d;
  alter table public.pq_deliveries enable trigger pq_deliveries_guard;
end $$;
create function pg_temp.st(d uuid) returns text language sql as $$ select state from public.pq_deliveries where id = d $$;
create function pg_temp.exists_d(d uuid) returns boolean language sql as $$ select exists (select 1 from public.pq_deliveries where id = d) $$;

set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;

-- A. needs_manual sweep -----------------------------------------------------------------------------------------------------------------------------
select pg_temp.mk(300, 1, 'unknown') as u1 \gset
select pg_temp.mk(301, 2, 'unknown') as u2 \gset
select pg_temp.age(:'u1', interval '25 hours'); select pg_temp.age(:'u2', interval '1 hour');
set role authenticated; select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_sweep_needs_manual(%L)', :'ws'), '42501', 'A0 a stranger cannot sweep');
select pg_temp.as_user(:'gw');
select pg_temp.denied(format('select public.pq_sweep_needs_manual(%L)', :'ws'), '42501', 'A0b the generation worker cannot sweep deliveries');
select pg_temp.as_user(:'dw');
select pg_temp.denied('select public.pq_sweep_needs_manual(null)', '22023', 'A0c null workspace is invalid');
select (public.pq_sweep_needs_manual(:'ws')->>'moved')::int as a1 \gset
reset role;
select pg_temp.check_mode(:'a1' = 1 and pg_temp.st(:'u1') = 'needs_manual' and pg_temp.st(:'u2') = 'outcome_unknown', 'A1 only the unknown older than 24h moves to needs_manual; the 1h-old one stays');
select pg_temp.check_mode((select ended_at is null and outcome = 'unknown' from public.pq_delivery_attempts where delivery_id = :'u1' and attempt_no = 1)
  and (select attempt_count = 1 from public.pq_deliveries where id = :'u1'), 'A1b the unresolved attempt stays open and attempt_count is untouched (no resend, no evidence closed)');
select pg_temp.check_mode(exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_sweep_needs_manual' and detail->>'delivery_id' = :'u1' and (detail->>'open_attempts')::int = 1), 'A1c the sweep is audited with the open-attempt count');
set role authenticated; select pg_temp.as_user(:'dw');
select (public.pq_sweep_needs_manual(:'ws')->>'moved')::int as a2 \gset
reset role;
select pg_temp.check_mode(:'a2' = 0, 'A2 a second sweep moves nothing');
-- class S: the sweep still runs while the HUB is Off
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', false); reset role;
select pg_temp.mk(302, 1, 'unknown') as u3 \gset
select pg_temp.age(:'u3', interval '30 hours');
set role authenticated; select pg_temp.as_user(:'dw');
select (public.pq_sweep_needs_manual(:'ws')->>'moved')::int as a3 \gset
reset role;
select pg_temp.check_mode(:'a3' = 1 and pg_temp.st(:'u3') = 'needs_manual', 'A3 the sweep (class S) runs while the HUB is Off');
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;
-- needs_manual never leaves by time
select pg_temp.age(:'u1', interval '40 days');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_sweep_needs_manual(:'ws'), public.pq_expire_leases(:'ws'), public.pq_claim_deliveries(:'ws', 10);
reset role;
select pg_temp.check_mode(pg_temp.st(:'u1') = 'needs_manual' and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'u1'), 'A4 40 days later: still needs_manual, sweep/expire/claim never requeued it and no new attempt exists');

-- A5. the deadline is the immutable entry into outcome_unknown, not updated_at
select pg_temp.mk(303, 1, 'unknown') as u4 \gset
select pg_temp.age(:'u4', interval '30 hours');
update public.pq_deliveries set last_error_code = 'touched' where id = :'u4'; -- any update stamps updated_at := now()
select pg_temp.check_mode((select updated_at > now() - interval '1 minute' and unknown_since < now() - interval '29 hours' from public.pq_deliveries where id = :'u4'), 'A5 a touch refreshes updated_at but leaves unknown_since alone');
update public.pq_deliveries set unknown_since = now() where id = :'u4';
select pg_temp.check_mode((select unknown_since < now() - interval '29 hours' from public.pq_deliveries where id = :'u4'), 'A5b unknown_since cannot be rewritten by an update (guard preserves it)');
select pg_temp.mk(304, 1, 'unknown') as u5 \gset
select pg_temp.check_mode((select unknown_since is not null and unknown_since >= now() - interval '1 minute' from public.pq_deliveries where id = :'u5'), 'A5c entering outcome_unknown stamps unknown_since');
set role authenticated; select pg_temp.as_user(:'dw');
select (public.pq_sweep_needs_manual(:'ws')->>'moved')::int as a5 \gset
reset role;
select pg_temp.check_mode(:'a5' = 1 and pg_temp.st(:'u4') = 'needs_manual' and pg_temp.st(:'u5') = 'outcome_unknown', 'A5d the touched-but-old unknown moves; the fresh one stays');

-- B. audited DLQ requeue ----------------------------------------------------------------------------------------------------------------------------
select pg_temp.mk(310, 1, 'dead') as d1 \gset
select pg_temp.mk(311, 2, 'dead') as d2 \gset
select pg_temp.mk(312, 1, 'dead') as d3 \gset
select pg_temp.mk(313, 2, 'dead') as d4 \gset
select pg_temp.mk(314, 1, 'dead') as d5 \gset
select pg_temp.mk(315, 2, 'dead') as d6 \gset
select pg_temp.mk(316, 1, 'dead') as d7 \gset
set role authenticated;
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.pq_requeue_dead(%L)', :'d1'), '42501', 'B1 a HUB manager who is not the Owner cannot requeue');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_requeue_dead(%L)', :'d1'), '42501', 'B2 the delivery worker cannot requeue');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_requeue_dead(%L)', :'d1'), '42501', 'B3 a stranger cannot requeue');
select pg_temp.as_user(:'owner');
select public.pq_requeue_dead(:'d1')->>'result' as b4 \gset
select public.pq_requeue_dead(:'d1')->>'result' as b5 \gset
reset role;
select pg_temp.check_mode(:'b4' = 'needs_manual' and pg_temp.st(:'d1') = 'needs_manual', 'B4 no provider evidence (E stub = false): dead -> needs_manual, never queued');
select pg_temp.check_mode((select resolution is null from public.pq_dead_letters where delivery_id = :'d1') and (select attempt_count = 1 from public.pq_deliveries where id = :'d1'), 'B4b the DLQ row stays unresolved and attempts are untouched');
select pg_temp.check_mode(:'b5' = 'not_dead' and pg_temp.st(:'d1') = 'needs_manual', 'B5 a second call on a non-dead row changes nothing');
-- E/F constants (disposable DB only; restored below)
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
update public.pq_deliveries set attempt_count = max_attempts where id = :'d2';
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) -- an unfinished sender behind d4 and d5
  select workspace_id, hub_id, id, 2, variant_id, 1 from public.pq_deliveries where id in (:'d4', :'d5');
set role authenticated; select pg_temp.as_user(:'owner');
select public.pq_requeue_dead(:'d2')->>'reason' as b6 \gset
select public.pq_requeue_dead(:'d3')->>'result' as b7 \gset
select public.pq_requeue_dead(:'d4')->>'result' as b8 \gset
reset role;
select pg_temp.check_mode(:'b6' = 'attempts_exhausted' and pg_temp.st(:'d2') = 'dead' and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_requeue_dead_refused' and detail->>'delivery_id' = :'d2'),
  'B6 E and S true but attempts exhausted: refused, still dead, audited (no exhausted bypass)');
select pg_temp.check_mode(:'b7' = 'requeued' and pg_temp.st(:'d3') = 'queued' and (select resolution = 'requeued' and resolved_by = :'owner' from public.pq_dead_letters where delivery_id = :'d3')
  and exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_requeue_dead' and detail->>'delivery_id' = :'d3' and detail->>'to' = 'queued'), 'B7 E AND S: queued, DLQ resolved by the Owner, audited');
select pg_temp.check_mode(:'b8' = 'needs_manual' and pg_temp.st(:'d4') = 'needs_manual', 'B8 E true but an unfinished sender and no F: needs_manual, not queued (E AND (S OR F) fails)');
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
set role authenticated; select pg_temp.as_user(:'owner');
select public.pq_requeue_dead(:'d5')->>'result' as b9 \gset
reset role;
select pg_temp.check_mode(:'b9' = 'requeued' and pg_temp.st(:'d5') = 'queued', 'B9 E AND F with an unfinished sender: queued');
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
set role authenticated; select pg_temp.as_user(:'owner');
select public.pq_requeue_dead(:'d6')->>'result' as b10 \gset
reset role;
select pg_temp.check_mode(:'b10' = 'needs_manual' and pg_temp.st(:'d6') = 'needs_manual', 'B10 F without E: needs_manual (F alone never authorises a requeue)');
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', false); reset role;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.pq_requeue_dead(%L)', :'d7'), 'CP701', 'B11 HUB Off: even with full evidence a requeue (starts work) is refused');
select public.set_pq_hub_enabled(:'ws', :'hub', true);
reset role;
select pg_temp.check_mode(pg_temp.st(:'d7') = 'dead', 'B11b the refused requeue left the row dead');
create or replace function contentpilot_private.pq_provider_absence_evidence(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
create or replace function contentpilot_private.pq_provider_idempotency_enforced(p_delivery_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select false $$;
select pg_temp.check_mode(not contentpilot_private.pq_provider_absence_evidence(:'d7') and not contentpilot_private.pq_provider_idempotency_enforced(:'d7'), 'B12 provider E/F stubs restored to fail-closed false');

-- C. retention + tombstones --------------------------------------------------------------------------------------------------------------------------
-- fixture purge (disposable DB, superuser): var2's epoch-0 key must be free of earlier fixtures and tombstones so enqueue can be observed after cleanup
begin;
set local session_replication_role = replica;
delete from contentpilot_private.pq_dedup_tombstones where workspace_id = :'ws' and story_id = :'story' and channel_id = :'ch2';
delete from public.pq_dead_letters where delivery_id in (select id from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0);
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0);
delete from public.pq_delivery_attempts where delivery_id in (select id from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0);
delete from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0;
commit;
select pg_temp.mk(0, 2, 'sent') as s0 \gset
select pg_temp.mk(320, 1, 'sent') as s1 \gset
select pg_temp.mk(321, 2, 'sent') as s2 \gset
select pg_temp.mk(322, 1, 'sent') as s3 \gset
select pg_temp.mk(323, 2, 'cancelled') as s4 \gset
select pg_temp.mk(324, 1, 'sent') as s5 \gset
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) select workspace_id, hub_id, id, 2, variant_id, 1 from public.pq_deliveries where id = :'s3'; -- unresolved sender
insert into public.pq_dead_letters (workspace_id, hub_id, delivery_id, reason_code, final_state) select workspace_id, hub_id, id, 'rejected', '{}'::jsonb from public.pq_deliveries where id = :'s5'; -- DLQ younger than 180d
select pg_temp.age(:'s0', interval '91 days'); select pg_temp.age(:'s1', interval '91 days'); select pg_temp.age(:'s2', interval '10 days');
select pg_temp.age(:'s3', interval '91 days'); select pg_temp.age(:'s4', interval '91 days'); select pg_temp.age(:'s5', interval '91 days');
select external_post_id as s0ext from public.pq_deliveries where id = :'s0' \gset
set role authenticated; select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_retention_cleanup(%L)', :'ws'), '42501', 'C0 a stranger cannot run retention');
select pg_temp.as_user(:'gw');
select pg_temp.denied(format('select public.pq_retention_cleanup(%L)', :'ws'), '42501', 'C0b the generation worker cannot run retention');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_retention_cleanup(%L, 0)', :'ws'), '22023', 'C0c limit 0 is invalid');
select pg_temp.denied(format('select public.pq_retention_cleanup(%L, 501)', :'ws'), '22023', 'C0d limit 501 is invalid');
select public.pq_retention_cleanup(:'ws') as c1 \gset
reset role;
select pg_temp.check_mode(not pg_temp.exists_d(:'s0') and not pg_temp.exists_d(:'s1') and not pg_temp.exists_d(:'s4'), 'C1 sent/reconciled_sent/cancelled older than 90d are deleted');
select pg_temp.check_mode(pg_temp.exists_d(:'s2'), 'C2 a terminal row younger than 90d stays');
select pg_temp.check_mode(pg_temp.exists_d(:'s3') and pg_temp.st(:'s3') = 'sent' and (select count(*) = 2 from public.pq_delivery_attempts where delivery_id = :'s3'), 'C3 a sent row with an unfinished attempt keeps the row and all its attempts (unresolved sender evidence)');
select pg_temp.check_mode(pg_temp.exists_d(:'s5') and exists (select 1 from public.pq_dead_letters where delivery_id = :'s5'), 'C4 a row with a DLQ entry younger than 180d stays');
select pg_temp.check_mode((select count(*) = 0 from public.pq_delivery_attempts where delivery_id in (:'s0', :'s1', :'s4')), 'C5 deleted rows leave no attempt behind');
select pg_temp.check_mode(exists (select 1 from contentpilot_private.pq_dedup_tombstones t where (t.workspace_id, t.hub_id, t.story_id, t.channel_id, t.repost_epoch) = (:'ws', :'hub', :'story', :'ch2', 0)
    and t.external_post_id_hash = pg_temp.sha(:'s0ext')), 'C6 the sent row left a tombstone (logical key + hash of the external id, no body/token)');
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.pq_dedup_tombstones where workspace_id = :'ws' and channel_id = :'ch1' and repost_epoch = 320)
  and not exists (select 1 from contentpilot_private.pq_dedup_tombstones where workspace_id = :'ws' and repost_epoch in (322, 323, 324)), 'C7 tombstones only for the deleted sent rows (not cancelled, not the skipped ones)');
select pg_temp.check_mode((:'c1'::jsonb->>'deleted')::int >= 3 and (:'c1'::jsonb->>'tombstones')::int >= 2 and (:'c1'::jsonb->>'skipped')::int = 0, 'C8 result counts deleted/tombstones; ineligible rows are filtered out of the shortlist, not counted as skipped');
select pg_temp.check_mode((select count(*) = 3 from contentpilot_private.pq_audit_log where action = 'pq_retention_delete' and detail->>'delivery_id' in (:'s0', :'s1', :'s4')), 'C9 every deletion is audited');
select pg_temp.refused(format('delete from contentpilot_private.pq_dedup_tombstones where workspace_id = %L and repost_epoch = 0 and channel_id = %L', :'ws', :'ch2'), 'C10 a tombstone cannot be deleted (even by the superuser: trigger)');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_enqueue_delivery(:'ws', :'hub', :'var2', 1)->>'result' as c11 \gset
select (public.pq_retention_cleanup(:'ws')->>'deleted')::int as c12 \gset
reset role;
select pg_temp.check_mode(:'c11' = 'already_sent' and (select count(*) = 0 from public.pq_deliveries where variant_id = :'var2' and repost_epoch = 0), 'C11 enqueue of the cleaned logical key answers already_sent and creates no row');
select pg_temp.check_mode(:'c12' = 0, 'C12 a second cleanup deletes nothing more');

-- C2. dead retention (180d), starvation, and the pending cap on requeue ------------------------------------------------------------------------
select pg_temp.mk(330, 1, 'dead') as x1 \gset
select pg_temp.mk(331, 1, 'dead') as x2 \gset
select pg_temp.mk(332, 1, 'dead') as x3 \gset
select pg_temp.mk(333, 1, 'dead') as x4 \gset
begin;
set local session_replication_role = replica;
update public.pq_delivery_attempts set outcome = 'unknown' where delivery_id = :'x2'; -- a sender of unknown outcome: the row must outlive the DLQ window (attempts are frozen once settled; disposable DB only)
update public.pq_dead_letters set dead_at = now() - interval '181 days' where delivery_id in (:'x1', :'x2');
update public.pq_dead_letters set dead_at = now() - interval '100 days' where delivery_id = :'x3';
commit;
select pg_temp.age(:'s3', interval '400 days'); -- oldest row, ineligible (unfinished attempt): it must not occupy the limit
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_retention_cleanup(:'ws', 1) as c13 \gset
reset role;
select pg_temp.check_mode(not pg_temp.exists_d(:'x1') and (:'c13'::jsonb->>'deleted')::int = 1, 'C13 a dead row past 180d is deleted even with limit 1 and an older ineligible row ahead of it (no starvation)');
select pg_temp.check_mode(pg_temp.exists_d(:'x2') and pg_temp.exists_d(:'x3') and pg_temp.exists_d(:'s3'), 'C14 dead with an unknown-outcome attempt, dead younger than 180d and a row with an unfinished sender all stay');
select pg_temp.check_mode(not exists (select 1 from contentpilot_private.pq_dedup_tombstones where idempotency_key = (select idempotency_key from public.pq_deliveries where id = :'x2')), 'C15 no tombstone is invented for a dead (never sent) row');
-- requeue must fit the pending caps: fill channel 1 to 200 pending rows (outcome_unknown fixtures), then a dead row cannot re-enter pending
select pg_temp.mk(2000 + g, 1, 'unknown') from generate_series(1, 200) g;
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.pq_requeue_dead(%L)', :'x4'), 'CP712', 'C16 requeue_dead is refused with queue_full when the channel already has 200 pending rows');
reset role;
select pg_temp.check_mode(pg_temp.st(:'x4') = 'dead', 'C17 the refused requeue left the row dead');

-- D. wrap-up -----------------------------------------------------------------------------------------------------------------------------------
select pg_temp.check_mode((select count(*) = 0 from public.pq_deliveries where state = 'queued' and id in (:'u1', :'u2', :'u3', :'d1', :'d2', :'d4', :'d6', :'d7')), 'D1 no unknown/needs_manual/dead fixture row was requeued without evidence');
select pg_temp.check_mode(pg_temp.st(:'u2') = 'outcome_unknown' and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'u2'), 'D2 unknown rows keep exactly their original attempt (0 resend)');
\echo CP07 phase 3d lifecycle tests passed
