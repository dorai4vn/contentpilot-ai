#!/usr/bin/env bash
# CP07 phase 2 concurrency: REAL parallel psql sessions on the DISPOSABLE database of scripts/test-db.sh, synthetic data only (fixture of 99u/99v, ns c7a).
# Determinism: a holder session takes the lock under test, the contenders are started and seen BLOCKED in pg_stat_activity, then the holder is
# released. So each race has one forced interleaving and one asserted outcome (no sleeps standing in for ordering).
#  1. enqueue back-pressure is exact: 2 parallel enqueues with room for one => exactly 1 created, 1 queue_full, hub pending = cap (N-H1 + advisory)
#  2. 4 parallel enqueues of one logical key => exactly 1 row (C-4)
#  3. Off wins the race against a claim / a begin_send that already passed the cheap check => nothing leased / nothing sent (C-1, C-8)
#  4. a live finish and a late (stale-fence) finish race for one delivery => exactly one settlement, no double external id (C-5, N-12)
#  4b. cancel vs begin_send raced 6x (alternating queue order): exactly one wins, never both (N-16)
#  5. claim/expire/enqueue/heartbeat hammered from 5 sessions => no deadlock (lock order N-H1), no error
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
DW=00000000-0000-0000-0000-0000000c7a11
F=/tmp/c7a_holder.fifo
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
as() { printf '%s\n' "set role authenticated;" "select set_config('request.jwt.claim.sub','$1',false) \\g /dev/null"; }
w() { local app=$1; shift; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose <<SQL
$(as $DW)
set lock_timeout='20s'; set statement_timeout='30s';
$*
SQL
}
wo() { local app=$1; shift; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose <<SQL
$(as $OWNER)
set lock_timeout='20s'; set statement_timeout='30s';
$*
SQL
}
uuid() { cat /proc/sys/kernel/random/uuid; }

HUB=$(q -c "select id from public.hubs where workspace_id='$WS' and name='C07 Hub'")
CH1=$(q -c "select (array_agg(id order by name))[1] from public.social_channels where hub_id='$HUB'")
CH2=$(q -c "select (array_agg(id order by name))[2] from public.social_channels where hub_id='$HUB'")
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH1'")
VAR2=$(q -c "select id from public.cv_variants where channel_id='$CH2'")
STORY=$(q -c "select story_id from public.cv_variants where id='$VAR1'")
SNAP1=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1")
SNAP2=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR2' and revision=1")
ASSET=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR1' and revision=1")
[ -n "$HUB$CH1$CH2$VAR1$VAR2$ASSET" ] || fail "99u/99v fixture not found"

wipe() { q <<SQL
set session_replication_role = replica;
-- the CP07 tombstone fixture of 99u (ws c7a only; immutable for every role, bypassed only by this superuser session) would answer already_sent
delete from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS';
delete from public.pq_dead_letters where workspace_id='$WS';
delete from contentpilot_private.pq_attempt_fences where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_delivery_attempts where workspace_id='$WS';
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_deliveries where workspace_id='$WS';
SQL
}
set_hook() { q -c "create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as \$\$ select '$1'::text \$\$"; }
owner_on() { q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$HUB',$1) \g /dev/null
SQL
}
cleanup() { exec 9>&- 2>/dev/null || true; set_hook 'deny:cp08_not_installed' || true; }
trap cleanup EXIT
# a QUEUED delivery on channel/variant $2 (1|2) at repost epoch $1 (what CP08's release will produce; the superuser stands in)
nd() {
  local id ch var snap; id=$(uuid)
  if [ "$2" = 1 ]; then ch=$CH1; var=$VAR1; snap=$SNAP1; else ch=$CH2; var=$VAR2; snap=$SNAP2; fi
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
values ('$id','$WS','$HUB','$STORY','$ch','telegram','$var',$1,1,'$snap','$ASSET','telegram_photo',1,
  encode(sha256(convert_to('$WS|$HUB|$STORY|$ch|$1','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$id';
SQL
  echo "$id"
}
park() { q -c "update public.pq_deliveries set next_attempt_at = case when id='$1' then now()-interval '1 minute' else now()+interval '1 hour' end where state='queued'"; }
claim1() { w c7aw_c "select (j->0->>'lease_token')||' '||(j->0->>'fence') from (select public.pq_claim_deliveries('$WS',6) j) s;"; }
expire_lease() { q -c "update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id='$1'"; }
st() { q -c "select state from public.pq_deliveries where id='$1'"; }

# holder: one psql reading a fifo, so a transaction (and its locks) stays open until we send commit/rollback
H_open() { rm -f "$F"; mkfifo "$F"; PGAPPNAME=c7ah psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -o /dev/null <"$F" & HPID=$!; exec 9>"$F"; }
H_send() { printf '%s\n' "$1" >&9; }
H_ready() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='c7ah' and state='idle in transaction'")" -ge 1 ] && return 0; sleep 0.2; done; fail "holder never took its lock"; }
H_close() { exec 9>&-; wait "$HPID"; }
blocked() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like 'c7aw\_%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; fail "expected $1 blocked contender(s)"; }
bg() { local n=$1; shift; ( set +e; "$@" >"/tmp/c7a_$n.out" 2>&1; echo $? >"/tmp/c7a_$n.rc" ) & }
out() { cat "/tmp/c7a_$1.out"; }
rc() { cat "/tmp/c7a_$1.rc"; }
ADV="select pg_advisory_xact_lock(hashtextextended('pq_claim:$WS',0));"

set_hook allow
wipe
owner_on true

echo "-- 1. exact back-pressure: hub holds 1999 of 2000, two enqueues race for the last slot"
q <<SQL
set session_replication_role = replica;
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUB', g.s, g.c, 'telegram','$VAR1',0,1,'$SNAP1','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|'||g.s||'|'||g.c||'|0','UTF8')),'hex')
  from (select gen_random_uuid() s, gen_random_uuid() c from generate_series(1,1999)) g;
SQL
H_open; H_send "begin; $ADV"; H_ready
bg e1 w c7aw_e1 "select public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1)::text;"
bg e2 w c7aw_e2 "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"
blocked 2   # both wait for the per-workspace lock the holder owns: neither has counted yet
H_send "commit;"; H_close; wait
[ "$( (rc e1; rc e2) | grep -c '^0$')" = 1 ] || fail "exactly one enqueue must fail: rc=$(rc e1)$(rc e2) / $(out e1) / $(out e2)"
[ "$(cat /tmp/c7a_e1.out /tmp/c7a_e2.out | grep -c '"result": "created"')" = 1 ] || fail "exactly one created: $(out e1) $(out e2)"
[ "$(cat /tmp/c7a_e1.out /tmp/c7a_e2.out | grep -c 'queue_full')" = 1 ] || fail "exactly one queue_full: $(out e1) $(out e2)"
[ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUB' and state in ('held','queued','leased','sending','outcome_unknown','needs_manual')")" = 2000 ] || fail "hub pending must be exactly the cap (2000)"
echo "ok - exact back-pressure: 1 created + 1 queue_full, hub pending = 2000 (no overshoot)"
wipe

echo "-- 2. four parallel enqueues of one logical key"
for i in 1 2 3 4; do bg k$i w c7aw_k$i "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"; done; wait
for i in 1 2 3 4; do [ "$(rc k$i)" = 0 ] || fail "enqueue session $i failed: $(out k$i)"; done
[ "$(cat /tmp/c7a_k?.out | grep -c '"result": "created"')" = 1 ] && [ "$(cat /tmp/c7a_k?.out | grep -c '"result": "existing"')" = 3 ] || fail "expected 1 created + 3 existing"
[ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0")" = 1 ] || fail "exactly one row per logical key"
echo "ok - one logical key => exactly one delivery (1 created, 3 existing)"
wipe

echo "-- 3a. Off commits between the claim's cheap check and its settings lock => nothing leased"
D=$(nd 0 1); park "$D"
H_open; H_send "begin; set local role authenticated; select set_config('request.jwt.claim.sub','$OWNER',true); select public.set_pq_hub_enabled('$WS','$HUB',false);"; H_ready
bg oc w c7aw_oc "select public.pq_claim_deliveries('$WS',6)::text;"
blocked 1
H_send "commit;"; H_close; wait
[ "$(rc oc)" = 0 ] && [ "$(out oc)" = "[]" ] || fail "claim racing Off must return nothing: rc=$(rc oc) $(out oc)"
[ "$(st "$D")" = queued ] && [ "$(q -c "select count(*) from contentpilot_private.pq_leases where delivery_id='$D' and lease_token is not null")" = 0 ] || fail "delivery must stay queued, unleased"
echo "ok - Off beat the claim: [] returned, delivery still queued"
owner_on true

echo "-- 3b. Off commits while begin_send waits => feature_disabled, delivery stays leased, no attempt"
read -r T F1 <<<"$(claim1)"; [ -n "$T" ] || fail "claim returned nothing"
H_open; H_send "begin; set local role authenticated; select set_config('request.jwt.claim.sub','$OWNER',true); select public.set_pq_hub_enabled('$WS','$HUB',false);"; H_ready
bg ob w c7aw_ob "select public.pq_begin_send('$D','$T',$F1)::text;"
blocked 1
H_send "commit;"; H_close; wait
[ "$(rc ob)" != 0 ] && grep -q "CP701" /tmp/c7a_ob.out || fail "begin_send racing Off must be feature_disabled: $(out ob)"
[ "$(st "$D")" = leased ] && [ "$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'")" = 0 ] || fail "no attempt, still leased"
echo "ok - Off beat begin_send: CP701, no attempt written"
owner_on true
wipe

echo "-- 4. live finish vs late (stale fence) finish on the same delivery"
D=$(nd 0 1); park "$D"
read -r T1 F1 <<<"$(claim1)"; w c7aw_b1 "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
expire_lease "$D"; w c7aw_x1 "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = outcome_unknown ] || fail "lapsed sending must be outcome_unknown, got $(st "$D")"
q -c "update public.pq_deliveries set state='queued', next_attempt_at=now()-interval '1 minute' where id='$D'"; park "$D"
read -r T2 F2 <<<"$(claim1)"; w c7aw_b2 "select public.pq_begin_send('$D','$T2',$F2)::text;" >/dev/null
[ "$(st "$D")" = sending ] && [ "$F2" -gt "$F1" ] || fail "second attempt must be sending with a newer fence"
H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
bg live w c7aw_live "select public.pq_finish_delivery('$D','$T2',$F2,'sent','post-live')::text;"
bg late w c7aw_late "select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-late')::text;"
blocked 2
H_send "rollback;"; H_close; wait
OK=$(cat /tmp/c7a_live.out /tmp/c7a_late.out | grep -c '"result": "\(settled\|late_report\)"' || true)
STALE=$(cat /tmp/c7a_live.out /tmp/c7a_late.out | grep -c 'stale_lease' || true)
[ "$OK" = 1 ] && [ "$STALE" = 1 ] || fail "exactly one settlement and one stale_lease: live=$(out live) late=$(out late)"
S=$(st "$D"); EXT=$(q -c "select external_post_id from public.pq_deliveries where id='$D'")
{ [ "$S" = sent ] && [ "$EXT" = post-live ]; } || { [ "$S" = reconciled_sent ] && [ "$EXT" = post-late ]; } || fail "terminal state must match the winner: $S $EXT"
[ "$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D' and external_post_id is not null")" = 1 ] || fail "exactly one attempt carries an external id"
echo "ok - one settlement ($S/$EXT), the other report got stale_lease"
wipe

echo "-- 4b. cancel vs begin_send raced (N-16): both are queued behind one delivery row lock, whichever the lock manager grants first wins; exactly one may win"
for r in 1 2 3 4 5 6; do
  D=$(nd $r 1); park "$D"
  read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "round $r: claim returned nothing"
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
  if [ $((r % 2)) = 0 ]; then
    bg cx wo c7aw_cx "select public.pq_cancel('$D','race')::text;"; blocked 1
    bg bs w c7aw_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 2
  else
    bg bs w c7aw_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg cx wo c7aw_cx "select public.pq_cancel('$D','race')::text;"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  S=$(st "$D"); N=$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'")
  if [ "$S" = cancelled ]; then
    [ "$N" = 0 ] && grep -q '"result": "cancelled"' /tmp/c7a_cx.out && grep -q CP710 /tmp/c7a_bs.out || fail "round $r: cancel won but begin_send was not stale / an attempt exists: $(out cx) $(out bs)"
  elif [ "$S" = sending ]; then
    [ "$N" = 1 ] && grep -q '"result": "too_late"' /tmp/c7a_cx.out && grep -q '"result": "sending"' /tmp/c7a_bs.out || fail "round $r: begin_send won but cancel was not too_late: $(out cx) $(out bs)"
  else fail "round $r: neither a clean cancel nor a clean begin_send ($S)"; fi
  echo "ok - round $r: exactly one winner ($S, attempts=$N)"
  wipe
done
wipe

echo "-- 5. hammer: claim / expire / enqueue / heartbeat from 5 sessions, no deadlock"
nd 0 1 >/dev/null; D=$(nd 0 2)
gen() { for i in $(seq 25); do
  echo "select public.pq_claim_deliveries('$WS',6) \\g /dev/null"
  echo "select public.pq_expire_leases('$WS') \\g /dev/null"
  echo "select public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1) \\g /dev/null"
  echo "do \$\$ begin perform public.pq_heartbeat('$D', gen_random_uuid(), 1); exception when sqlstate 'CP710' then null; end \$\$;"
done; }
for i in 1 2 3 4 5; do bg h$i w c7aw_h$i "$(gen)"; done; wait
for i in 1 2 3 4 5; do [ "$(rc h$i)" = 0 ] || fail "hammer session $i failed (deadlock?): $(out h$i)"; done
grep -qi deadlock /tmp/c7a_h?.out && fail "deadlock reported"
echo "ok - 5 sessions x 100 statements: no deadlock, no error"
wipe
owner_on true
echo "CP07 concurrency tests passed"
