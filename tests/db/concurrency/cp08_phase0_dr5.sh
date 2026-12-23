#!/usr/bin/env bash
# CP08 phase 0 / DR-5 committed-state + race regression: REAL separate psql sessions on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a).
# 99zb is one rolled-back transaction, so it cannot show that a recoverable denial is COMMITTED. This script can:
#  A. recoverable deny (hook = deny:quota_exhausted) in session 1; session 2 (a different backend) sees held + exactly 1 audit, 0 attempt, 0 attempt-fence, lease fence +1, stale token refused
#  B. cancel vs begin_send raced 6x, both queue orders, hook = deny:quota_exhausted: deny won => 1 audit + fence +2 (deny, then cancel of the held row);
#     cancel won => 0 audit + fence +1 + begin_send CP710; never an attempt, never a send, outcome always `cancelled`
#  C. hub Off + deny hook => CP701 (feature_disabled), 0 writes (the Off check runs before the hook)
# Determinism as in cp07_queue.sh: a holder session takes the delivery row lock, contenders are seen BLOCKED in pg_stat_activity, then the holder is released.
# The DENY stub hook is restored (and the fixture wiped, hub left ON as cp07_queue.sh leaves it) on success AND on any failure.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
DW=00000000-0000-0000-0000-0000000c7a11
RUN=${CP08_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c8p_$RUN; APP=c8p${RUN//[^0-9a-z]/}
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
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH1'")
STORY=$(q -c "select story_id from public.cv_variants where id='$VAR1'")
SNAP1=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1")
ASSET=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR1' and revision=1")
[ -n "$HUB$CH1$VAR1$ASSET" ] || fail "99u/99v fixture not found"
wipe() { q <<SQL
set session_replication_role = replica;
delete from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS';
delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS';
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
cleanup() {
  exec 9>&- 2>/dev/null || true
  [ -n "${HPID:-}" ] && kill "$HPID" 2>/dev/null || true
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  restore_hook || true # the exact installed hook is restored last
  wipe || true
  owner_on true || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
nd() { # a QUEUED delivery at repost epoch $1 on channel 1
  local id; id=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
values ('$id','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',$1,1,'$SNAP1','$ASSET','telegram_photo',1,
  encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|$1','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$id';
SQL
  echo "$id"
}
park() { q -c "update public.pq_deliveries set next_attempt_at = case when id='$1' then now()-interval '1 minute' else now()+interval '1 hour' end where state='queued'"; }
claim1() { w ${APP}w_c "select (j->0->>'lease_token')||' '||(j->0->>'fence') from (select public.pq_claim_deliveries('$WS',6) j) s;"; }
st() { q -c "select state from public.pq_deliveries where id='$1'"; }
att() { q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$1'"; }
afc() { q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$1'"; }
den() { q -c "select count(*) from contentpilot_private.pq_audit_log where action='pq_send_denied' and detail->>'delivery_id'='$1'"; }
lf() { q -c "select fence from contentpilot_private.pq_leases where delivery_id='$1'"; }
H_open() { rm -f "$HF"; mkfifo "$HF"; PGAPPNAME=${APP}h psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -o /dev/null <"$HF" & HPID=$!; exec 9>"$HF"; }
H_send() { printf '%s\n' "$1" >&9; }
H_ready() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='${APP}h' and state='idle in transaction'")" -ge 1 ] && return 0; sleep 0.2; done; fail "holder never took its lock"; }
H_close() { exec 9>&-; wait "$HPID"; }
blocked() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w\_%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; fail "expected $1 blocked contender(s)"; }
bg() { local n=$1; shift; ( set +e; "$@" >"$TMP/o_$n.out" 2>&1; echo $? >"$TMP/o_$n.rc" ) & }
out() { cat "$TMP/o_$1.out"; }
rc() { cat "$TMP/o_$1.rc"; }

wipe
owner_on true
set_hook 'deny:quota_exhausted'

echo "-- A. committed recoverable denial, observed from a second session"
D=$(nd 1); park "$D"
read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "A: claim returned nothing"
F0=$(lf "$D"); [ "$F0" = "$F" ] || fail "A: lease fence $F0 != claimed fence $F"
w ${APP}w_a "select public.pq_begin_send('$D','$T',$F)::text;" >"$TMP/a.out" 2>&1 || fail "A: deny must return held, not raise: $(cat "$TMP/a.out")"
grep -q '"result": "held"' "$TMP/a.out" && grep -q '"reason": "quota_exhausted"' "$TMP/a.out" || fail "A: result not held/quota_exhausted: $(cat "$TMP/a.out")"
# session 1 has exited, so everything read here is COMMITTED data seen by an unrelated backend
[ "$(st "$D")" = held ] && [ "$(q -c "select held_reason from public.pq_deliveries where id='$D'")" = quota_exhausted ] || fail "A: state not committed as held/quota_exhausted"
[ "$(den "$D")" = 1 ] || fail "A: exactly one committed denial audit expected, got $(den "$D")"
[ "$(att "$D")" = 0 ] && [ "$(afc "$D")" = 0 ] && [ "$(q -c "select attempt_count from public.pq_deliveries where id='$D'")" = 0 ] || fail "A: a denial must not create an attempt / attempt fence / attempt_count"
[ "$(lf "$D")" = $((F + 1)) ] && [ "$(q -c "select count(*) from contentpilot_private.pq_leases where delivery_id='$D' and lease_token is null and worker_id is null")" = 1 ] || fail "A: lease must be dropped with fence exactly +1"
if w ${APP}w_a2 "select public.pq_begin_send('$D','$T',$F)::text;" >"$TMP/a2.out" 2>&1; then fail "A: the old lease token must be stale"; fi
grep -q CP710 "$TMP/a2.out" || fail "A: stale token must raise CP710: $(cat "$TMP/a2.out")"
[ "$(den "$D")" = 1 ] && [ "$(lf "$D")" = $((F + 1)) ] && [ "$(att "$D")" = 0 ] || fail "A: the refused stale call must write nothing"
echo "ok - A: held/quota_exhausted + 1 audit committed and visible from another session; 0 attempt, 0 attempt-fence, fence $F -> $((F + 1)), stale token CP710, no extra write"
wipe

echo "-- B. cancel vs begin_send under a recoverable deny, raced 6x (alternating queue order): exactly one winner, one denial increment only when deny wins"
DENY_WON=0; CANCEL_WON=0
for r in 1 2 3 4 5 6; do
  D=$(nd $((100 + r))); park "$D"
  read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "B round $r: claim returned nothing"
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D' for update;"; H_ready
  if [ $((r % 2)) = 0 ]; then
    bg cx wo ${APP}w_cx "select public.pq_cancel('$D','race')::text;"; blocked 1
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 2
  else
    bg bs w ${APP}w_bs "select public.pq_begin_send('$D','$T',$F)::text;"; blocked 1
    bg cx wo ${APP}w_cx "select public.pq_cancel('$D','race')::text;"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  S=$(st "$D"); N=$(den "$D"); FF=$(lf "$D")
  [ "$S" = cancelled ] || fail "B round $r: final state must be cancelled (a deny never turns into a send), got $S: $(out cx) / $(out bs)"
  [ "$(att "$D")" = 0 ] && [ "$(afc "$D")" = 0 ] || fail "B round $r: no attempt / attempt fence may exist"
  grep -q '"result": "cancelled"' "$TMP/o_cx.out" || fail "B round $r: cancel must report cancelled: $(out cx)"
  if [ "$N" = 1 ]; then # deny won: begin_send committed held + audit, then the click cancelled the held row
    grep -q '"result": "held"' "$TMP/o_bs.out" && [ "$FF" = $((F + 2)) ] || fail "B round $r: deny won => held + fence +2 (deny, cancel) expected: fence $FF from $F, $(out bs)"
    DENY_WON=$((DENY_WON + 1))
  elif [ "$N" = 0 ]; then # cancel won: begin_send found the lease stale
    [ "$(rc bs)" != 0 ] && grep -q CP710 "$TMP/o_bs.out" && [ "$FF" = $((F + 1)) ] || fail "B round $r: cancel won => stale_lease CP710 + fence +1 expected: fence $FF from $F, $(out bs)"
    CANCEL_WON=$((CANCEL_WON + 1))
  else fail "B round $r: $N denial audits (must be 0 or exactly 1)"; fi
  echo "ok - B round $r: cancelled, denial audits=$N, fence $F -> $FF, attempts=0"
  wipe
done
echo "ok - B: 6 races consistent (deny won $DENY_WON, cancel won $CANCEL_WON)"

echo "-- C. CP701: hub Off + recoverable deny hook => feature_disabled, nothing written (Off is checked before the hook)"
D=$(nd 200); park "$D"
read -r T F <<<"$(claim1)"; [ -n "$T" ] || fail "C: claim returned nothing"
owner_on false
if w ${APP}w_c1 "select public.pq_begin_send('$D','$T',$F)::text;" >"$TMP/c.out" 2>&1; then fail "C: begin_send with the hub Off must raise"; fi
grep -q CP701 "$TMP/c.out" || fail "C: expected CP701: $(cat "$TMP/c.out")"
[ "$(st "$D")" = leased ] && [ "$(den "$D")" = 0 ] && [ "$(att "$D")" = 0 ] && [ "$(afc "$D")" = 0 ] && [ "$(lf "$D")" = "$F" ] || fail "C: CP701 must write nothing (state $(st "$D"), audit $(den "$D"), fence $(lf "$D"))"
owner_on true
echo "ok - C: CP701, delivery still leased, 0 audit / 0 attempt / lease fence unchanged"
wipe
echo "CP08 phase 0 DR-5 committed-state and race tests passed"
