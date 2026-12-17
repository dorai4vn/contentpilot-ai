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
wo() { sess $OWNER "$@"; }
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

echo "-- 4. human-edit writers: lock order (CP06 actual: HUB setting SHARE -> selection advisory -> variant) vs a queued exclusive setting writer, revision numbering"
SEL=$(q -c "select selection_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1")
AKEY="hashtextextended('cv_selection:$SEL', 0)"
SEGS() { printf '[{"field":"body","text":"c8a lock proof %s","break_after":false,"intent":"assert","claim_ids":[]}]' "$1"; }
sub_sql() { echo "select public.cp08_submit_human_edit('$VAR1', 1, (select pointer_seq from public.cv_variants where id='$VAR1'), '$(SEGS "$1")'::jsonb)::text;"; }
cnt() { q -c "select (select count(*) from public.cv_variant_revisions where variant_id='$VAR1'), (select count(*) from public.cp08_revision_authors where variant_id='$VAR1')"; }
cp06_on() { q <<SQL
$(as $OWNER)
select public.set_cp06_hub_enabled('$WS','$HUB',$1) \g /dev/null
SQL
}
eng() { local app=$1; shift; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose <<SQL
set role contentpilot_cp06_engine; set lock_timeout='20s'; set statement_timeout='30s';
$*
SQL
}
pid_of() { q -c "select pid from pg_stat_activity where application_name='$1'"; }
# waits (bounded, polled) until session $1 waits on a lock of event $2 (advisory | tuple | transactionid ...); dumps diagnostics instead of waiting blind
waits() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='$1' and wait_event_type='Lock' and wait_event='$2'")" = 1 ] && return 0
    [ -f "$TMP/o_${3:-none}.rc" ] && { dump; fail "$1 exited before blocking on $2"; }; sleep 0.2; done; dump; fail "$1 never blocked on $2"; }
blocked_by_only() { # $1 = blocked app, $2 = the one app that must be its only blocker
  [ "$(q -c "select pg_blocking_pids(a.pid) = array[b.pid] from pg_stat_activity a, pg_stat_activity b where a.application_name='$1' and b.application_name='$2'")" = t ] || { dump; fail "$1 must be blocked ONLY by $2 (it must already hold the HUB setting SHARE)"; }; }
wipe4() { q <<SQL
set session_replication_role = replica;
create temp table _a4 as select variant_id, revision from public.cp08_revision_authors where variant_id='$VAR1';
delete from public.cv_variant_qc_results x using _a4 where (x.variant_id, x.revision) = (_a4.variant_id, _a4.revision);
delete from public.cv_channel_outcomes x using _a4 where (x.variant_id, x.revision) = (_a4.variant_id, _a4.revision);
delete from public.cv_variant_revision_facts x using _a4 where (x.variant_id, x.revision) = (_a4.variant_id, _a4.revision);
delete from public.cp08_revision_authors x using _a4 where (x.variant_id, x.revision) = (_a4.variant_id, _a4.revision);
delete from public.cv_variant_revisions x using _a4 where (x.variant_id, x.revision) = (_a4.variant_id, _a4.revision);
delete from contentpilot_private.pq_audit_log where workspace_id='$WS' and action in ('cp08_human_edit_submitted','cp08_edit_qc_recorded');
SQL
}
wipe4; cp06_on true; rev_to 1; rm -f $TMP/o_*
read -r REV0 AUT0 < <(q -F ' ' -c "select (select count(*) from public.cv_variant_revisions where variant_id='$VAR1'), (select count(*) from public.cp08_revision_authors where variant_id='$VAR1')")
# 4a. holder = a CP06-style writer already holding ONLY the selection advisory. submit must block on it WHILE already holding the setting SHARE (so a queued exclusive setting writer
# is blocked by submit alone); the variant row is still free (submit has not locked it before the advisory); after release no deadlock and exactly one new authored revision.
H_open; H_send "begin; select pg_advisory_xact_lock($AKEY);"; H_ready
bg s1 wm ${APP}w_s1 "$(sub_sql 4a)"; waits ${APP}w_s1 advisory s1
q -c "begin; set local lock_timeout='3s'; select 1 from public.cv_variants where id='$VAR1' for update; commit" >/dev/null || fail "4a: the variant row must be free while submit waits on the selection advisory"
bg st wo ${APP}w_st "select public.set_cp06_hub_enabled('$WS','$HUB',false)::text;"; waits ${APP}w_st transactionid st
blocked_by_only ${APP}w_st ${APP}w_s1
H_send "rollback;"; H_close; wait
[ "$(rc s1)" = 0 ] && [ "$(rc st)" = 0 ] || fail "4a: no session may fail (deadlock?): $(out s1) / $(out st)"
grep -q '"result": "submitted"' $TMP/o_s1.out || fail "4a: submit (HUB was On when it took SHARE) must be submitted: $(out s1)"
[ "$(q -c "select enabled from contentpilot_private.cp06_hub_settings where (workspace_id,hub_id)=('$WS','$HUB')")" = f ] || fail "4a: the queued setting writer must have committed Off after submit"
[ "$(cnt)" = "$((REV0+1))|$((AUT0+1))" ] || fail "4a: exactly one new revision + author expected, got $(cnt)"
# 4c. committed Off: submit fails closed (feature_disabled CP601), zero writes
rm -f $TMP/o_*; bg s2 wm ${APP}w_s2 "$(sub_sql 4c)"; settled s2
[ "$(rc s2)" != 0 ] && grep -q 'CP601' $TMP/o_s2.out && [ "$(cnt)" = "$((REV0+1))|$((AUT0+1))" ] || fail "4c: committed Off must refuse submit with CP601 and write nothing: rc=$(rc s2) $(out s2)"
echo "ok - 4a/4c submit: advisory wait while holding setting SHARE, variant free, queued Off writer blocked only by submit, no deadlock, committed Off refuses with zero writes"

# 4b. the engine recorder uses the SAME order: it must wait on the advisory while holding the setting SHARE (queued Off writer blocked only by it); no deadlock.
cp06_on true; rm -f $TMP/o_*
NREV=$(q -c "select max(revision) from public.cp08_revision_authors where variant_id='$VAR1'")
NSHA=$(q -c "select content_sha256 from public.cv_variant_revisions where variant_id='$VAR1' and revision=$NREV")
H_open; H_send "begin; select pg_advisory_xact_lock($AKEY);"; H_ready
bg r1 eng ${APP}w_r1 "select public.cp08_record_edit_qc('$WS','$HUB','$VAR1',$NREV,'$NSHA','{\"outcome\":\"qc_text_pass\",\"results\":[]}'::jsonb)::text;"; waits ${APP}w_r1 advisory r1
bg st wo ${APP}w_st "select public.set_cp06_hub_enabled('$WS','$HUB',false)::text;"; waits ${APP}w_st transactionid st
blocked_by_only ${APP}w_st ${APP}w_r1
H_send "rollback;"; H_close; wait
[ "$(rc r1)" = 0 ] && [ "$(rc st)" = 0 ] || fail "4b: no session may fail (deadlock?): $(out r1) / $(out st)"
grep -q '"reason": "invalid_qc"' $TMP/o_r1.out && [ "$(q -c "select count(*) from public.cv_variant_qc_results where variant_id='$VAR1' and revision=$NREV")" = 0 ] || fail "4b: empty QC must be refused invalid_qc with zero QC rows: $(out r1)"
echo "ok - 4b recorder: advisory wait while holding setting SHARE, queued Off writer blocked only by it, no deadlock, invalid payload writes nothing"
# 4d. revision numbering: 3 concurrent submits (distinct texts, same exact base) wait on the one advisory, then get consecutive unique revisions, one author each
cp06_on true; rm -f $TMP/o_*
read -r REV1 AUT1 < <(q -F ' ' -c "select (select count(*) from public.cv_variant_revisions where variant_id='$VAR1'), (select count(*) from public.cp08_revision_authors where variant_id='$VAR1')")
MAX1=$(q -c "select max(revision) from public.cv_variant_revisions where variant_id='$VAR1'")
H_open; H_send "begin; select pg_advisory_xact_lock($AKEY);"; H_ready
for i in 1 2 3; do bg n$i wm ${APP}w_n$i "$(sub_sql 4d$i)"; waits ${APP}w_n$i advisory n$i; done
H_send "rollback;"; H_close; wait
for i in 1 2 3; do [ "$(rc n$i)" = 0 ] && grep -q '"result": "submitted"' $TMP/o_n$i.out || fail "4d: submit $i failed: $(out n$i)"; done
[ "$(cnt)" = "$((REV1+3))|$((AUT1+3))" ] && [ "$(q -c "select string_agg(revision::text, ',' order by revision) from public.cv_variant_revisions where variant_id='$VAR1' and revision > $MAX1")" = "$((MAX1+1)),$((MAX1+2)),$((MAX1+3))" ] || fail "4d: 3 consecutive unique revisions + 3 authors expected, got $(cnt)"
echo "ok - 4d: 3 concurrent submits => revisions $((MAX1+1))..$((MAX1+3)), 3 authors, no duplicate, no deadlock"
cp06_on true; wipe4; rev_to 1
echo "note: a variant spanning two selections cannot be raced here (the 99u/99v fixture has one selection per variant); the FOR UPDATE variant lock that serializes that case is asserted in 99zd E1-12 and in its CP06 peers"
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "server log shows a deadlock during the CP08 phase-2 races"; fi
echo "ok - CP08 phase 2 concurrency: request idempotency, C-1 x $RACE_ROUNDS, mixed bulk/supersede/request x $MIX_ROUNDS, 0 deadlocks"
