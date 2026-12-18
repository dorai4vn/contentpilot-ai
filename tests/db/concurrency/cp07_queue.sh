#!/usr/bin/env bash
# CP07 phase 2 concurrency: REAL parallel psql sessions on the DISPOSABLE database of scripts/test-db.sh, synthetic data only (fixture of 99u/99v, ns c7a).
# Determinism: a holder session takes the lock under test, the contenders are started and seen BLOCKED in pg_stat_activity, then the holder is
# released. So each race has one forced interleaving and one asserted outcome (no sleeps standing in for ordering).
#  1. enqueue back-pressure is exact: 2 parallel enqueues with room for one => exactly 1 created, 1 queue_full, hub pending = cap (N-H1 + advisory)
#  2. 4 parallel enqueues of one logical key => exactly 1 row (C-4)
#  3. Off wins the race against a claim / a begin_send that already passed the cheap check => nothing leased / nothing sent (C-1, C-8)
#  1c. per-channel cap: 199 pending + two distinct valid stories race => 1 created, 1 CP712, pending = 200
#  4. a live finish and a late (stale-fence) finish race for one delivery => exactly one settlement, no double external id (C-5, N-12)
#  4b. cancel vs begin_send raced 6x (alternating queue order): exactly one wins, never both (N-16)
#  4s. supersede vs begin_send raced 6x both orders: exactly one wins; sending is never touched (C-3, N-3)
#  4t. C-3b: the real activate_variant_revision RPC vs begin_send (RACE_ROUNDS=200 rounds) and vs claim+begin_send (200 rounds): the old revision is never sent after the pointer moved
#  4u. C-5: expire vs finish at the lease edge (lapse while waiting, live lease, sweep first + late success, sweep first + late failure), 3 rounds each
#  5. claim/expire/enqueue/heartbeat hammered from 5 sessions => no deadlock (lock order N-H1), no error
#  5d. C-7: worker backend killed at each stage (leased, inside begin_send, after begin_send, inside finish, late report) => consistent state, outcome_unknown, 0 re-send
#  5b. retention cleanup vs enqueue of one logical key: never a new row for a sent key (C-10, N-TB)
#  3c. C-2: begin_send vs Off, 200 rounds, both orders
#  4l. hot-channel replenishment (real clock): cold channel within K=7, then strict round-robin
#  4k. C.2b cp2: per-channel clock, 521 eligible channels in ONE HUB: cold channel served at claim 1, hot channels in clock order
#  4f. fairness: 3 racing claims, p_limit=1, 2 tokens, 2 HUBs/3 channels, adversarial uuid => aged + oldest win, smallest uuid delayed
#  (4c-4e: bucket/cap races, see the step titles below)
#  7. mock-only benchmark: 120 deliveries through claim/begin_send/finish (no network), correctness asserted
#  6. harness hygiene: forced mid-race failure leaves no session, fifo or temp dir (runs last)
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
DW=00000000-0000-0000-0000-0000000c7a11
# C-2/C-3/C-5 race rounds (design AC: >= 200). Override only to shorten a local debugging run; CI uses the default.
RACE_ROUNDS=${CP07_RACE_ROUNDS:-200}
# Run-scoped names (parallel/aborted runs never collide): unique run id => own temp dir (mode 700), own application_name prefix, own fifo.
RUN=${CP07_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c7a_$RUN; APP=c7a${RUN//[^0-9a-z]/}
rm -rf "$TMP"; mkdir -m 700 "$TMP"
HF=$TMP/holder.fifo
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
HOOK_DEF="$(q -c "select pg_get_functiondef('contentpilot_private.pq_send_authorization(uuid)'::regprocedure)")" # the EXACT installed hook, restored (never a re-written stub) at the end
restore_hook() { [ -n "${HOOK_DEF:-}" ] && q -c "$HOOK_DEF" >/dev/null; }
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
delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'; -- no test inherits another test's per-channel service history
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
# Reaps everything this run started, on success AND on any failure/interrupt: holder fd + process, background jobs, our own pg sessions (by run-scoped
# application_name only, never another run's), temp dir; the DENY hook is restored last.
cleanup() {
  exec 9>&- 2>/dev/null || true
  [ -n "${HPID:-}" ] && kill "$HPID" 2>/dev/null || true
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  restore_hook || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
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
claim1() { w ${APP}w_c "select (j->0->>'lease_token')||' '||(j->0->>'fence') from (select public.pq_claim_deliveries('$WS',6) j) s;"; }
expire_lease() { q -c "update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id='$1'"; }
st() { q -c "select state from public.pq_deliveries where id='$1'"; }
att() { q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$1'"; }

# holder: one psql reading a fifo, so a transaction (and its locks) stays open until we send commit/rollback
H_open() { rm -f "$HF"; mkfifo "$HF"; PGAPPNAME=${APP}h psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -o /dev/null <"$HF" & HPID=$!; exec 9>"$HF"; }
H_send() { printf '%s\n' "$1" >&9; }
H_ready() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='${APP}h' and state='idle in transaction'")" -ge 1 ] && return 0; sleep 0.2; done; fail "holder never took its lock"; }
H_close() { exec 9>&-; wait "$HPID"; }
blocked() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w\_%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; fail "expected $1 blocked contender(s)"; }
bg() { local n=$1; shift; ( set +e; "$@" >"$TMP/o_$n.out" 2>&1; echo $? >"$TMP/o_$n.rc" ) & }
out() { cat "$TMP/o_$1.out"; }
rc() { cat "$TMP/o_$1.rc"; }
ADV="select pg_advisory_xact_lock(hashtextextended('pq_claim:$WS',0));"

bk() { q -c "update contentpilot_private.pq_rate_buckets set capacity=greatest(capacity,$3), tokens=$3, refill_per_sec=$4, updated_at=clock_timestamp() where workspace_id='$WS' and scope_kind='$1' and scope_key='$2'"; }
tok() { q -c "select trim_scale(tokens) from contentpilot_private.pq_rate_buckets where workspace_id='$WS' and scope_kind='$1' and scope_key='$2'"; }
generous() { for k in "channel $CH1" "bot $CH1" "channel $CH2" "bot $CH2" "platform telegram"; do bk $k 1000 1000; done; }

set_hook allow
wipe
generous # earlier suites may leave drained buckets; every step below starts from generous ones
owner_on true

if [ "${CP07_FORCE_FAIL:-}" = 1 ]; then # self-test child: fail while a holder and a blocked session exist; the parent checks nothing leaks
  nd 0 1 >/dev/null; H_open; H_send "begin; $ADV"; H_ready
  bg ff w ${APP}w_ff "select public.pq_claim_deliveries('$WS',6)::text;"; blocked 1
  fail "forced failure with a holder and a blocked session alive"
fi

echo "-- 1. exact back-pressure: hub holds 1999 of 2000, two enqueues race for the last slot"
q <<SQL
set session_replication_role = replica;
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUB', g.s, g.c, 'telegram','$VAR1',0,1,'$SNAP1','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|'||g.s||'|'||g.c||'|0','UTF8')),'hex')
  from (select gen_random_uuid() s, gen_random_uuid() c from generate_series(1,1999)) g;
SQL
H_open; H_send "begin; $ADV"; H_ready
bg e1 w ${APP}w_e1 "select public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1)::text;"
bg e2 w ${APP}w_e2 "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"
blocked 2   # both wait for the per-workspace lock the holder owns: neither has counted yet
H_send "commit;"; H_close; wait
[ "$( (rc e1; rc e2) | grep -c '^0$')" = 1 ] || fail "exactly one enqueue must fail: rc=$(rc e1)$(rc e2) / $(out e1) / $(out e2)"
[ "$(cat $TMP/o_e1.out $TMP/o_e2.out | grep -c '"result": "created"')" = 1 ] || fail "exactly one created: $(out e1) $(out e2)"
[ "$(cat $TMP/o_e1.out $TMP/o_e2.out | grep -c 'queue_full')" = 1 ] || fail "exactly one queue_full: $(out e1) $(out e2)"
[ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUB' and state in ('held','queued','leased','sending','outcome_unknown','needs_manual')")" = 2000 ] || fail "hub pending must be exactly the cap (2000)"
echo "ok - exact back-pressure: 1 created + 1 queue_full, hub pending = 2000 (no overshoot)"
wipe

echo "-- 1c. per-channel back-pressure: channel holds 199 of 200 pending (valid rows), two DISTINCT valid stories race for the last slot"
HUBC=$(q -c "select id from public.hubs where workspace_id='$WS' and name='C07 Hub C'")
CHX=$(q -c "select id from public.social_channels where hub_id='$HUBC'")
mapfile -t XV < <(q -c "select id from public.cv_variants where hub_id='$HUBC' order by id")
[ -n "$HUBC" ] && [ -n "$CHX" ] && [ "${#XV[@]}" = 3 ] || fail "99x fixture (hub C, 1 channel, 3 stories) not found"
q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$HUBC',true) \g /dev/null
SQL
# 199 pending rows for the FIRST story at repost epochs 1..199: real FKs and triggers (no replica mode); state stays held (counts as pending)
q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUBC', v.story_id, v.channel_id, 'telegram', v.id, g, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|$HUBC|'||v.story_id||'|'||v.channel_id||'|'||g,'UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id, generate_series(1,199) g
  where v.id = '${XV[0]}';
SQL
[ "$(q -c "select count(*) from public.pq_deliveries where channel_id='$CHX' and state in ('held','queued','leased','sending','outcome_unknown','needs_manual')")" = 199 ] || fail "channel must hold exactly 199 pending"
H_open; H_send "begin; $ADV"; H_ready
bg c1 w ${APP}w_c1 "select public.pq_enqueue_delivery('$WS','$HUBC','${XV[1]}',1)::text;"
bg c2 w ${APP}w_c2 "select public.pq_enqueue_delivery('$WS','$HUBC','${XV[2]}',1)::text;"
blocked 2
H_send "commit;"; H_close; wait
[ "$(cat $TMP/o_c1.out $TMP/o_c2.out | grep -c '"result": "created"')" = 1 ] || fail "exactly one created: $(out c1) $(out c2)"
[ "$(cat $TMP/o_c1.out $TMP/o_c2.out | grep -c 'CP712')" = 1 ] || fail "exactly one CP712: $(out c1) $(out c2)"
[ "$(q -c "select count(*) from public.pq_deliveries where channel_id='$CHX' and state in ('held','queued','leased','sending','outcome_unknown','needs_manual')")" = 200 ] || fail "channel pending must be exactly 200"
echo "ok - channel cap race (199 + 2 distinct stories): 1 created, 1 CP712, channel pending = 200"
wipe

echo "-- 2. four parallel enqueues of one logical key"
for i in 1 2 3 4; do bg k$i w ${APP}w_k$i "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"; done; wait
for i in 1 2 3 4; do [ "$(rc k$i)" = 0 ] || fail "enqueue session $i failed: $(out k$i)"; done
[ "$(cat $TMP/o_k?.out | grep -c '"result": "created"')" = 1 ] && [ "$(cat $TMP/o_k?.out | grep -c '"result": "existing"')" = 3 ] || fail "expected 1 created + 3 existing"
[ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0")" = 1 ] || fail "exactly one row per logical key"
echo "ok - one logical key => exactly one delivery (1 created, 3 existing)"
wipe

echo "-- 3a. Off commits between the claim's cheap check and its settings lock => nothing leased"
D=$(nd 0 1); park "$D"
H_open; H_send "begin; set local role authenticated; select set_config('request.jwt.claim.sub','$OWNER',true); select public.set_pq_hub_enabled('$WS','$HUB',false);"; H_ready
bg oc w ${APP}w_oc "select public.pq_claim_deliveries('$WS',6)::text;"
blocked 1
H_send "commit;"; H_close; wait
[ "$(rc oc)" = 0 ] && [ "$(out oc)" = "[]" ] || fail "claim racing Off must return nothing: rc=$(rc oc) $(out oc)"
[ "$(st "$D")" = queued ] && [ "$(q -c "select count(*) from contentpilot_private.pq_leases where delivery_id='$D' and lease_token is not null")" = 0 ] || fail "delivery must stay queued, unleased"
echo "ok - Off beat the claim: [] returned, delivery still queued"
owner_on true

echo "-- 3b. Off commits while begin_send waits => feature_disabled, delivery stays leased, no attempt"
read -r T F1 <<<"$(claim1)"; [ -n "$T" ] || fail "claim returned nothing"
H_open; H_send "begin; set local role authenticated; select set_config('request.jwt.claim.sub','$OWNER',true); select public.set_pq_hub_enabled('$WS','$HUB',false);"; H_ready
bg ob w ${APP}w_ob "select public.pq_begin_send('$D','$T',$F1)::text;"
blocked 1
H_send "commit;"; H_close; wait
[ "$(rc ob)" != 0 ] && grep -q "CP701" $TMP/o_ob.out || fail "begin_send racing Off must be feature_disabled: $(out ob)"
[ "$(st "$D")" = leased ] && [ "$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'")" = 0 ] || fail "no attempt, still leased"
echo "ok - Off beat begin_send: CP701, no attempt written"
owner_on true
# 3b leaves its delivery 'leased' on CH1; with the default in-flight channel cap of 1 that lease alone makes every 3c claim return [] (root cause of CI 49543207792)
wipe

echo "-- 3c. C-2: begin_send vs Off, $RACE_ROUNDS rounds, both reachable orders. Even: Off holds the settings row, begin_send waits => CP701. Odd: begin_send holds settings FOR SHARE and waits on the delivery row, Off waits for the settings row => begin_send completes (sending), Off lands after (a sending job is never revoked, the unknown is settled by the lease path)"
for r in $(seq $RACE_ROUNDS); do
  D=$(nd $((6000 + r)) 1); park "$D"
  read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "C-2 round $r: claim returned nothing"
  if [ $((r % 2)) = 0 ]; then
    H_open; H_send "begin; set local role authenticated; select set_config('request.jwt.claim.sub','$OWNER',true); select public.set_pq_hub_enabled('$WS','$HUB',false);"; H_ready
    bg ob w ${APP}w_ob "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    H_send "commit;"; H_close; wait
    [ "$(rc ob)" != 0 ] && grep -q CP701 $TMP/o_ob.out && [ "$(st "$D")" = leased ] && [ "$(att "$D")" = 0 ] || fail "C-2 round $r (Off first): begin_send must be CP701, leased, 0 attempts: $(out ob) $(st "$D")"
  else
    H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
    bg ob w ${APP}w_ob "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg off wo ${APP}w_off "select public.set_pq_hub_enabled('$WS','$HUB',false)::text;"; blocked 2
    H_send "rollback;"; H_close; wait
    [ "$(rc ob)" = 0 ] && grep -q '"result": "sending"' $TMP/o_ob.out && [ "$(rc off)" = 0 ] && [ "$(st "$D")" = sending ] && [ "$(att "$D")" = 1 ] || fail "C-2 round $r (begin_send first): sending, 1 attempt, Off applied afterwards: $(out ob) $(out off) $(st "$D")"
  fi
  [ "$(q -c "select enabled from contentpilot_private.pq_hub_settings where workspace_id='$WS' and hub_id='$HUB'")" = f ] || fail "C-2 round $r: Off must be in force"
  [ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR1' and repost_epoch=$((6000 + r))")" = 1 ] || fail "C-2 round $r: a second job exists"
  owner_on true; wipe
done
echo "ok - C-2: $RACE_ROUNDS rounds of begin_send vs Off in both orders: Off first => CP701 / no attempt; begin_send first => exactly one attempt, never a send after Off was visible"
wipe

echo "-- 4. live finish vs late (stale fence) finish on the same delivery"
D=$(nd 0 1); park "$D"
read -r T1 F1 <<<"$(claim1)"; w ${APP}w_b1 "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
expire_lease "$D"; w ${APP}w_x1 "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = outcome_unknown ] || fail "lapsed sending must be outcome_unknown, got $(st "$D")"
q -c "update public.pq_deliveries set state='queued', next_attempt_at=now()-interval '1 minute' where id='$D'"; park "$D"
read -r T2 F2 <<<"$(claim1)"; w ${APP}w_b2 "select public.pq_begin_send('$D','$T2',$F2)::text;" >/dev/null
[ "$(st "$D")" = sending ] && [ "$F2" -gt "$F1" ] || fail "second attempt must be sending with a newer fence"
H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
bg live w ${APP}w_live "select public.pq_finish_delivery('$D','$T2',$F2,'sent','post-live')::text;"
bg late w ${APP}w_late "select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-late')::text;"
blocked 2
H_send "rollback;"; H_close; wait
OK=$(cat $TMP/o_live.out $TMP/o_late.out | grep -c '"result": "\(settled\|late_report\)"' || true)
STALE=$(cat $TMP/o_live.out $TMP/o_late.out | grep -c 'stale_lease' || true)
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
    bg cx wo ${APP}w_cx "select public.pq_cancel('$D','race')::text;"; blocked 1
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 2
  else
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg cx wo ${APP}w_cx "select public.pq_cancel('$D','race')::text;"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  S=$(st "$D"); N=$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'")
  if [ "$S" = cancelled ]; then
    [ "$N" = 0 ] && grep -q '"result": "cancelled"' $TMP/o_cx.out && grep -q CP710 $TMP/o_bs.out || fail "round $r: cancel won but begin_send was not stale / an attempt exists: $(out cx) $(out bs)"
  elif [ "$S" = sending ]; then
    [ "$N" = 1 ] && grep -q '"result": "too_late"' $TMP/o_cx.out && grep -q '"result": "sending"' $TMP/o_bs.out || fail "round $r: begin_send won but cancel was not too_late: $(out cx) $(out bs)"
  else fail "round $r: neither a clean cancel nor a clean begin_send ($S)"; fi
  echo "ok - round $r: exactly one winner ($S, attempts=$N)"
  wipe
done
wipe

echo "-- 4s. supersede vs begin_send raced (C-3, N-3), both queue orders: exactly one wins; never an old-revision send after a won supersede; a sending job is never touched"
# a real new revision $1 of VAR1 (clone of revision 1, qc_pass outcome, same image binding) made active; revision 1 is made active/latest again afterwards (restore)
rev_to() { q <<SQL
do \$\$ declare r public.cv_variant_revisions; t text := 'c7a race text $1';
begin
  select * into r from public.cv_variant_revisions where variant_id='$VAR1' and revision=1;
  if $1 > 1 then
    insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
      values (r.workspace_id, r.hub_id, r.variant_id, $1, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, 'human_edit', t, '[]'::jsonb, encode(sha256(convert_to(t,'UTF8')),'hex'), r.qc_code_version);
    insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
      select b.workspace_id, b.hub_id, b.variant_id, $1, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id=r.variant_id and b.revision=1;
  end if;
  perform contentpilot_private.cv_add_outcome(r.workspace_id, r.hub_id, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, r.variant_id, $1);
  update public.cv_variants set active_revision=$1, pointer_seq=pointer_seq+1 where id=r.variant_id;
end \$\$;
SQL
}
generous; owner_on true # the CP08 hook is already `allow` here (set at the top, as in 4b)
for r in $(seq $RACE_ROUNDS); do
  D=$(nd $((5000 + r)) 1); park "$D"
  read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "round $r: claim returned nothing"
  rev_to $((1000 + r))
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
  if [ $((r % 2)) = 0 ]; then
    bg sp w ${APP}w_sp "select public.pq_supersede_revision('$VAR1')::text;"; blocked 1
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 2
  else
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg sp w ${APP}w_sp "select public.pq_supersede_revision('$VAR1')::text;"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  [ "$(rc sp)" = 0 ] || fail "round $r: supersede errored: $(out sp)"
  S=$(st "$D"); N=$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'"); REV=$(q -c "select revision from public.pq_deliveries where id='$D'")
  # the pointer already moved, so begin_send can never reach `sending`: whichever of the two gets the row lock first, the old revision is not sent
  # (begin_send first => its own H1 re-check holds it h1_stale, supersede then finds it held on the old revision and moves it; supersede first => begin_send is stale_lease)
  [ "$S" = held ] && [ "$N" = 0 ] && [ "$REV" = $((1000 + r)) ] || fail "round $r: old revision must not be sendable: state=$S attempts=$N revision=$REV: $(out sp) $(out bs)"
  grep -q '"result": "superseded"' $TMP/o_sp.out && { grep -q CP710 $TMP/o_bs.out || grep -q h1_stale $TMP/o_bs.out; } || fail "round $r: unexpected outcomes: $(out sp) $(out bs)"
  [ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR1' and repost_epoch=$((5000 + r))")" = 1 ] || fail "round $r: a second job exists"
  echo "ok - round $r: exactly one winner ($S, attempts=$N, revision=$REV)"
  rev_to 1; wipe
done
# begin_send committed first (pointer still on revision 1): the job is `sending`; a later pointer move + supersede must refuse and keep every fact (N-3)
D=$(nd 799 1); park "$D"; read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "sending-first: claim returned nothing"
w ${APP}w_bs1 "select public.pq_begin_send('$D','$T',$F)::text;" >/dev/null || fail "sending-first: begin_send failed"
rev_to 60
w ${APP}w_sp1 "select public.pq_supersede_revision('$VAR1')::text;" >$TMP/o_sp1.out || fail "sending-first: supersede errored"
grep -q '"result": "refused"' $TMP/o_sp1.out || fail "sending-first: supersede must refuse: $(cat $TMP/o_sp1.out)"
[ "$(st "$D")" = sending ] && [ "$(q -c "select revision from public.pq_deliveries where id='$D'")" = 1 ] && [ "$(q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$D'")" = 1 ] || fail "sending-first: the sending job must be untouched"
echo "ok - begin_send first: sending job refused by supersede, revision/state/attempt untouched"
rev_to 1; wipe
wipe

echo "-- 4t. C-3b: the REAL CP06 RPC activate_variant_revision (manager, authenticated) races pq_begin_send / pq_claim_deliveries (no direct pointer update)"
[ "$(q -c "select enabled from contentpilot_private.cp06_hub_settings where workspace_id='$WS' and hub_id='$HUB'")" = t ] || fail "C-3b needs CP06 enabled for the disposable hub (fixture of 99v)"
# candidate revision $1 of VAR1: a valid clone of revision 1 (text, image binding, qc_pass outcome, passing differentiation round for the CURRENT input set);
# the pointer is NOT moved here: only activate_variant_revision (called by the contenders below) may move it
cand() { q <<SQL
do \$\$ declare r public.cv_variant_revisions; t text := 'c3b race text $1'; h text; rd integer;
begin
  select * into r from public.cv_variant_revisions where variant_id='$VAR1' and revision=1;
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
    values (r.workspace_id, r.hub_id, r.variant_id, $1, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, 'human_edit', t, '[]'::jsonb, encode(sha256(convert_to(t,'UTF8')),'hex'), r.qc_code_version);
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
    select b.workspace_id, b.hub_id, b.variant_id, $1, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id=r.variant_id and b.revision=1;
  perform contentpilot_private.cv_add_outcome(r.workspace_id, r.hub_id, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, r.variant_id, $1);
  h := contentpilot_private.cv_diff_set_hash(r.selection_id);
  select coalesce(max(round),0)+1 into rd from public.cv_differentiation_rounds where selection_id=r.selection_id;
  insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256)
    values (r.workspace_id, r.hub_id, r.selection_id, rd, h, encode(sha256(convert_to('c3b-$1','UTF8')),'hex'));
  insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
    values (r.workspace_id, r.hub_id, r.selection_id, rd, r.channel_id, r.story_id, r.variant_id, $1, 'pass');
end \$\$;
SQL
}
ptr() { q -c "select pointer_seq from public.cv_variants where id='$VAR1'"; }
act_sql() { echo "select public.activate_variant_revision('$WS','$HUB','$VAR1',$1,$2)::text;"; }
generous
# Part A (RACE_ROUNDS rounds; fresh revision 2001.. and epoch 7001.. per round): begin_send vs activate, both queue orders (odd: begin_send holds the variant FOR SHARE and waits on the delivery row, activate waits for the variant
# FOR UPDATE; even: both wait on a variant row lock, activate first). Required: both complete (no deadlock/error), the pointer CAS succeeds, the old revision is never sent.
for r in $(seq $RACE_ROUNDS); do
  N=$((2000 + r)); D=$(nd $((7000 + r)) 1); park "$D"
  read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "C-3b round $r: claim returned nothing"
  cand $N; SEQ=$(ptr)
  H_open
  if [ $((r % 2)) = 1 ]; then
    H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg av wo ${APP}w_av "$(act_sql $N $SEQ)"; blocked 2
  else
    H_send "begin; select 1 from public.cv_variants where id='$VAR1' for update;"; H_ready
    bg av wo ${APP}w_av "$(act_sql $N $SEQ)"; blocked 1
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  [ "$(rc av)" = 0 ] || fail "C-3b round $r: activate_variant_revision failed: $(out av)"
  [ "$(q -c "select active_revision from public.cv_variants where id='$VAR1'")" = $N ] || fail "C-3b round $r: pointer must be on $N"
  S=$(st "$D"); A=$(att "$D"); REASON=$(q -c "select coalesce(held_reason,'') from public.pq_deliveries where id='$D'")
  # The candidate's qc_pass outcome (required by activate_variant_revision) already makes revision 1 stale for H1 (latest outcome is for another revision), and the
  # pointer then moves: whichever contender queues first, the old revision must never reach `sending`.
  [ "$S" = held ] && [ "$REASON" = h1_stale ] && [ "$A" = 0 ] && [ "$(rc bs)" = 0 ] || fail "C-3b round $r: old revision must be held(h1_stale) with 0 attempts, got $S/$REASON/$A: $(out bs)"
  [ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR1' and repost_epoch=$((7000 + r))")" = 1 ] || fail "C-3b round $r: a second job exists"
  echo "ok - C-3b round $r (activate vs begin_send): $S, attempts=$A, held_reason=$REASON, pointer=$N"
  rev_to 1; wipe
done
# Part B: claim vs activate, then begin_send with whatever the claim returned: the old revision is NEVER sent once the pointer moved (final state is always held(h1_stale), 0 attempts)
for c in $(seq $RACE_ROUNDS); do
  N=$((3000 + c)); D=$(nd $((9000 + c)) 1); park "$D"; cand $N; SEQ=$(ptr)
  H_open; H_send "begin; select 1 from public.cv_variants where id='$VAR1' for update;"; H_ready
  if [ $((c % 2)) = 1 ]; then
    bg av wo ${APP}w_av "$(act_sql $N $SEQ)"; blocked 1
    bg cl w ${APP}w_cl "select (j->0->>'lease_token')||' '||(j->0->>'fence') from (select public.pq_claim_deliveries('$WS',6) j) s;"; blocked 2
  else
    bg cl w ${APP}w_cl "select (j->0->>'lease_token')||' '||(j->0->>'fence') from (select public.pq_claim_deliveries('$WS',6) j) s;"; blocked 1
    bg av wo ${APP}w_av "$(act_sql $N $SEQ)"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  [ "$(rc av)" = 0 ] && [ "$(rc cl)" = 0 ] || fail "C-3b claim round $c: av=$(out av) cl=$(out cl)"
  read -r T F <<<"$(out cl)"
  if [ -n "$T" ]; then w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;" >$TMP/o_bs2.out 2>&1 || true; fi # a leased row reaches begin_send with the pre-move token
  S=$(st "$D"); A=$(att "$D"); REASON=$(q -c "select coalesce(held_reason,'') from public.pq_deliveries where id='$D'")
  [ "$S" = held ] && [ "$REASON" = h1_stale ] && [ "$A" = 0 ] || fail "C-3b claim round $c: old revision must not be sendable after the pointer moved: $S/$REASON/$A"
  echo "ok - C-3b round $c (activate vs claim, leased=$([ -n "$T" ] && echo yes || echo no)): held(h1_stale), 0 attempts"
  rev_to 1; wipe
done
wipe

echo "-- 4u. C-5: expire vs finish at the lease edge. Clock semantics (RPC source): finish is live iff lease_expires_at > clock_timestamp(); a sweep expires iff lease_expires_at < clock_timestamp(); an exact tie does neither (benign)"
to_sending() { D=$(nd $1 1); park "$D"; read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "C-5: claim returned nothing"; w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;" >/dev/null || fail "C-5: begin_send failed"; }
lease_in() { q -c "update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() + interval '$2' where delivery_id='$1'"; }
lapsed() { for _ in $(seq 100); do [ "$(q -c "select (lease_expires_at < clock_timestamp())::int from contentpilot_private.pq_leases where delivery_id='$1'")" = 1 ] && return 0; sleep 0.1; done; fail "C-5: lease never lapsed"; }
fin_sql() { echo "select public.pq_finish_delivery('$D','$T',$F,$1)::text;"; }
waitrc() { for _ in $(seq 150); do [ -f "$TMP/o_$1.rc" ] && return 0; sleep 0.1; done; fail "C-5: $1 never finished"; }
ext() { q -c "select coalesce(external_post_id,'-') from public.pq_deliveries where id='$1'"; }
aout() { q -c "select coalesce(outcome,'-')||'/'||(ended_at is not null)::text from public.pq_delivery_attempts where delivery_id='$1' and attempt_no=1"; }
for r in $(seq $RACE_ROUNDS); do
  # A: the lease lapses WHILE finish waits for the row lock; the sweep skips the locked row; finish then finds a lapsed lease => late_report, success recorded exactly once
  to_sending $((1000 + r * 10 + 1)); lease_in "$D" '500 milliseconds'
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
  bg fn w ${APP}w_fn "$(fin_sql "'sent','c5-a$r'")"; blocked 1
  lapsed "$D"; rm -f "$TMP/o_ex.rc"; bg ex w ${APP}w_ex "select public.pq_expire_leases('$WS')::text;"; waitrc ex
  grep -q '"requeued": 0' $TMP/o_ex.out && grep -q '"outcome_unknown": 0' $TMP/o_ex.out || fail "C-5 A$r: the sweep must skip the locked row: $(out ex)"
  H_send "rollback;"; H_close; wait
  grep -q '"result": "late_report"' $TMP/o_fn.out && [ "$(st "$D")" = reconciled_sent ] && [ "$(ext "$D")" = "c5-a$r" ] && [ "$(aout "$D")" = "late_report/true" ] && [ "$(att "$D")" = 1 ] || fail "C-5 A$r: expected one late_report settlement: $(out fn) $(st "$D") $(aout "$D")"
  w ${APP}w_ex "select public.pq_expire_leases('$WS')::text;" | grep -q '"outcome_unknown": 0' && [ "$(st "$D")" = reconciled_sent ] || fail "C-5 A$r: a later sweep must not touch a settled delivery"
  # B: lease live => finish wins (sent); a sweep racing it expires nothing
  to_sending $((1000 + r * 10 + 2)); lease_in "$D" '60 seconds'
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
  bg fn w ${APP}w_fn "$(fin_sql "'sent','c5-b$r'")"; blocked 1
  rm -f "$TMP/o_ex.rc"; bg ex w ${APP}w_ex "select public.pq_expire_leases('$WS')::text;"; waitrc ex
  grep -q '"outcome_unknown": 0' $TMP/o_ex.out || fail "C-5 B$r: a live lease must not be expired: $(out ex)"
  H_send "rollback;"; H_close; wait
  grep -q '"result": "settled"' $TMP/o_fn.out && [ "$(st "$D")" = sent ] && [ "$(ext "$D")" = "c5-b$r" ] && [ "$(aout "$D")" = "sent/true" ] || fail "C-5 B$r: finish on a live lease must settle sent: $(out fn) $(st "$D")"
  # C: the sweep wins (outcome_unknown, fence+1); the old token's success is then a late_report once; a second report cannot overwrite it
  to_sending $((1000 + r * 10 + 3)); expire_lease "$D"
  w ${APP}w_ex "select public.pq_expire_leases('$WS')::text;" | grep -q '"outcome_unknown": 1' && [ "$(st "$D")" = outcome_unknown ] || fail "C-5 C$r: the sweep must move the sending row to outcome_unknown"
  [ "$(aout "$D")" = "-/false" ] || [ "$(aout "$D")" = "unknown/false" ] || [ "$(q -c "select ended_at is null from public.pq_delivery_attempts where delivery_id='$D' and attempt_no=1")" = t ] || fail "C-5 C$r: the attempt must stay open"
  w ${APP}w_fn "$(fin_sql "'sent','c5-c$r'")" | grep -q '"result": "late_report"' && [ "$(st "$D")" = reconciled_sent ] && [ "$(ext "$D")" = "c5-c$r" ] || fail "C-5 C$r: late success must settle once"
  X=$(w ${APP}w_fn "$(fin_sql "'sent','c5-other$r'")" 2>&1 || true); echo "$X" | grep -q CP710 && [ "$(ext "$D")" = "c5-c$r" ] || fail "C-5 C$r: a second report must be stale_lease and not overwrite: $X"
  # D: the sweep wins, then a late FAILURE report proves nothing: no write, outcome_unknown and the open attempt are kept
  to_sending $((1000 + r * 10 + 4)); expire_lease "$D"
  w ${APP}w_ex "select public.pq_expire_leases('$WS')::text;" >/dev/null
  w ${APP}w_fn "$(fin_sql "'rejected', null, 'late_nope'")" | grep -q '"result": "late_failure_ignored"' && [ "$(st "$D")" = outcome_unknown ] \
    && [ "$(q -c "select ended_at is null from public.pq_delivery_attempts where delivery_id='$D' and attempt_no=1")" = t ] || fail "C-5 D$r: a late failure must be ignored and keep the unknown evidence"
  echo "ok - C-5 round $r: A lapse-while-waiting=>late_report, B live=>sent, C sweep first=>unknown then one late_report, D late failure ignored"
  wipe
done
wipe

echo "-- 4c. rate bucket and channel cap under two racing claims (N-RL, C-6): platform bucket holds ONE token, two sessions claim two different channels"
generous; bk platform telegram 1 0
D1=$(nd 0 1); D2=$(nd 0 2)
q -c "update public.pq_deliveries set next_attempt_at = now()-interval '1 minute' where id in ('$D1','$D2')"
H_open; H_send "begin; $ADV"; H_ready
bg r1 w ${APP}w_r1 "select jsonb_array_length(public.pq_claim_deliveries('$WS',6))::text;"
bg r2 w ${APP}w_r2 "select jsonb_array_length(public.pq_claim_deliveries('$WS',6))::text;"
blocked 2
H_send "commit;"; H_close; wait
[ "$(rc r1)$(rc r2)" = 00 ] || fail "claims failed: $(out r1) $(out r2)"
[ "$(( $(out r1) + $(out r2) ))" = 1 ] || fail "exactly ONE lease for ONE platform token (no overdraw): $(out r1) $(out r2)"
[ "$(tok platform telegram)" = 0 ] || fail "platform bucket must be exactly drained, got $(tok platform telegram)"
[ "$(q -c "select count(*) from public.pq_deliveries where id in ('$D1','$D2') and state='leased'")" = 1 ] || fail "one leased row"
[ "$(q -c "select count(*) from public.pq_deliveries where id in ('$D1','$D2') and state='queued' and attempt_count=0 and next_attempt_at > now()+interval '3000 seconds'")" = 1 ] || fail "the other row is delayed with NO attempt consumed"
echo "ok - 2 racing claims, 1 platform token: 1 lease, bucket 0, loser delayed without an attempt"
wipe

echo "-- 4d. channel in-flight cap (1): two rows of the SAME channel, two racing claims => exactly one lease"
generous
D1=$(nd 0 1); D2=$(nd 1 1)
q -c "update public.pq_deliveries set next_attempt_at = now()-interval '1 minute' where id in ('$D1','$D2')"
H_open; H_send "begin; $ADV"; H_ready
bg c1 w ${APP}w_c1 "select jsonb_array_length(public.pq_claim_deliveries('$WS',6))::text;"
bg c2 w ${APP}w_c2 "select jsonb_array_length(public.pq_claim_deliveries('$WS',6))::text;"
blocked 2
H_send "commit;"; H_close; wait
[ "$(( $(out c1) + $(out c2) ))" = 1 ] || fail "channel cap 1 exceeded: $(out c1) $(out c2)"
[ "$(q -c "select count(*) from public.pq_deliveries where channel_id='$CH1' and state in ('leased','sending')")" = 1 ] || fail "one in flight on the channel"
echo "ok - channel cap holds under racing claims"
wipe

echo "-- 4e. a claim that rolls back debits nothing (no double debit) and a retry then debits exactly once"
generous; bk channel $CH1 2 0; bk bot $CH1 2 0; bk platform telegram 2 0
D1=$(nd 0 1); park "$D1"
w ${APP}w_rb "begin; select public.pq_claim_deliveries('$WS',6); rollback;" >/dev/null
[ "$(st "$D1")" = queued ] && [ "$(tok channel $CH1)" = 2 ] && [ "$(tok bot $CH1)" = 2 ] && [ "$(tok platform telegram)" = 2 ] || fail "rolled-back claim must leave state and every bucket untouched"
w ${APP}w_rb2 "select public.pq_claim_deliveries('$WS',6)::text;" >/dev/null
[ "$(st "$D1")" = leased ] && [ "$(tok channel $CH1)" = 1 ] && [ "$(tok bot $CH1)" = 1 ] && [ "$(tok platform telegram)" = 1 ] || fail "committed claim debits exactly one token per bucket"
echo "ok - rollback leaves buckets at 2; the committed claim debits exactly 1 each"
generous
wipe

echo "-- 4f. fairness across HUBs/channels under 3 racing claims with p_limit=1 and ONE platform token left for 2 rows: rank (aged, then oldest), never UUID order or session order"
# X: aged row of HUB C; Y: older row of channel 1; Z: newest row of channel 2. Adversarial: Z must hold the SMALLEST uuid (id order would serve it first).
q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$HUBC',true) \g /dev/null
SQL
for k in "channel $CHX" "bot $CHX"; do set -- $k; q -c "insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) values ('$WS','$1','$2',1000,1000,1000) on conflict (workspace_id, scope_kind, scope_key) do update set tokens=1000, capacity=1000, refill_per_sec=1000, updated_at=clock_timestamp()"; done
for try in $(seq 30); do
  wipe; generous
  X=$(q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUBC', v.story_id, v.channel_id, 'telegram', v.id, 0, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version, encode(sha256(convert_to('$WS|$HUBC|'||v.story_id||'|'||v.channel_id||'|0','UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1) join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id
  where v.id = '${XV[0]}' returning id;
SQL
)
  X=$(echo "$X" | head -1); q -c "update public.pq_deliveries set state='queued' where id='$X'"
  Y=$(nd 0 1); Z=$(nd 0 2)
  [ "$(q -c "select '$Z'::uuid < least('$X'::uuid,'$Y'::uuid)")" = t ] && break
done
[ "$(q -c "select '$Z'::uuid < least('$X'::uuid,'$Y'::uuid)")" = t ] || fail "could not build the adversarial uuid order"
q -c "update public.pq_deliveries set next_attempt_at = case id when '$X' then now()-interval '20 minutes' when '$Y' then now()-interval '2 minutes' else now()-interval '1 minute' end where id in ('$X','$Y','$Z')"
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"; q -c "delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
bk platform telegram 2 0
H_open; H_send "begin; $ADV"; H_ready
for i in 1 2 3; do bg f$i w ${APP}w_f$i "select jsonb_array_length(public.pq_claim_deliveries('$WS',1))::text;"; done
blocked 3
H_send "commit;"; H_close; wait
for i in 1 2 3; do [ "$(rc f$i)" = 0 ] || fail "fairness claim $i failed: $(out f$i)"; done
[ "$(( $(out f1) + $(out f2) + $(out f3) ))" = 2 ] || fail "exactly 2 leases for 2 platform tokens: $(out f1) $(out f2) $(out f3)"
[ "$(st "$X")" = leased ] && [ "$(st "$Y")" = leased ] && [ "$(st "$Z")" = queued ] || fail "winners must be the aged row and the older row, not the smallest uuid: X=$(st "$X") Y=$(st "$Y") Z=$(st "$Z")"
[ "$(tok platform telegram)" = 0 ] || fail "platform bucket drained exactly, got $(tok platform telegram)"
[ "$(q -c "select count(*) from public.pq_deliveries where id='$Z' and attempt_count=0 and next_attempt_at > now()+interval '3000 seconds'")" = 1 ] || fail "the loser is delayed with no attempt consumed"
[ "$(q -c "select count(*) from contentpilot_private.pq_fair_state where workspace_id='$WS' and hub_id in ('$HUB','$HUBC')")" = 2 ] || fail "both HUBs recorded as served"
echo "ok - 3 sessions, p_limit=1, 2 tokens: aged HUB-C row + older channel-1 row served, smallest-uuid row delayed without an attempt"
generous
wipe

echo "-- 4g. P-7 fairness: HUB A holds 1000 due rows (all OLDER), HUB C holds 10 younger rows; p_limit=1 claims, each lease settled before the next; K = 2 claims"
for k in "channel $CHX" "bot $CHX"; do bk $k 1000 1000; done
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"; q -c "delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
# real FKs/triggers; rows are inserted held, then queued (what CP08's release will do). A: variant $VAR1 epochs 1..1000, 9 min old (not aged) minus g ms; C: variant ${XV[0]} epochs 1..10, 1 min old
for spec in "$HUB $VAR1 1000 9 minutes" "$HUBC ${XV[0]} 10 1 minute"; do set -- $spec
  q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$1', v.story_id, v.channel_id, 'telegram', v.id, g, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|$1|'||v.story_id||'|'||v.channel_id||'|'||g,'UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id, generate_series(1,$3) g
  where v.id = '$2';
update public.pq_deliveries set state='queued', next_attempt_at = now() - interval '$4 $5' - repost_epoch * interval '1 millisecond' where hub_id='$1' and state='held' and workspace_id='$WS';
SQL
done
[ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUB' and state='queued'")" = 1000 ] && [ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUBC' and state='queued'")" = 10 ] || fail "P-7 fixture must be 1000 + 10 queued rows"
K_FIRST=0; SERVED_C=0
for n in $(seq 20); do
  R=$(w ${APP}w_p7 "select (j->0->>'delivery_id')||' '||(j->0->>'hub_id') from (select public.pq_claim_deliveries('$WS',1) j) s;")
  set -- $R; [ -n "${1:-}" ] || fail "P-7 claim $n returned no lease (HUB C rows served so far: $SERVED_C)"
  if [ "$2" = "$HUBC" ]; then SERVED_C=$((SERVED_C + 1)); [ "$K_FIRST" = 0 ] && K_FIRST=$n; fi
  q <<SQL
$(as $OWNER)
select public.pq_cancel('$1','p7') \g /dev/null
SQL
done
[ "$K_FIRST" -ge 1 ] && [ "$K_FIRST" -le 2 ] || fail "P-7: HUB C first served at claim $K_FIRST (K=2)"
[ "$SERVED_C" = 10 ] || fail "P-7: round-robin must serve all 10 HUB C rows in the first 20 claims, got $SERVED_C"
echo "ok - P-7: 1000 older HUB A rows vs 10 HUB C rows, p_limit=1: HUB C first served at claim $K_FIRST (K=2), all 10 served within 20 claims"
wipe
generous

echo "-- 4h. C-9 / C-1: 16 workers claim at the same instant (all blocked on one holder, then released)"
# n rows (queued, due) for variant $2 of HUB $1; real FKs/triggers
bulk() { q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$1', v.story_id, v.channel_id, 'telegram', v.id, g, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|$1|'||v.story_id||'|'||v.channel_id||'|'||g,'UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id, generate_series(1,$3) g
  where v.id = '$2';
update public.pq_deliveries set state='queued', next_attempt_at = now() - interval '1 minute' where workspace_id='$WS' and state='held';
SQL
}
race16() { # $1 = sql each worker runs; all 16 sessions are blocked on the claim advisory lock before the holder releases
  H_open; H_send "begin; $ADV"; H_ready
  for i in $(seq 16); do bg k$i w ${APP}w_k$i "$1"; done
  blocked 16
  H_send "commit;"; H_close; wait
  for i in $(seq 16); do [ "$(rc k$i)" = 0 ] || fail "worker $i failed: $(out k$i)"; done
  grep -qi deadlock $TMP/o_k*.out && fail "deadlock reported"
  cat $TMP/o_k*.out | grep -E '^[0-9a-f]{8}-' | sort > $TMP/k_ids.txt
}
CLAIM6="select e->>'delivery_id' from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e;"
for plat in 4 2; do
  wipe; generous
  [ "$plat" = 2 ] && q -c "insert into contentpilot_private.pq_config (workspace_id, key, value) values ('$WS','inflight_platform',2) on conflict (workspace_id, key) do update set value = 2"
  bulk $HUB $VAR1 10; bulk $HUB $VAR2 10; bulk $HUBC ${XV[0]} 10
  race16 "$CLAIM6"
  N=$(wc -l < $TMP/k_ids.txt)
  [ "$(uniq -d $TMP/k_ids.txt | wc -l)" = 0 ] || fail "C-1: a delivery was leased twice"
  [ "$N" = "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='leased'")" ] || fail "C-1: leases reported ($N) differ from leased rows"
  [ "$N" = "$([ $plat = 4 ] && echo 3 || echo 2)" ] || fail "C-9: with platform ceiling $plat and 3 channels exactly $([ $plat = 4 ] && echo 3 || echo 2) may be in flight, got $N"
  [ "$(q -c "select coalesce(max(c),0) from (select count(*) c from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') group by channel_id) s")" -le 1 ] || fail "C-9: channel ceiling exceeded"
  [ "$(q -c "select coalesce(max(c),0) from (select count(*) c from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') group by hub_id) s")" -le 2 ] || fail "C-9: HUB ceiling exceeded"
  echo "ok - C-9: 16 simultaneous workers, platform ceiling $plat: $N leases, no duplicate, channel<=1, HUB<=2"
done
q -c "delete from contentpilot_private.pq_config where workspace_id='$WS' and key='inflight_platform'"
wipe; generous
bulk $HUB $VAR1 20; bulk $HUB $VAR2 20; bulk $HUBC ${XV[0]} 20
# each worker claims and settles (cancel) 12 times, in one transaction, so the ceilings keep freeing up
race16 "create temp table got(id uuid);
do \$\$ declare e jsonb; i int; begin for i in 1..12 loop
  for e in select jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) loop
    insert into got values ((e->>'delivery_id')::uuid);
    perform set_config('request.jwt.claim.sub','$OWNER',false); perform public.pq_cancel((e->>'delivery_id')::uuid,'c1'); perform set_config('request.jwt.claim.sub','$DW',false);
  end loop; end loop; end \$\$;
select id from got;"
[ "$(wc -l < $TMP/k_ids.txt)" = 60 ] && [ "$(uniq -d $TMP/k_ids.txt | wc -l)" = 0 ] || fail "C-1: 60 jobs must be claimed exactly once by 16 workers, got $(wc -l < $TMP/k_ids.txt) ($(uniq -d $TMP/k_ids.txt | wc -l) duplicates)"
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='cancelled'")" = 60 ] || fail "C-1: all 60 jobs settled"
echo "ok - C-1: 16 workers, 60 jobs over 3 channels/2 HUBs: each claimed exactly once, total = jobs, no deadlock"
wipe; generous

# ---- B.1 fixtures: extra HUBs with real CP06-pipeline stories (lib/cp07_hub.sql + lib/cp07_one_channel.sql; no FK/trigger bypass) ----
LIB="$(cd "$(dirname "$0")/.." && pwd)/lib"
# $1 name, $2 slug, $3 channels, $4 first unique story number, $5 telegram target base => prints the hub id; HUB enabled for the queue, every channel has full rate buckets
mkhub() {
  local h c n=$4
  h=$(q -v hname="$1" -v hslug="$2" -v cnt="$3" -v tgbase="$5" -f "$LIB/cp07_hub.sql" | tail -1); [ -n "$h" ] || fail "mkhub $1: no hub id"
  for c in $(q -c "select id from public.social_channels where hub_id='$h' order by name"); do
    q -v hubc="$h" -v chx="$c" -v n="$n" -f "$LIB/cp07_one_channel.sql" >/dev/null || fail "mkhub $1: story $n failed"
    n=$((n + 1))
  done
  q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$h',true) \g /dev/null
SQL
  q -c "insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) select '$WS', k.k, c.id::text, 1000, 1000, 1000 from public.social_channels c, (values ('channel'),('bot')) k (k) where c.hub_id='$h' on conflict (workspace_id, scope_kind, scope_key) do update set tokens=1000, capacity=1000, refill_per_sec=1000, updated_at=clock_timestamp()"
  echo "$h"
}
# a QUEUED, due row for every variant of hub $1 (optionally restricted by SQL condition $3 on v), $2 old; 1 ms apart so the order is strict. Real FKs/triggers, rows inserted held then queued as CP08's release will.
qrows() {
  q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$1', v.story_id, v.channel_id, 'telegram', v.id, 0, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|$1|'||v.story_id||'|'||v.channel_id||'|0','UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id
  where v.hub_id = '$1' and (${3:-true});
update public.pq_deliveries d set state='queued', next_attempt_at = now() - interval '$2' - o.rn * interval '1 millisecond'
  from (select id, row_number() over (order by id) rn from public.pq_deliveries where hub_id='$1' and state='held') o where d.id = o.id;
SQL
}

echo "-- 4i. C-1/C-9 DEFAULT platform ceiling 4: 5 eligible channels over 3 HUBs (HUB 2, HUB D 2, HUB C 1), 16 simultaneous workers => exactly 4 distinct leases; the 5th is blocked by the PLATFORM ceiling only; then capacity recovers"
HUBD=$(mkhub "C07 Hub D" c7a-hub-d 2 11 6500000000)
[ "$(q -c "select count(*) from contentpilot_private.pq_config where workspace_id='$WS' and key like 'inflight_%'")" = 0 ] || fail "4i must run on the DEFAULT ceilings (no inflight_* override)"
bk channel $CHX 1000 1000; bk bot $CHX 1000 1000
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"; q -c "delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
qrows $HUB '5 minutes' "v.id in ('$VAR1','$VAR2')"; qrows $HUBD '5 minutes'; qrows $HUBC '1 minute' "v.id = '${XV[0]}'"
[ "$(q -c "select count(distinct channel_id) from public.pq_deliveries where workspace_id='$WS' and state='queued' and next_attempt_at <= now()")" = 5 ] || fail "4i fixture: 5 eligible channels"
[ "$(q -c "select count(distinct hub_id) from public.pq_deliveries where workspace_id='$WS' and state='queued'")" = 3 ] || fail "4i fixture: 3 HUBs"
race16 "$CLAIM6"
N=$(wc -l < $TMP/k_ids.txt)
LATE=$(q -c "select id from public.pq_deliveries where channel_id='$CHX'")
[ "$N" = 4 ] && [ "$(uniq -d $TMP/k_ids.txt | wc -l)" = 0 ] || fail "C-9: default platform ceiling 4 => exactly 4 distinct leases, got $N"
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='leased'")" = 4 ] && [ "$(q -c "select count(distinct channel_id) from public.pq_deliveries where workspace_id='$WS' and state='leased'")" = 4 ] || fail "C-9: 4 leased rows on 4 distinct channels"
[ "$(st "$LATE")" = queued ] || fail "C-9: the 5th (youngest) row must stay queued, got $(st "$LATE")"
# the platform ceiling is the ONLY limit that blocks the 5th: its channel and HUB have nothing in flight, its buckets are full, it is due, no attempt consumed, no delay
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') and (channel_id='$CHX' or hub_id='$HUBC')")" = 0 ] || fail "C-9: 5th's channel/HUB must have nothing in flight"
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') and platform='telegram'")" = 4 ] || fail "C-9: platform in flight must be exactly 4"
[ "$(q -c "select count(*) from public.pq_deliveries where id='$LATE' and attempt_count=0 and next_attempt_at <= now()")" = 1 ] || fail "C-9: 5th must be undelayed with no attempt consumed (not a rate shortage)"
[ "$(tok channel $CHX | cut -d. -f1)" -ge 1 ] && [ "$(tok bot $CHX | cut -d. -f1)" -ge 1 ] && [ "$(tok platform telegram | cut -d. -f1)" -ge 1 ] || fail "C-9: 5th's buckets must have tokens"
[ "$(q -c "select coalesce(max(c),0) from (select count(*) c from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') group by hub_id) s")" -le 2 ] || fail "C-9: HUB ceiling exceeded"
echo "ok - C-9: 16 workers, default platform ceiling: exactly 4 distinct leases (HUB<=2, channel<=1), the 5th blocked by the platform ceiling alone"
# capacity recovery: settle one lease, the next claim leases exactly the 5th
L=$(head -1 $TMP/k_ids.txt)
q <<SQL
$(as $OWNER)
select public.pq_cancel('$L','c4i') \g /dev/null
SQL
R=$(w ${APP}w_rec "select e->>'delivery_id' from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e;")
[ "$R" = "$LATE" ] || fail "C-9 recovery: freed capacity must lease exactly the 5th row, got '$R'"
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending')")" = 4 ] || fail "C-9 recovery: platform back at exactly 4"
echo "ok - C-9: capacity recovery: one lease settled => the blocked 5th is leased, in flight back at exactly 4"
wipe; generous

echo "-- 4j. P-7 with >500 ELIGIBLE CHANNELS: HUB E holds 520 channels, one due row each, ALL older than HUB C's 3 rows; p_limit=1, each lease settled before the next; K = 2"
HUBE=$(mkhub "C07 Hub E" c7a-hub-e 520 100 6400000000)
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"; q -c "delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
qrows $HUBE '9 minutes'; qrows $HUBC '1 minute'
[ "$(q -c "select count(distinct channel_id) from public.pq_deliveries where workspace_id='$WS' and state='queued' and next_attempt_at <= now()")" = 521 ] || fail "4j fixture: 520 + 1 eligible channels (>500)"
[ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUBC' and state='queued'")" = 3 ] || fail "4j fixture: 3 HUB C rows"
K_FIRST=0; SERVED_C=0; SERVED_E=0
for n in $(seq 12); do
  R=$(w ${APP}w_p7b "select (j->0->>'delivery_id')||' '||(j->0->>'hub_id') from (select public.pq_claim_deliveries('$WS',1) j) s;")
  set -- $R; [ -n "${1:-}" ] || fail "P-7 (520 channels) claim $n returned no lease"
  if [ "$2" = "$HUBC" ]; then SERVED_C=$((SERVED_C + 1)); [ "$K_FIRST" = 0 ] && K_FIRST=$n; else SERVED_E=$((SERVED_E + 1)); fi
  q <<SQL
$(as $OWNER)
select public.pq_cancel('$1','p7b') \g /dev/null
SQL
done
[ "$K_FIRST" -ge 1 ] && [ "$K_FIRST" -le 2 ] || fail "P-7 (520 channels): the small HUB C was first served at claim $K_FIRST (K=2; 0 = starved behind the 500-row shortlist)"
[ "$SERVED_C" = 3 ] && [ "$SERVED_E" = 9 ] || fail "P-7 (520 channels): HUB C 3 rows + HUB E 9 rows expected in 12 claims, got C=$SERVED_C E=$SERVED_E"
echo "ok - P-7: 520 older eligible channels (HUB E) vs 1 channel (HUB C), p_limit=1: HUB C first served at claim $K_FIRST (K=2), all 3 rows within 12 claims, HUB E not starved ($SERVED_E served)"
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"; q -c "delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
wipe; generous

echo "-- 4k. C.2b cp2: per-CHANNEL fairness inside ONE HUB: HUB F holds 521 eligible channels (>500), one due row each. The COLD channel (never served, YOUNGEST row = rank 521 by age, i.e. behind the 500-row cut of the old age-only shortlist) must be leased at claim 1; the 520 hot channels are then served in clock order, NOT age order (clocks are seeded adversarially: the OLDEST row was served most recently)"
HUBF=$(mkhub "C07 Hub F" c7a-hub-f 521 700 6600000000)
qrows $HUBF '9 minutes'
q <<SQL
insert into contentpilot_private.pq_channel_fair_state (workspace_id, hub_id, channel_id, last_served_at)
select '$WS', '$HUBF', t.channel_id, now() - interval '2 hours' + t.o * interval '1 second'
  from (select channel_id, row_number() over (order by next_attempt_at desc, id) o from public.pq_deliveries where hub_id='$HUBF' and state='queued') t where t.o > 1;
SQL
COLD=$(q -c "select channel_id from public.pq_deliveries where hub_id='$HUBF' and state='queued' order by next_attempt_at desc, id limit 1")
[ "$(q -c "select count(distinct channel_id) from public.pq_deliveries where hub_id='$HUBF' and state='queued' and next_attempt_at <= now()")" = 521 ] || fail "4k fixture: 521 eligible channels in ONE HUB"
[ "$(q -c "select count(*) from contentpilot_private.pq_channel_fair_state where workspace_id='$WS' and channel_id='$COLD'")" = 0 ] || fail "4k fixture: the cold channel has no clock"
EXPECT=$(q -c "select string_agg(channel_id::text, ' ' order by o) from (select channel_id, row_number() over (order by next_attempt_at desc, id) o from public.pq_deliveries where hub_id='$HUBF' and state='queued') t where o between 2 and 7")
GOT=""
for n in $(seq 7); do
  R=$(w ${APP}w_p7c "select (j->0->>'delivery_id')||' '||(j->0->>'channel_id') from (select public.pq_claim_deliveries('$WS',1) j) s;")
  set -- $R; [ -n "${1:-}" ] || fail "4k claim $n returned no lease"
  [ "$n" = 1 ] && [ "$2" != "$COLD" ] && fail "4k: the cold channel was not leased at claim 1 (starved behind 520 older hot channels): got $2"
  [ "$n" -gt 1 ] && GOT="$GOT${GOT:+ }$2"
  q <<SQL
$(as $OWNER)
select public.pq_cancel('$1','p7c') \g /dev/null
SQL
done
[ "$GOT" = "$EXPECT" ] || fail "4k: hot channels must follow the clock (least recently served first), not age. expected [$EXPECT] got [$GOT]"
[ "$(q -c "select count(*) from contentpilot_private.pq_channel_fair_state where workspace_id='$WS' and last_served_at > now() - interval '1 minute'")" = 7 ] || fail "4k: the clock is written exactly for the 7 leased channels"
echo "ok - 4k: 521 eligible channels in one HUB: cold channel served at claim 1, then 6 hot channels in clock order (adversarial vs age), clock written only for leased rows"
# rollback of a claim leaves the clock untouched: a claim whose transaction aborts must not advance any channel clock
BEFORE=$(q -c "select md5(string_agg(channel_id::text || last_served_at::text, ',' order by channel_id)) from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'")
q <<SQL
$(as $DW)
begin; select public.pq_claim_deliveries('$WS',1) \g /dev/null
rollback;
SQL
AFTER=$(q -c "select md5(string_agg(channel_id::text || last_served_at::text, ',' order by channel_id)) from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'")
[ "$BEFORE" = "$AFTER" ] || fail "4k: a rolled-back claim advanced a channel clock"
echo "ok - 4k: rolled-back claim leaves every channel clock unchanged"
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'; delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
wipe; generous

echo "-- 4l. repeated hot-channel replenishment (REAL clock, nothing preseeded): HUB G has 6 hot channels whose served row is replaced by a NEW (older, 8 min, not aged) row after every claim, and 1 cold channel with ONE younger row. p_limit=1, 60 claims. Derived bound (design 3 round-robin by last_served_at; assumption: no channel is aged, rows older than the aging threshold are absent; 7 eligible channels): every channel is served once in the first 7 claims (K=7, cold included), afterwards every window of 6 consecutive claims serves each hot channel exactly once"
HUBG=$(mkhub "C07 Hub G" c7a-hub-g 7 3000 6700000000)
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'; delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
COLDG=$(q -c "select id from public.social_channels where hub_id='$HUBG' order by name desc limit 1")
qrows $HUBG '8 minutes' "v.channel_id <> '$COLDG'"; qrows $HUBG '1 minute' "v.channel_id = '$COLDG'"
[ "$(q -c "select count(*) from public.pq_deliveries where hub_id='$HUBG' and state='queued'")" = 7 ] && [ "$(q -c "select count(distinct channel_id) from public.pq_deliveries where hub_id='$HUBG' and state='queued'")" = 7 ] || fail "4l fixture: 7 channels, one queued row each"
SEQ=""
for n in $(seq 60); do
  R=$(w ${APP}w_p7d "select (j->0->>'delivery_id')||' '||(j->0->>'channel_id') from (select public.pq_claim_deliveries('$WS',1) j) s;")
  set -- $R; [ -n "${1:-}" ] || fail "4l claim $n returned no lease"
  SEQ="$SEQ${SEQ:+ }$2"
  q <<SQL
$(as $OWNER)
select public.pq_cancel('$1','p7d') \g /dev/null
SQL
  if [ "$2" != "$COLDG" ]; then
    q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUBG', v.story_id, v.channel_id, 'telegram', v.id, $n, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|$HUBG|'||v.story_id||'|'||v.channel_id||'|$n','UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id
  where v.channel_id = '$2';
update public.pq_deliveries set state='queued', next_attempt_at = now() - interval '8 minutes' where hub_id='$HUBG' and state='held' and channel_id='$2';
SQL
  fi
done
set -- $SEQ
FIRST7=$(printf '%s\n' "$@" | head -7 | sort -u | wc -l)
[ "$FIRST7" = 7 ] || fail "4l: the first 7 claims must serve all 7 channels once (K=7), got $FIRST7 distinct: $SEQ"
[ "$(printf '%s\n' "$@" | grep -c "$COLDG")" = 1 ] || fail "4l: the cold channel has one row and must be served exactly once"
for i in $(seq 8 60); do
  W=$(printf '%s\n' "$@" | sed -n "$((i - 5)),${i}p" | sort -u | wc -l)
  [ "$W" = 6 ] || fail "4l: window of 6 claims ending at $i does not serve 6 distinct hot channels (starvation / hot channel served twice): $SEQ"
done
echo "ok - 4l: 60 claims with continuous replenishment of 6 older hot channels: cold channel served within the first 7 claims (real clock, nothing preseeded), then strict round-robin (every 6-claim window = 6 distinct channels)"
q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'; delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS'"
wipe; generous

echo "-- 5g. C.2b cp4: C-1/C-9, C-4, C-6, C-10 at $RACE_ROUNDS real rounds each (design §8: every C case >= 200 rounds). One round = one fresh fixture, one forced interleaving, one asserted outcome (assertions are NOT counted as rounds)"
race_n() { # $1 workers (C-1: 2..16), $2 sql each runs; all are seen BLOCKED on the claim advisory lock before the holder releases
  rm -f "$TMP"/o_k*.out "$TMP"/o_k*.rc
  H_open; H_send "begin; $ADV"; H_ready
  for i in $(seq "$1"); do bg k$i w ${APP}w_k$i "$2"; done
  blocked "$1"
  H_send "commit;"; H_close; wait
  for i in $(seq "$1"); do [ "$(rc k$i)" = 0 ] || fail "worker $i of $1 failed: $(out k$i)"; done
  grep -qi deadlock "$TMP"/o_k*.out && fail "deadlock reported"
  cat "$TMP"/o_k*.out | grep -E '^[0-9a-f]{8}-' | sort > "$TMP/k_ids.txt" || true
}
# ---- C-1 / C-9: 2..16 workers (rotating), DEFAULT ceilings, 5 channels / 3 HUBs, 5 due jobs: always exactly 4 distinct leases, never a duplicate, ceilings never exceeded
T0=$SECONDS
wipe; generous; bk channel $CHX 1000 1000; bk bot $CHX 1000 1000
[ "$(q -c "select count(*) from contentpilot_private.pq_config where workspace_id='$WS' and key like 'inflight_%'")" = 0 ] || fail "5g must run on the DEFAULT ceilings"
for r in $(seq $RACE_ROUNDS); do
  wipe; q -c "delete from contentpilot_private.pq_fair_state where workspace_id='$WS'"
  qrows $HUB '5 minutes' "v.id in ('$VAR1','$VAR2')"; qrows $HUBD '5 minutes'; qrows $HUBC '1 minute' "v.id = '${XV[0]}'"
  NW=$((2 + r % 15))
  race_n $NW "$CLAIM6"
  [ "$(wc -l < "$TMP/k_ids.txt")" = 4 ] && [ "$(uniq -d "$TMP/k_ids.txt" | wc -l)" = 0 ] || fail "C-1/C-9 round $r ($NW workers): exactly 4 distinct leases expected, got $(wc -l < "$TMP/k_ids.txt") ($(uniq -d "$TMP/k_ids.txt" | wc -l) duplicates)"
  [ "$(q -c "select count(*)||'/'||count(distinct channel_id)||'/'||(select max(c) from (select count(*) c from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') group by hub_id) s) from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending')")" = 4/4/2 ] \
    || fail "C-1/C-9 round $r: 4 in flight on 4 distinct channels, max 2 per HUB (pigeonhole: 4 over 3 HUBs forces 2)"
done
echo "ok - C-1/C-9: $RACE_ROUNDS rounds, 2..16 workers (round r uses 2+r%15), default platform ceiling 4, 5 channels/3 HUBs: every round exactly 4 distinct leases, 0 duplicate, channel<=1, HUB<=2 ($((SECONDS - T0))s)"
wipe; generous
# ---- C-4: 4 parallel enqueues of ONE logical key, every round a fresh key => exactly 1 created + 3 existing, exactly 1 row
T0=$SECONDS
for r in $(seq $RACE_ROUNDS); do
  wipe
  rm -f "$TMP"/o_k*.out "$TMP"/o_k*.rc
  H_open; H_send "begin; $ADV"; H_ready
  for i in 1 2 3 4; do bg k$i w ${APP}w_k$i "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"; done
  blocked 4; H_send "commit;"; H_close; wait
  for i in 1 2 3 4; do [ "$(rc k$i)" = 0 ] || fail "C-4 round $r: enqueue $i failed: $(out k$i)"; done
  [ "$(cat "$TMP"/o_k?.out | grep -c '"result": "created"')" = 1 ] && [ "$(cat "$TMP"/o_k?.out | grep -c '"result": "existing"')" = 3 ] || fail "C-4 round $r: expected 1 created + 3 existing"
  [ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0")" = 1 ] || fail "C-4 round $r: exactly one row per logical key"
done
echo "ok - C-4: $RACE_ROUNDS rounds of 4 parallel enqueues of one logical key: always 1 created + 3 existing, exactly 1 row ($((SECONDS - T0))s)"
wipe
# ---- C-6: platform bucket holds ONE token (no refill); 2..4 claims race for two due rows on different channels => exactly 1 lease, bucket exactly drained (count by lease = mock send count), loser delayed without an attempt
T0=$SECONDS
for r in $(seq $RACE_ROUNDS); do
  wipe; generous; bk platform telegram 1 0
  D1=$(nd 0 1); D2=$(nd 0 2)
  q -c "update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id in ('$D1','$D2')"
  NC=$((2 + r % 3))
  rm -f "$TMP"/o_k*.out "$TMP"/o_k*.rc
  H_open; H_send "begin; $ADV"; H_ready
  for i in $(seq $NC); do bg k$i w ${APP}w_k$i "select jsonb_array_length(public.pq_claim_deliveries('$WS',6))::text;"; done
  blocked $NC; H_send "commit;"; H_close; wait
  T=0; for i in $(seq $NC); do [ "$(rc k$i)" = 0 ] || fail "C-6 round $r: claim $i failed: $(out k$i)"; T=$((T + $(out k$i))); done
  [ "$T" = 1 ] || fail "C-6 round $r: exactly ONE lease for ONE platform token (no overdraw), got $T"
  [ "$(tok platform telegram)" = 0 ] || fail "C-6 round $r: bucket must be exactly drained, got $(tok platform telegram)"
  [ "$(q -c "select count(*) filter (where state='leased')||'/'||count(*) filter (where state='queued' and attempt_count=0 and next_attempt_at > now()+interval '3000 seconds') from public.pq_deliveries where id in ('$D1','$D2')")" = 1/1 ] || fail "C-6 round $r: 1 leased + 1 delayed with no attempt consumed"
done
echo "ok - C-6: $RACE_ROUNDS rounds, 2..4 racing claims on a 1-token platform bucket: always exactly 1 lease, bucket 0, loser delayed with no attempt ($((SECONDS - T0))s)"
wipe; generous
# ---- C-10: retention cleanup vs enqueue of the same logical key, both start orders (the first contender is seen blocked before the second starts)
T0=$SECONDS
for r in $(seq $RACE_ROUNDS); do
  wipe
  q <<SQL
set session_replication_role = replica;
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key, state, completed_at, external_post_id)
values ('$WS','$HUB','$STORY','$CH2','telegram','$VAR2',0,1,'$SNAP2','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH2|0','UTF8')),'hex'),'sent', now()-interval '91 days','ext-c10');
SQL
  rm -f "$TMP"/o_cl.* "$TMP"/o_en.*
  H_open; H_send "begin; $ADV"; H_ready
  if [ $((r % 2)) = 0 ]; then
    bg cl w ${APP}w_cl "select public.pq_retention_cleanup('$WS')::text;"; blocked 1
    bg en w ${APP}w_en "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"
  else
    bg en w ${APP}w_en "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"; blocked 1
    bg cl w ${APP}w_cl "select public.pq_retention_cleanup('$WS')::text;"
  fi
  blocked 2; H_send "commit;"; H_close; wait
  [ "$(rc cl)" = 0 ] && [ "$(rc en)" = 0 ] || fail "C-10 round $r: cleanup/enqueue failed: $(out cl) / $(out en)"
  grep -q '"deleted": 1' "$TMP/o_cl.out" || fail "C-10 round $r: cleanup must delete the sent row: $(out cl)"
  grep -Eq '"result": "(already_sent|existing)"' "$TMP/o_en.out" || fail "C-10 round $r: enqueue must answer already_sent or the old row, never create: $(out en)"
  [ "$(q -c "select (select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0)||'/'||(select count(*) from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS' and channel_id='$CH2' and repost_epoch=0)")" = 0/1 ] || fail "C-10 round $r: no row for a sent key and exactly one tombstone"
done
echo "ok - C-10: $RACE_ROUNDS rounds of retention cleanup vs enqueue of one sent key, both start orders: always already_sent/old row, never a new row, tombstone always written ($((SECONDS - T0))s)"
wipe; generous; owner_on true

echo "-- 5. hammer: claim / expire / enqueue / heartbeat from 5 sessions, no deadlock"
nd 0 1 >/dev/null; D=$(nd 0 2)
gen() { for i in $(seq 25); do
  echo "select public.pq_claim_deliveries('$WS',6) \\g /dev/null"
  echo "select public.pq_expire_leases('$WS') \\g /dev/null"
  echo "select public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1) \\g /dev/null"
  echo "do \$\$ begin perform public.pq_heartbeat('$D', gen_random_uuid(), 1); exception when sqlstate 'CP710' then null; end \$\$;"
done; }
for i in 1 2 3 4 5; do bg h$i w ${APP}w_h$i "$(gen)"; done; wait
for i in 1 2 3 4 5; do [ "$(rc h$i)" = 0 ] || fail "hammer session $i failed (deadlock?): $(out h$i)"; done
grep -qi deadlock $TMP/o_h?.out && fail "deadlock reported"
echo "ok - 5 sessions x 100 statements: no deadlock, no error"
wipe
owner_on true
echo "-- 5b. C-10 retention cleanup vs enqueue of the same logical key (4 rounds, alternating start order): never a new row for a sent key"
for i in 1 2 3 4; do
  wipe
  q <<SQL
set session_replication_role = replica;
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key, state, completed_at, external_post_id)
values ('$WS','$HUB','$STORY','$CH2','telegram','$VAR2',0,1,'$SNAP2','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH2|0','UTF8')),'hex'),'sent', now()-interval '91 days','ext-c10');
SQL
  H_open; H_send "begin; $ADV"; H_ready
  if [ $((i % 2)) = 0 ]; then
    bg cl w ${APP}w_cl "select public.pq_retention_cleanup('$WS')::text;"; sleep 0.5
    bg en w ${APP}w_en "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"
  else
    bg en w ${APP}w_en "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;"; sleep 0.5
    bg cl w ${APP}w_cl "select public.pq_retention_cleanup('$WS')::text;"
  fi
  blocked 2
  H_send "commit;"; H_close; wait
  [ "$(rc cl)" = 0 ] && [ "$(rc en)" = 0 ] || fail "round $i: cleanup/enqueue failed: $(out cl) / $(out en)"
  grep -q '"deleted": 1' $TMP/o_cl.out || fail "round $i: cleanup must delete the sent row: $(out cl)"
  grep -Eq '"result": "(already_sent|existing)"' $TMP/o_en.out || fail "round $i: enqueue must answer already_sent or the old row, never create: $(out en)"
  [ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0")" = 0 ] || fail "round $i: a row exists for a sent key after cleanup"
  [ "$(q -c "select count(*) from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS' and channel_id='$CH2' and repost_epoch=0")" = 1 ] || fail "round $i: tombstone missing"
  w ${APP}w_x "select public.pq_enqueue_delivery('$WS','$HUB','$VAR2',1)::text;" | grep -q already_sent || fail "round $i: later enqueue must answer already_sent"
done
echo "ok - cleanup vs enqueue: 4 rounds, never a held row for a sent key, tombstone always written"
wipe
owner_on true
echo "-- 5c. lifecycle sweep / retention / claim / expire / enqueue interleave from 5 sessions in both start orders: no deadlock, deadline anchored on unknown_since"
wipe
owner_on true
q <<SQL
set session_replication_role = replica;
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key, state, completed_at, external_post_id)
values ('$WS','$HUB','$STORY','$CH2','telegram','$VAR2',0,1,'$SNAP2','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH2|0','UTF8')),'hex'),'sent', now()-interval '91 days','ext-c5c');
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key, state, unknown_since, updated_at)
values ('$WS','$HUB','$STORY','$CH1','telegram','$VAR1',9,1,'$SNAP1','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|9','UTF8')),'hex'),'outcome_unknown', now()-interval '30 hours', now());
SQL
lc() { for i in $(seq 20); do
  if [ "$1" = a ]; then echo "select public.pq_sweep_needs_manual('$WS') \\g /dev/null"; echo "select public.pq_retention_cleanup('$WS') \\g /dev/null"
  else echo "select public.pq_retention_cleanup('$WS') \\g /dev/null"; echo "select public.pq_sweep_needs_manual('$WS') \\g /dev/null"; fi
  echo "select public.pq_claim_deliveries('$WS',6) \\g /dev/null"
  echo "select public.pq_expire_leases('$WS') \\g /dev/null"
  echo "select public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1) \\g /dev/null"
done; }
bg l1 w ${APP}w_l1 "$(lc a)"; bg l2 w ${APP}w_l2 "$(lc b)"; bg l3 w ${APP}w_l3 "$(lc a)"; bg l4 w ${APP}w_l4 "$(lc b)"; bg l5 w ${APP}w_l5 "$(lc a)"; wait
for i in 1 2 3 4 5; do [ "$(rc l$i)" = 0 ] || fail "lifecycle session $i failed (deadlock?): $(out l$i)"; done
grep -qi deadlock $TMP/o_l?.out && fail "deadlock reported"
[ "$(q -c "select state from public.pq_deliveries where variant_id='$VAR1' and repost_epoch=9")" = needs_manual ] || fail "the 30h-old unknown (fresh updated_at) must be needs_manual exactly once"
[ "$(q -c "select count(*) from public.pq_deliveries where variant_id='$VAR2' and repost_epoch=0")" = 0 ] || fail "old sent row must be cleaned"
[ "$(q -c "select count(*) from contentpilot_private.pq_audit_log where action='pq_sweep_needs_manual' and detail->>'delivery_id' = (select id::text from public.pq_deliveries where variant_id='$VAR1' and repost_epoch=9)")" = 1 ] || fail "sweep must audit exactly once"
echo "ok - 5 sessions x 100 lifecycle statements in both orders: no deadlock; one sweep, one tombstone"
wipe
echo "-- 5d. C-7: a worker backend is killed (pg_terminate_backend) at EVERY stage; state must be consistent, sending => outcome_unknown, 0 re-sends"
# A "worker" is one real session that stays inside its statement (pg_sleep) so the kill lands mid-transaction. Mock only: there is no send path, so
# "external effect" = a delivery_attempt that is `sending`/has an external id; a stage that never committed begin_send must leave 0 of them.
kill_worker() { # $1 app name; waits until the session sleeps, kills exactly that backend, waits for it to vanish
  for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='$1' and wait_event='PgSleep'")" = 1 ] && break; sleep 0.2; done
  [ "$(q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name='$1' and wait_event='PgSleep'")" = 1 ] || fail "worker $1 was not in its stage"
  for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='$1'")" = 0 ] && return 0; sleep 0.2; done; fail "killed worker $1 still connected"
}
att() { q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$1'"; }
# stage A: killed right after the claim committed (state leased, no attempt) => lease expiry requeues, another worker claims with a newer fence
D=$(nd 0 1); park "$D"
read -r T1 F1 <<<"$(claim1)"
bg wa w ${APP}w_ka "select pg_sleep(120);"; kill_worker ${APP}w_ka; wait
[ "$(st "$D")" = leased ] && [ "$(att "$D")" = 0 ] || fail "stage A: a killed leased worker must leave leased/0 attempts, got $(st "$D")/$(att "$D")"
expire_lease "$D"; w ${APP}w_xa "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = queued ] && [ "$(att "$D")" = 0 ] || fail "stage A: expiry must requeue without an attempt, got $(st "$D")/$(att "$D")"
park "$D"; read -r T2 F2 <<<"$(claim1)"
[ -n "$T2" ] && [ "$F2" -gt "$F1" ] || fail "stage A: a second worker must claim with a newer fence ($F1 -> $F2)"
echo "ok - C-7 stage 1 (leased): worker killed, lease expiry requeued with 0 attempts, re-claimed with fence $F1 -> $F2"
wipe
# stage B: killed INSIDE begin_send's transaction (before its commit) => rolled back: still leased, 0 attempts, 0 external effect
D=$(nd 0 1); park "$D"; read -r T1 F1 <<<"$(claim1)"
bg wb w ${APP}w_kb "begin; select public.pq_begin_send('$D','$T1',$F1)::text; select pg_sleep(120);"; kill_worker ${APP}w_kb; wait
[ "$(st "$D")" = leased ] && [ "$(att "$D")" = 0 ] || fail "stage B: uncommitted begin_send must roll back, got $(st "$D")/$(att "$D")"
expire_lease "$D"; w ${APP}w_xb "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = queued ] && [ "$(att "$D")" = 0 ] || fail "stage B: expiry must requeue, got $(st "$D")/$(att "$D")"
echo "ok - C-7 stage 2 (inside begin_send, uncommitted): rolled back, leased/0 attempts, requeued safely"
wipe
# stage C: begin_send COMMITTED, worker killed while "calling the provider" => sending; expiry => outcome_unknown; NEVER requeued, NEVER claimable
D=$(nd 0 1); park "$D"; read -r T1 F1 <<<"$(claim1)"
w ${APP}w_bs "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
bg wc w ${APP}w_kc "select pg_sleep(120);"; kill_worker ${APP}w_kc; wait
[ "$(st "$D")" = sending ] && [ "$(att "$D")" = 1 ] || fail "stage C: committed begin_send must leave sending/1 attempt, got $(st "$D")/$(att "$D")"
expire_lease "$D"; w ${APP}w_xc "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = outcome_unknown ] || fail "stage C: a lapsed sending lease must be outcome_unknown, got $(st "$D")"
park "$D"; [ "$(w ${APP}w_rc "select jsonb_array_length(public.pq_claim_deliveries('$WS',6));")" = 0 ] || fail "stage C: an outcome_unknown delivery must not be claimable (blind resend)"
[ "$(st "$D")" = outcome_unknown ] && [ "$(att "$D")" = 1 ] || fail "stage C: no second attempt may exist, got $(st "$D")/$(att "$D")"
echo "ok - C-7 stage 3 (after begin_send): outcome_unknown, not claimable, exactly 1 attempt (0 duplicate external effect)"
# stage D: killed INSIDE finish's transaction (before commit) on a live sending lease => rolled back: still sending; expiry => outcome_unknown
wipe
D=$(nd 0 1); park "$D"; read -r T1 F1 <<<"$(claim1)"
w ${APP}w_bs2 "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
bg wd w ${APP}w_kd "begin; select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-killed')::text; select pg_sleep(120);"; kill_worker ${APP}w_kd; wait
[ "$(st "$D")" = sending ] && [ "$(q -c "select external_post_id is null from public.pq_deliveries where id='$D'")" = t ] || fail "stage D: an uncommitted finish must roll back to sending with no external id"
expire_lease "$D"; w ${APP}w_xd "select public.pq_expire_leases('$WS')::text;" >/dev/null
[ "$(st "$D")" = outcome_unknown ] && [ "$(att "$D")" = 1 ] || fail "stage D: expiry must give outcome_unknown / 1 attempt, got $(st "$D")/$(att "$D")"
echo "ok - C-7 stage 4 (before finish commit): rolled back, then outcome_unknown, 1 attempt"
# stage E: a revived worker's late success on the outcome_unknown row settles exactly once (reconciled_sent), no new attempt
w ${APP}w_le "select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-late-c7')::text;" >/dev/null || true
S=$(st "$D")
{ [ "$S" = reconciled_sent ] && [ "$(att "$D")" = 1 ]; } || fail "stage E: late success after a kill must reconcile exactly once with 1 attempt, got $S/$(att "$D")"
echo "ok - C-7 stage 5 (late report after kill): reconciled_sent, still 1 attempt"
[ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()")" = 0 ] || fail "C-7 left sessions behind"
wipe
echo "-- 5h. C-7 at $RACE_ROUNDS rounds: every round kills one REAL worker backend; the stage rotates (round r => stage 1+r%5), so each of the 5 stages is hit $((RACE_ROUNDS / 5)) times at the default 200 (a round = one kill, never an assertion)"
T0=$SECONDS
for r in $(seq $RACE_ROUNDS); do
  wipe; D=$(nd 0 1); park "$D"; read -r T1 F1 <<<"$(claim1)"; [ -n "$T1" ] || fail "C-7 round $r: claim returned nothing"
  case $((r % 5)) in
    1) # leased, killed after the committed claim => expiry requeues with 0 attempts, a new claim gets a newer fence
      bg wa w ${APP}w_ka "select pg_sleep(120);"; kill_worker ${APP}w_ka; wait
      [ "$(st "$D")/$(att "$D")" = leased/0 ] || fail "C-7 r$r stage 1: got $(st "$D")/$(att "$D")"
      expire_lease "$D"; w ${APP}w_xa "select public.pq_expire_leases('$WS')::text;" >/dev/null
      [ "$(st "$D")/$(att "$D")" = queued/0 ] || fail "C-7 r$r stage 1: expiry must requeue, got $(st "$D")/$(att "$D")"
      park "$D"; read -r T2 F2 <<<"$(claim1)"; [ -n "$T2" ] && [ "$F2" -gt "$F1" ] || fail "C-7 r$r stage 1: newer fence expected ($F1 -> ${F2:-none})" ;;
    2) # killed INSIDE begin_send before its commit => rolled back
      bg wb w ${APP}w_kb "begin; select public.pq_begin_send('$D','$T1',$F1)::text; select pg_sleep(120);"; kill_worker ${APP}w_kb; wait
      [ "$(st "$D")/$(att "$D")" = leased/0 ] || fail "C-7 r$r stage 2: uncommitted begin_send must roll back, got $(st "$D")/$(att "$D")"
      expire_lease "$D"; w ${APP}w_xb "select public.pq_expire_leases('$WS')::text;" >/dev/null
      [ "$(st "$D")/$(att "$D")" = queued/0 ] || fail "C-7 r$r stage 2: expiry must requeue, got $(st "$D")/$(att "$D")" ;;
    3) # begin_send committed, killed while "calling the provider" => outcome_unknown, never claimable, 1 attempt
      w ${APP}w_bs "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
      bg wc w ${APP}w_kc "select pg_sleep(120);"; kill_worker ${APP}w_kc; wait
      [ "$(st "$D")/$(att "$D")" = sending/1 ] || fail "C-7 r$r stage 3: got $(st "$D")/$(att "$D")"
      expire_lease "$D"; w ${APP}w_xc "select public.pq_expire_leases('$WS')::text;" >/dev/null
      park "$D"; [ "$(w ${APP}w_rc "select jsonb_array_length(public.pq_claim_deliveries('$WS',6));")" = 0 ] || fail "C-7 r$r stage 3: an outcome_unknown delivery was claimable (blind resend)"
      [ "$(st "$D")/$(att "$D")" = outcome_unknown/1 ] || fail "C-7 r$r stage 3: got $(st "$D")/$(att "$D")" ;;
    4) # killed INSIDE finish before its commit => back to sending with no external id, then outcome_unknown
      w ${APP}w_bs2 "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
      bg wd w ${APP}w_kd "begin; select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-killed')::text; select pg_sleep(120);"; kill_worker ${APP}w_kd; wait
      [ "$(q -c "select state||'/'||(external_post_id is null) from public.pq_deliveries where id='$D'")" = sending/true ] || fail "C-7 r$r stage 4: uncommitted finish must roll back to sending, no external id"
      expire_lease "$D"; w ${APP}w_xd "select public.pq_expire_leases('$WS')::text;" >/dev/null
      [ "$(st "$D")/$(att "$D")" = outcome_unknown/1 ] || fail "C-7 r$r stage 4: got $(st "$D")/$(att "$D")" ;;
    0) # late report from the revived worker after the kill => reconciled_sent exactly once, still 1 attempt
      w ${APP}w_bs3 "select public.pq_begin_send('$D','$T1',$F1)::text;" >/dev/null
      bg we w ${APP}w_ke "select pg_sleep(120);"; kill_worker ${APP}w_ke; wait
      expire_lease "$D"; w ${APP}w_xe "select public.pq_expire_leases('$WS')::text;" >/dev/null
      [ "$(st "$D")" = outcome_unknown ] || fail "C-7 r$r stage 5: expected outcome_unknown before the late report, got $(st "$D")"
      w ${APP}w_le "select public.pq_finish_delivery('$D','$T1',$F1,'sent','post-late-c7')::text;" >/dev/null || true
      [ "$(st "$D")/$(att "$D")" = reconciled_sent/1 ] || fail "C-7 r$r stage 5: late success must reconcile once with 1 attempt, got $(st "$D")/$(att "$D")" ;;
  esac
  [ "$(q -c "select count(*) from public.pq_delivery_attempts a join public.pq_deliveries d on d.id = a.delivery_id where d.workspace_id='$WS' and a.external_post_id is not null")" -le 1 ] || fail "C-7 round $r: more than one external id (duplicate effect)"
done
[ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()")" = 0 ] || fail "C-7 left sessions behind"
echo "ok - C-7: $RACE_ROUNDS rounds, one real backend kill per round rotating over 5 stages (~$((RACE_ROUNDS / 5)) each): consistent state, sending => outcome_unknown never claimable, <=1 attempt and <=1 external id per delivery ($((SECONDS - T0))s)"
wipe
echo "-- 5e. C-8: 200 rounds, 7 sessions, every lock-taking RPC at once (pq_supersede_revision, set_pq_hub_enabled, claim, begin_send, finish, cancel, expire, enqueue, heartbeat); 0 deadlock + invariants"
# supersede is included: one session flips VAR1's active pointer between revision 1 and 51 (superuser stands in for CP06 activate) while the misc session calls pq_supersede_revision.
generous; set_hook allow; owner_on true
rev_to 51; rev_to 1 # the flipper below needs a real revision 51 (4s now uses 1000+r, so nothing leaves it behind any more); end on revision 1
q <<SQL
set session_replication_role = replica; -- 240 distinct-epoch queued rows over 2 channels (bulk fixture; the claim/cancel/finish paths under test run for real)
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUB','$STORY', case when g%2=0 then '$CH1'::uuid else '$CH2'::uuid end,'telegram', case when g%2=0 then '$VAR1'::uuid else '$VAR2'::uuid end, g+100, 1,
  case when g%2=0 then '$SNAP1'::uuid else '$SNAP2'::uuid end,'$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|'||(case when g%2=0 then '$CH1' else '$CH2' end)||'|'||(g+100),'UTF8')),'hex')
  from generate_series(1,240) g;
set session_replication_role = default; -- the held->queued transition runs its real trigger
update public.pq_deliveries set state='queued', next_attempt_at=now()-interval '1 minute' where workspace_id='$WS' and repost_epoch>=101;
SQL
RCATCH="exception when others then if sqlstate in ('40P01') then raise; end if; end;"
worker_round() { echo "do \$\$ declare r jsonb; begin for r in select * from jsonb_array_elements(public.pq_claim_deliveries('$WS',2)) loop begin perform public.pq_begin_send((r->>'delivery_id')::uuid,(r->>'lease_token')::uuid,(r->>'fence')::bigint); perform public.pq_finish_delivery((r->>'delivery_id')::uuid,(r->>'lease_token')::uuid,(r->>'fence')::bigint,'sent','c8-'||gen_random_uuid()); $RCATCH end loop; end \$\$;"; }
gen_worker() { for i in $(seq 200); do worker_round; echo "do \$\$ begin perform public.pq_expire_leases('$WS'); $RCATCH \$\$;"; done; }
gen_cancel() { for i in $(seq 200); do echo "do \$\$ declare x uuid; begin select id into x from public.pq_deliveries where workspace_id='$WS' and state in ('queued','leased') and random() < 0.2 order by random() limit 1; if x is not null then perform public.pq_cancel(x,'c8'); end if; $RCATCH \$\$;"; done; }
gen_toggle() { for i in $(seq 200); do echo "do \$\$ begin perform public.set_pq_hub_enabled('$WS','$HUB', ($i % 2 = 0)); $RCATCH \$\$;"; done; echo "select public.set_pq_hub_enabled('$WS','$HUB',true) \\g /dev/null"; }
gen_misc() { for i in $(seq 200); do echo "do \$\$ begin perform public.pq_supersede_revision('$VAR1'); $RCATCH \$\$;"; echo "do \$\$ begin perform public.pq_enqueue_delivery('$WS','$HUB','$VAR1',1); perform public.pq_heartbeat(gen_random_uuid(), gen_random_uuid(), 1); $RCATCH \$\$;"; done; }
for i in 1 2 3; do bg c8w$i w ${APP}w_c8w$i "$(gen_worker)"; done
bg c8c wo ${APP}w_c8c "$(gen_cancel)"
bg c8t wo ${APP}w_c8t "$(gen_toggle)"
bg c8m w ${APP}w_c8m "$(gen_misc)"
{ for i in $(seq 200); do echo "update public.cv_variants set active_revision = $([ $((i % 2)) = 1 ] && echo 51 || echo 1), pointer_seq = pointer_seq + 1 where id = '$VAR1'; select pg_sleep(0.01);"; done; } >"$TMP/ptr.sql"
bg c8p q -f "$TMP/ptr.sql"
wait
for n in c8w1 c8w2 c8w3 c8c c8t c8m c8p; do [ "$(rc $n)" = 0 ] || fail "C-8 session $n failed (deadlock?): $(out $n | head -5)"; done
grep -qi deadlock $TMP/o_c8*.out && fail "C-8: deadlock reported"
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and repost_epoch>=101")" = 240 ] || fail "C-8: 240 fixture rows must still exist"
[ "$(q -c "select count(*) from public.pq_delivery_attempts a join public.pq_deliveries d on d.id=a.delivery_id where d.workspace_id='$WS' and a.external_post_id is not null")" = "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state in ('sent','reconciled_sent')")" ] || fail "C-8: external ids must equal settled sends"
[ "$(q -c "select count(*) from public.pq_deliveries d where workspace_id='$WS' and state='cancelled' and exists (select 1 from public.pq_delivery_attempts a where a.delivery_id=d.id and a.external_post_id is not null)")" = 0 ] || fail "C-8: a cancelled delivery carries an external id"
[ "$(q -c "select count(*) from (select delivery_id from public.pq_delivery_attempts where external_post_id is not null group by 1 having count(*)>1) x")" = 0 ] || fail "C-8: a delivery was sent twice"
[ "$(q -c "select count(*) from (select channel_id from public.pq_deliveries where workspace_id='$WS' and state in ('leased','sending') group by 1 having count(*)>1) x")" = 0 ] || fail "C-8: channel in-flight ceiling exceeded"
[ "$(q -c "select active_revision from public.cv_variants where id='$VAR1'")" = 1 ] || fail "C-8: the pointer flipper must end on revision 1"
[ "$(q -c "select count(*) from public.pq_deliveries d where workspace_id='$WS' and state in ('sending','sent','outcome_unknown','reconciled_sent') and exists (select 1 from public.pq_delivery_attempts a where a.delivery_id=d.id and a.revision <> d.revision)")" = 0 ] || fail "C-8: a delivery that reached the provider changed revision (supersede touched a sender)"
echo "ok - C-8: 200 rounds x 7 sessions incl. supersede ($(q -c "select count(*) from contentpilot_private.pq_audit_log where action='pq_supersede_revision' and workspace_id='$WS'") cumulative supersede audit rows), $(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state in ('sent','reconciled_sent')") sent / $(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='cancelled'") cancelled, 0 deadlock, 0 double send"
wipe
echo "-- 7. mock-only benchmark (phase 4): 120 synthetic deliveries, 2 channels, CP08 hook = test allow, no network. Asserts correctness; the rate is informational only"
generous; set_hook allow
q <<SQL
insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select '$WS','$HUB', v.story_id, v.channel_id, 'telegram', v.id, g, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version, encode(sha256(convert_to('$WS|$HUB|'||v.story_id||'|'||v.channel_id||'|'||g,'UTF8')),'hex')
  from public.cv_variants v join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1) join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id, generate_series(1,60) g
  where v.id in ('$VAR1','$VAR2');
update public.pq_deliveries set state='queued' where workspace_id='$WS' and state='held';
SQL
T0=$(date +%s%N)
w ${APP}w_bench "do \$\$ declare j jsonb; e jsonb; n int := 0; guard int := 0;
begin
  while n < 120 and guard < 400 loop
    guard := guard + 1;
    j := public.pq_claim_deliveries('$WS', 6);
    for e in select * from jsonb_array_elements(j) loop
      perform public.pq_begin_send((e->>'delivery_id')::uuid, (e->>'lease_token')::uuid, (e->>'fence')::bigint);
      perform public.pq_finish_delivery((e->>'delivery_id')::uuid, (e->>'lease_token')::uuid, (e->>'fence')::bigint, 'sent', 'bench-' || (e->>'delivery_id'));
      n := n + 1;
    end loop;
  end loop;
  if n <> 120 then raise exception 'bench drained % of 120', n; end if;
end \$\$;" || fail "benchmark loop failed"
T1=$(date +%s%N)
[ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='sent'")" = 120 ] || fail "all 120 mock deliveries must be sent"
[ "$(q -c "select count(*) from public.pq_delivery_attempts where workspace_id='$WS'")" = 120 ] || fail "exactly one attempt per delivery"
echo "ok - mock benchmark: 120 deliveries claimed/begun/settled in $(( (T1 - T0) / 1000000 )) ms (informational, no provider call)"
restore_hook
wipe

echo "-- 5f. N-8 server-log scan: the disposable PostgreSQL server log (stderr; ERROR + DETAIL + STATEMENT of every failing call of the whole run) holds no synthetic credential envelope and no synthetic variant body"
# Log source: CP07_PG_LOG (file; scripts/test-db.sh sets it for its own throwaway cluster) or, on CI, the postgres service container (docker logs). No readable log = FAIL (never a silent skip).
logsrc() {
  if [ -n "${CP07_PG_LOG:-}" ] && [ -r "$CP07_PG_LOG" ]; then cat "$CP07_PG_LOG"; return 0; fi
  local c; c=$(docker ps -q --filter publish=5432 2>/dev/null | head -1)
  [ -n "$c" ] && docker logs "$c" 2>&1
  return 0
}
logsrc >"$TMP/server.log" 2>/dev/null
[ -s "$TMP/server.log" ] || fail "N-8: no readable PostgreSQL server log (set CP07_PG_LOG or run with a docker service container): the scan must not be skipped"
# Positive control (isolated): a failing statement carrying a unique, non-secret marker lands in the server log as STATEMENT and the scanner must see it.
CTL="cp07logctl$(uuid | tr -d -)"
q -c "select '$CTL'::text, 1/0" >/dev/null 2>&1 || true
for _ in $(seq 50); do logsrc >"$TMP/server.log" 2>/dev/null; [ "$(grep -cF "$CTL" "$TMP/server.log")" -ge 1 ] && break; sleep 0.2; done
[ "$(grep -cF "$CTL" "$TMP/server.log")" -ge 1 ] || fail "N-8 positive control: the scanner did not find a planted marker in the server log (log capture is not working)"
UNPLANTED="cp07logctl$(uuid | tr -d -)"
[ "$(grep -cF "$UNPLANTED" "$TMP/server.log")" = 0 ] || fail "N-8 negative control: an unplanted marker was reported"
# The log is not vacuous: it contains the real error traffic of this suite (CP701/Not allowed/stale-fence style failures of pq_* calls)
[ "$(grep -c "ERROR:.*" "$TMP/server.log")" -ge 10 ] && [ "$(grep -c "pq_" "$TMP/server.log")" -ge 10 ] || fail "N-8: server log has too little pq_* error traffic to be a meaningful scan"
# Canaries (never printed): this workspace's synthetic credential envelopes and variant bodies, single line, >= 15 chars. Written 0600 inside the private temp dir (removed by the EXIT trap).
( umask 077; q -c "select ciphertext from public.channel_credentials where workspace_id='$WS' and ciphertext is not null and char_length(ciphertext) >= 15 and position(E'\n' in ciphertext) = 0" >"$TMP/canary_cred.txt"
  q -c "select rendered_text from public.cv_variant_revisions where workspace_id='$WS' and char_length(rendered_text) >= 15 and position(E'\n' in rendered_text) = 0" >"$TMP/canary_body.txt" )
# the fixtures share ONE synthetic envelope across all channels (many rows, 1 distinct value): >= 1 distinct envelope and >= 2 distinct bodies
[ "$(sort -u "$TMP/canary_cred.txt" | grep -c .)" -ge 1 ] && [ "$(sort -u "$TMP/canary_body.txt" | grep -c .)" -ge 2 ] || fail "N-8: need >= 1 synthetic credential envelope and >= 2 distinct bodies as canaries"
[ "$(grep -cFf "$TMP/canary_cred.txt" "$TMP/server.log")" = 0 ] || fail "N-8: a synthetic credential envelope appears in the PostgreSQL server log"
[ "$(grep -cFf "$TMP/canary_body.txt" "$TMP/server.log")" = 0 ] || fail "N-8: a synthetic variant body appears in the PostgreSQL server log"
echo "ok - N-8 server log: $(wc -l <"$TMP/server.log") log lines scanned (>= 10 pq_* errors), $(sort -u "$TMP/canary_cred.txt" | grep -c .) credential + $(sort -u "$TMP/canary_body.txt" | grep -c .) body canaries absent, positive control found, negative control clean"
rm -f "$TMP/canary_cred.txt" "$TMP/canary_body.txt" "$TMP/server.log"

echo "-- 6. harness hygiene: a forced mid-race failure leaves no session, fifo or temp dir behind"
CHILD=selftest$$
if CP07_FORCE_FAIL=1 CP07_RUN_ID=$CHILD bash "$0" >"$TMP/child.out" 2>&1; then fail "forced-failure child must exit non-zero"; fi
grep -q "forced failure" "$TMP/child.out" || fail "child failed for another reason: $(tail -3 "$TMP/child.out")"
sleep 1
[ "$(q -c "select count(*) from pg_stat_activity where application_name like 'c7a${CHILD}%'")" = 0 ] || fail "child left pg sessions behind"
[ ! -e "/tmp/c7a_$CHILD" ] || fail "child left its temp dir behind"
echo "ok - forced failure reaped: 0 sessions, no temp dir"
owner_on true
echo "CP07 concurrency tests passed"
