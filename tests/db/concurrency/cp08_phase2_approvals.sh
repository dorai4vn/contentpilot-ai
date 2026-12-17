#!/usr/bin/env bash
# CP08 phase 2 concurrency: REAL parallel psql sessions on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a). No provider, no mock send, no network.
# Determinism as in cp07_queue.sh: a holder session takes the lock under test, contenders are seen BLOCKED in pg_stat_activity, then the holder is released (no sleep stands in for ordering).
#  1. request: 5 sessions request the same exact revision at once => exactly 1 row, 1 `requested` + 4 `exists`, ONE request audit; again while approved (all `exists`);
#     after revoke a new request makes a NEW row and the revoked row stays revoked (no resurrection)
#  2. C-1: approve vs supersede, RACE_ROUNDS rounds (200 full / 20 fast; quarter-cycle = pointer moved/unmoved x both queue orders): a stale approval is never approved, never left live
#  3. mixed: 2 bulks (opposite item order) + supersede on each variant + request, 5 live sessions per round => no deadlock, no hidden error, exact state and audit
#  2b. H2: approve vs the real POINTER WRITER (rev_to = revision insert + pointer UPDATE, whose cv_variants trigger revokes in the same tx), RACE_ROUNDS rounds, both queue orders
# Note: since H2 a raw pointer move before the race already revokes the live row, so the 'moved' quarter of section 2 starts from a revoked row (supersede must add nothing: still exactly 1 revoke audit).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
MGR=00000000-0000-0000-0000-0000000c7a02
DW=00000000-0000-0000-0000-0000000c7a11
RACE_ROUNDS=${CP07_RACE_ROUNDS:-200}
MIX_ROUNDS=$((RACE_ROUNDS / 10)); [ "$MIX_ROUNDS" -ge 4 ] || MIX_ROUNDS=4
REQ_ROUNDS=$((RACE_ROUNDS / 20)); [ "$REQ_ROUNDS" -ge 3 ] || REQ_ROUNDS=3
RUN=${CP08_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c8a_$RUN; APP=c8a${RUN//[^0-9a-z]/}
rm -rf "$TMP"; mkdir -m 700 "$TMP"
HF=$TMP/holder.fifo
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
as() { printf '%s\n' "set role authenticated;" "select set_config('request.jwt.claim.sub','$1',false) \\g /dev/null"; }
sess() { local u=$1 app=$2; shift 2; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose <<SQL
$(as "$u")
set lock_timeout='20s'; set statement_timeout='30s';
$*
SQL
}
wm() { sess $MGR "$@"; }
wd() { sess $DW "$@"; }
HUB=$(q -c "select id from public.hubs where workspace_id='$WS' and name='C07 Hub'")
CH1=$(q -c "select (array_agg(id order by name))[1] from public.social_channels where hub_id='$HUB'")
CH2=$(q -c "select (array_agg(id order by name))[2] from public.social_channels where hub_id='$HUB'")
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH1'")
VAR2=$(q -c "select id from public.cv_variants where channel_id='$CH2'")
[ -n "$HUB$CH1$CH2$VAR1$VAR2" ] || fail "99u/99v fixture not found"
LOG0=0; [ -n "${CP07_PG_LOG:-}" ] && LOG0=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)
wipe() { q <<SQL
set session_replication_role = replica;
delete from public.cp08_approvals where workspace_id='$WS';
delete from contentpilot_private.pq_audit_log where workspace_id='$WS' and action like 'cp08_approval_%';
delete from contentpilot_private.cp08_audit_log where workspace_id='$WS' and action='approval_decided';
SQL
}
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
  rev_to 1 >/dev/null 2>&1 || true
  wipe || true
  owner_on true || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
H_open() { rm -f "$HF"; mkfifo "$HF"; PGAPPNAME=${APP}h psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -o /dev/null <"$HF" & HPID=$!; exec 9>"$HF"; }
H_send() { printf '%s\n' "$1" >&9; }
H_ready() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='${APP}h' and state='idle in transaction'")" -ge 1 ] && return 0; sleep 0.2; done; fail "holder never took its lock"; }
H_close() { exec 9>&-; wait "$HPID"; }
dump() { echo "-- diag: pg_stat_activity (named sessions) + contender results" >&2
  q -c "select application_name, state, wait_event_type, wait_event, pg_blocking_pids(pid) from pg_stat_activity where application_name like '${APP}%' order by 1" >&2 || true
  for f in "$TMP"/o_*.rc; do [ -f "$f" ] && echo "$(basename "$f") rc=$(cat "$f") out=$(cat "${f%.rc}.out")" >&2; done; true; }
blocked() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w\_%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; dump; fail "expected $1 blocked contender(s)"; }
bg() { local n=$1; shift; ( set +e; "$@" >"$TMP/o_$n.out" 2>&1; echo $? >"$TMP/o_$n.rc" ) & }
out() { cat "$TMP/o_$1.out"; }
rc() { cat "$TMP/o_$1.rc"; }
settled() { for _ in $(seq 150); do [ -f "$TMP/o_$1.rc" ] && return 0; sleep 0.2; done; fail "session $1 never finished"; }
# a real new revision $1 of VAR1 (clone of revision 1, qc_pass outcome, same image binding) made active (as cp07_queue.sh rev_to)
rev_to() { q <<SQL
do \$\$ declare r public.cv_variant_revisions; t text := 'c8a race text $1';
begin
  select * into r from public.cv_variant_revisions where variant_id='$VAR1' and revision=1;
  if $1 > 1 then
    insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
      values (r.workspace_id, r.hub_id, r.variant_id, $1, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, 'human_edit', t, '[]'::jsonb, encode(sha256(convert_to(t,'UTF8')),'hex'), r.qc_code_version);
    insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
      select b.workspace_id, b.hub_id, b.variant_id, $1, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id=r.variant_id and b.revision=1;
  end if;
  perform contentpilot_private.cv_add_outcome(r.workspace_id, r.hub_id, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, r.variant_id, $1);
  perform contentpilot_private.cv_set_active_revision(r.variant_id, (select pointer_seq from public.cv_variants where id=r.variant_id), $1); -- real CP06 writer (no-op if already there)
end \$\$;
SQL
}
st() { q -c "select status from public.cp08_approvals where id='$1'"; }
live() { q -c "select count(*) from public.cp08_approvals where variant_id='$1' and status in ('pending','approved')"; }
aud() { q -c "select count(*) from contentpilot_private.pq_audit_log where action='cp08_approval_$2' and detail->>'approval_id'='$1'"; }
revoked_aud() { q -c "select coalesce(sum(coalesce((detail->>'count')::int, 1)),0) from contentpilot_private.cp08_audit_log where workspace_id='$WS' and action='approval_decided' and detail->>'to_state'='revoked'"; }
req_sql() { echo "select public.cp08_request_approval('$1',1)::text;"; }
mk() { wm ${APP}w_mk "$(req_sql $1)" | sed -n 's/.*"approval_id": "\([^"]*\)".*/\1/p'; } # fresh pending approval of $1 rev 1
apr_sql() { # approve $1 with its exact server binding
  local ch sn sha; read -r ch sn sha < <(q -F ' ' -c "select channel_id, snapshot_id, content_sha256 from public.cp08_approvals where id='$1'")
  echo "select public.cp08_approve('$1',1,'$ch','$sn','$sha')::text;"
}
bulk_item() { local ch sn sha; read -r ch sn sha < <(q -F ' ' -c "select channel_id, snapshot_id, content_sha256 from public.cp08_approvals where id='$1'"); echo "{\"approval_id\":\"$1\",\"revision\":1,\"channel_id\":\"$ch\",\"snapshot_id\":\"$sn\",\"content_sha256\":\"$sha\"}"; }
wipe; owner_on true; rev_to 1

echo "-- 1. request idempotency: 5 sessions on the same exact revision, released together"
for r in $(seq $REQ_ROUNDS); do
  wipe
  H_open; H_send "begin; select 1 from public.cv_variants where id='$VAR1' for update;"; H_ready
  for i in 1 2 3 4 5; do bg rq$i wm ${APP}w_rq$i "$(req_sql $VAR1)"; done; blocked 5
  H_send "rollback;"; H_close; wait
  for i in 1 2 3 4 5; do [ "$(rc rq$i)" = 0 ] || fail "request round $r: session $i failed: $(out rq$i)"; done
  [ "$(cat $TMP/o_rq*.out | grep -c '"result": "requested"')" = 1 ] && [ "$(cat $TMP/o_rq*.out | grep -c '"result": "exists"')" = 4 ] || fail "request round $r: expected 1 requested + 4 exists: $(cat $TMP/o_rq*.out)"
  [ "$(live $VAR1)" = 1 ] && [ "$(q -c "select count(*) from public.cp08_approvals where variant_id='$VAR1'")" = 1 ] || fail "request round $r: exactly one row expected"
  A=$(q -c "select id from public.cp08_approvals where variant_id='$VAR1'")
  [ "$(cat $TMP/o_rq*.out | grep -c "$A")" = 5 ] && [ "$(aud $A requested)" = 1 ] || fail "request round $r: all 5 must return the one id, exactly one request audit"
  echo "ok - request round $r: 1 row, 1 requested + 4 exists, 1 audit"
done
# approved: still idempotent, nothing recreated
wm ${APP}w_ap "$(apr_sql $A)" | grep -q '"result": "approved"' || fail "approve of the raced row failed"
rm -f $TMP/o_*
H_open; H_send "begin; select 1 from public.cv_variants where id='$VAR1' for update;"; H_ready
for i in 1 2 3 4 5; do bg rq$i wm ${APP}w_rq$i "$(req_sql $VAR1)"; done; blocked 5
H_send "rollback;"; H_close; wait
[ "$(cat $TMP/o_rq*.out | grep -c '"result": "exists"')" = 5 ] && [ "$(cat $TMP/o_rq*.out | grep -c '"status": "approved"')" = 5 ] && [ "$(live $VAR1)" = 1 ] && [ "$(aud $A requested)" = 1 ] && [ "$(st $A)" = approved ] || fail "approved state: 5 x exists/approved, 1 live row, 1 audit expected: $(cat $TMP/o_rq*.out)"
wm ${APP}w_rv "select public.cp08_revoke_approval('$A')::text;" | grep -q '"result": "revoked"' || fail "revoke failed"
B=$(mk $VAR1)
[ -n "$B" ] && [ "$B" != "$A" ] && [ "$(st $A)" = revoked ] && [ "$(st $B)" = pending ] && [ "$(live $VAR1)" = 1 ] && [ "$(aud $A requested)" = 1 ] && [ "$(aud $B requested)" = 1 ] || fail "after revoke: new row expected, old stays revoked, one audit each"
echo "ok - approved => 5 x exists; revoked row never resurrected, a new request is a new row with its own single audit"

echo "-- 2. C-1: approve vs supersede, $RACE_ROUNDS rounds (r%4: 1,2 pointer moved / 3,0 unmoved; r%2: 1 approve queues first, 0 supersede first)"
for r in $(seq $RACE_ROUNDS); do
  wipe; A=$(mk $VAR1); [ -n "$A" ] || fail "C-1 round $r: no approval"
  MOVED=0; case $((r % 4)) in 1|2) MOVED=1; rev_to $((80000 + r));; esac
  # holder = common variant row X (approve and supersede both take cv_variants FOR SHARE first): both demonstrably block, even when the approval row is already terminal
  H_open; H_send "begin; select 1 from public.cv_variants where id='$VAR1' for update;"; H_ready
  if [ $((r % 2)) = 1 ]; then
    bg ap wm ${APP}w_ap "$(apr_sql $A)"; blocked 1
    bg su wd ${APP}w_su "select public.pq_supersede_revision('$VAR1')::text;"; blocked 2
  else
    bg su wd ${APP}w_su "select public.pq_supersede_revision('$VAR1')::text;"; blocked 1
    bg ap wm ${APP}w_ap "$(apr_sql $A)"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  [ "$(rc ap)" = 0 ] && [ "$(rc su)" = 0 ] || fail "C-1 round $r: no session may fail (deadlock?): $(out ap) / $(out su)"
  S=$(st $A)
  if [ $MOVED = 1 ]; then
    [ "$S" = revoked ] && [ "$(aud $A approved)" = 0 ] && [ "$(live $VAR1)" = 0 ] && grep -q '"result": "refused"' $TMP/o_ap.out || fail "C-1 round $r (moved): stale approval must end revoked, never approved: $S $(out ap)"
    [ "$(revoked_aud)" = 1 ] || fail "C-1 round $r (moved): exactly one revoke audit expected, got $(revoked_aud)"
    rev_to 1
  else
    [ "$S" = approved ] && [ "$(aud $A approved)" = 1 ] && [ "$(revoked_aud)" = 0 ] && grep -q '"result": "approved"' $TMP/o_ap.out || fail "C-1 round $r (unmoved): approval must stay approved, no revoke: $S $(out ap)"
  fi
  [ "$(q -c "select count(*) from public.cp08_approvals where variant_id='$VAR1' and status='approved' and revision<>(select active_revision from public.cv_variants where id='$VAR1')")" = 0 ] || fail "C-1 round $r: an approved row of a stale revision survived"
  rm -f $TMP/o_*
  [ $((r % 25)) = 0 ] && echo "ok - C-1 rounds 1..$r (both orders, moved/unmoved)"
done
echo "ok - C-1: $RACE_ROUNDS rounds approve vs supersede, never a live stale approval, exact audit"

echo "-- 2b. H2: approve vs the pointer writer itself, $RACE_ROUNDS rounds (r%2: 1 approve queues first, 0 writer first)"
pw() { PGAPPNAME=${APP}w_pw rev_to "$1"; }
for r in $(seq $RACE_ROUNDS); do
  wipe; A=$(mk $VAR1); [ -n "$A" ] || fail "H2 round $r: no approval"
  H_open; H_send "begin; select 1 from public.cp08_approvals where id='$A' for update;"; H_ready
  if [ $((r % 2)) = 1 ]; then
    bg ap wm ${APP}w_ap "$(apr_sql $A)"; blocked 1
    bg pw pw $((90000 + r)); blocked 2
  else
    bg pw pw $((90000 + r)); blocked 1
    bg ap wm ${APP}w_ap "$(apr_sql $A)"; blocked 2
  fi
  H_send "rollback;"; H_close; wait
  [ "$(rc ap)" = 0 ] && [ "$(rc pw)" = 0 ] || fail "H2 round $r: no session may fail (deadlock?): $(out ap) / $(out pw)"
  [ "$(st $A)" = revoked ] && [ "$(live $VAR1)" = 0 ] && [ "$(aud $A revoked)" = 1 ] && [ "$(revoked_aud)" = 1 ] || fail "H2 round $r: stale approval must end revoked with exactly one audit: $(st $A) live=$(live $VAR1) aud=$(aud $A revoked)"
  if [ $((r % 2)) = 1 ]; then
    [ "$(aud $A approved)" = 1 ] && grep -q '"result": "approved"' $TMP/o_ap.out || fail "H2 round $r (approve first): approve must win, then be revoked by the writer: $(out ap)"
  else
    [ "$(aud $A approved)" = 0 ] && grep -q '"result": "refused"' $TMP/o_ap.out || fail "H2 round $r (writer first): approve must be refused, never approved: $(out ap)"
  fi
  rev_to 1
  rm -f $TMP/o_*
  [ $((r % 25)) = 0 ] && echo "ok - H2 rounds 1..$r (both orders)"
done
echo "ok - H2: $RACE_ROUNDS rounds approve vs pointer writer, no stale live row after commit, exact single audit"

echo "-- 3. mixed: 2 bulks (opposite order) + supersede VAR1 + supersede VAR2 + request, $MIX_ROUNDS rounds"
for r in $(seq $MIX_ROUNDS); do
  wipe; A1=$(mk $VAR1); A2=$(mk $VAR2); [ -n "$A1" ] && [ -n "$A2" ] || fail "mixed round $r: approvals missing"
  MOVED=$((r % 2)); [ $MOVED = 1 ] && rev_to $((85000 + r))
  I1=$(bulk_item $A1); I2=$(bulk_item $A2)
  H_open; H_send "begin; select 1 from public.cv_variants where id in ('$VAR1','$VAR2') order by id for update;"; H_ready # both variants, id order; every contender takes a variant lock first
  bg b1 wm ${APP}w_b1 "select public.cp08_approve_bulk('[$I1,$I2]'::jsonb)::text;"
  bg b2 wm ${APP}w_b2 "select public.cp08_approve_bulk('[$I2,$I1]'::jsonb)::text;"
  bg s1 wd ${APP}w_s1 "select public.pq_supersede_revision('$VAR1')::text;"
  bg s2 wd ${APP}w_s2 "select public.pq_supersede_revision('$VAR2')::text;"
  blocked 4
  bg rq wm ${APP}w_rq "$(req_sql $VAR1)"
  H_send "rollback;"; H_close; wait
  for n in b1 b2 s1 s2 rq; do [ "$(rc $n)" = 0 ] || fail "mixed round $r: session $n failed: $(out $n)"; done
  if grep -Eq 'deadlock_detected|lock_unavailable|"reason": "error"|deadlock' $TMP/o_*.out; then fail "mixed round $r: hidden/real lock failure: $(cat $TMP/o_*.out)"; fi
  N1=$(aud $A1 approved) # state + audit are the proof; the bulk JSON (jsonb key order) is only scanned for failures
  if [ $MOVED = 1 ]; then
    [ "$(st $A1)" = revoked ] && [ "$N1" = 0 ] && [ "$(aud $A1 approved)" = 0 ] || fail "mixed round $r (moved): A1 must be revoked and never approved: $(st $A1) $N1"
    rev_to 1
  else
    [ "$(st $A1)" = approved ] && [ "$N1" = 1 ] && [ "$(aud $A1 approved)" = 1 ] || fail "mixed round $r (unmoved): A1 approved exactly once: $(st $A1) n=$N1"
  fi
  if [ "$(st $A2)" = approved ]; then [ "$(aud $A2 approved)" = 1 ] || fail "mixed round $r: A2 approved without exactly one audit"; else [ "$(aud $A2 approved)" = 0 ] || fail "mixed round $r: A2 audit without approval"; fi
  [ "$(aud $A1 requested)" = 1 ] && [ "$(aud $A2 requested)" = 1 ] || fail "mixed round $r: request audits must stay 1 each"
  rm -f $TMP/o_*
  echo "ok - mixed round $r (pointer moved=$MOVED): 5 sessions, no deadlock, A1=$(st $A1) A2=$(st $A2)"
done
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "server log shows a deadlock during the CP08 phase-2 races"; fi
echo "ok - CP08 phase 2 concurrency: request idempotency, C-1 x $RACE_ROUNDS, mixed bulk/supersede/request x $MIX_ROUNDS, 0 deadlocks"
