#!/usr/bin/env bash
# CP08 phase 6 checkpoint B: AB-10 provider-boundary races with REAL independent psql sessions and committed hand-offs on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a; timed Auto so a second attempt needs no approval).
# Only the REAL installed pq_abort_before_call / pq_release / pq_claim_deliveries / pq_begin_send / cp08_precall_check / pq_finish_delivery run. The "provider" is a test-only fake in THIS shell: each invocation appends a line to a counter file; no network, no model, no RSS, no real post.
# Per round (CP07_RACE_ROUNDS, default 200 = full, 20 = fast): attempt N is aborted before its call; attempt M is released/claimed/begun. Then, by round parity:
#   BEFORE (even): N crosses its own provider boundary and its late success report COMMITS before M's one and only precall decision => M takes the normal guarded path (precall is never `allow`) and the fake is NEVER invoked for M: total calls = 1.
#   AFTER  (odd) : M's precall allows and M invokes the fake (barrier = counter file) first; then N's call + late report commit; then M finishes => total calls = 2 with 2 DISTINCT external ids and 2 evidence rows (possible_duplicate_inflight + newer_attempt_success_after_settle).
# No artificial second precall is used to claim a guarantee after the first allow: a stop/report landing after M's allow cannot recall the in-flight call (S-1, the documented unavoidable gap).
# Every hand-off is an explicit checked step (state / attempt / counter asserted before the next session starts); no sleeps-as-proof.
# N-13: the provider body (carrying a random canary) never leaves this shell; at the end the server log (CP07_PG_LOG) is scanned for the canary (0 expected) with a control marker proving the scan sees the log.
# NOT covered here: overlapping (simultaneous) execution of N's report and M's precall inside one statement window - those lock races stay in cp08_phase5_abort_late.sh (AB-9, C-13, C-14).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
MGR=00000000-0000-0000-0000-0000000c7a02
DW=00000000-0000-0000-0000-0000000c7a11
ROUNDS=${CP07_RACE_ROUNDS:-200}
RUN=${CP08_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c8b_$RUN; APP=c8b${RUN//[^0-9a-z]/}
rm -rf "$TMP"; mkdir -m 700 "$TMP"
HF=$TMP/holder.fifo
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; for f in "$TMP"/o_*.out; do [ -f "$f" ] && echo "  [$f] $(head -c 300 "$f")" >&2; done; exit 1; }
as() { printf '%s\n' "set role authenticated;" "select set_config('request.jwt.claim.sub','$1',false) \\g /dev/null"; }
sess() { local who=$1 app=$2; shift 2; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose <<SQL
$(as "$who")
set lock_timeout='20s'; set statement_timeout='60s';
$*
SQL
}
uuid() { cat /proc/sys/kernel/random/uuid; }
HUB=$(q -c "select id from public.hubs where workspace_id='$WS' and name='C07 Hub'")
PROJ=$(q -c "select project_id from public.hubs where id='$HUB'")
CH1=$(q -c "select (array_agg(id order by name))[1] from public.social_channels where hub_id='$HUB'")
CH2=$(q -c "select (array_agg(id order by name))[2] from public.social_channels where hub_id='$HUB'")
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH1'")
STORY=$(q -c "select story_id from public.cv_variants where id='$VAR1'")
SNAP1=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1")
AS1=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR1' and revision=1")
[ -n "$HUB$PROJ$CH1$CH2$VAR1$SNAP1$AS1" ] || fail "99u/99v fixture not found"
HAD_SETTINGS=$(q -c "select count(*) from contentpilot_private.cp08_hub_settings where hub_id='$HUB'")
HAD_MODE=$(q -c "select count(*) from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_ROUTE=$(q -c "select count(*) from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_CFG=$(q -c "select count(*) from public.cp08_channel_automation where channel_id in ('$CH1','$CH2')")
HAD_CAPS=$(q -c "select count(*) from contentpilot_private.cp08_quota_caps where workspace_id='$WS'")
HAD_INERT=$(q -c "select inert from public.hubs where id='$HUB'")
LOG0=0; [ -n "${CP07_PG_LOG:-}" ] && LOG0=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)
GRP=""
wipe() { q <<SQL
set session_replication_role = replica;
delete from public.cp08_abort_late_evidence where workspace_id='$WS';
delete from public.cp08_approvals where workspace_id='$WS';
delete from contentpilot_private.cp08_quota_events where workspace_id='$WS';
delete from contentpilot_private.cp08_quota_ledger where workspace_id='$WS';
delete from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS';
delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS';
delete from public.pq_dead_letters where workspace_id='$WS';
delete from contentpilot_private.pq_attempt_fences where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_delivery_attempts where workspace_id='$WS';
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_deliveries where workspace_id='$WS';
SQL
}
cleanup() {
  exec 9>&- 2>/dev/null || true
  [ -n "${HPID:-}" ] && kill "$HPID" 2>/dev/null || true
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  wipe >/dev/null 2>&1 || true
  [ -n "$GRP" ] && q -c "set session_replication_role = replica; delete from public.channel_group_members where group_id='$GRP'; delete from public.cp08_stops where scope_kind='group' and scope_id='$GRP'; delete from public.channel_groups where id='$GRP'" >/dev/null 2>&1 || true
  q -c "set session_replication_role = replica; delete from contentpilot_private.cp08_quota_caps where workspace_id='$WS' and $HAD_CAPS = 0" >/dev/null 2>&1 || true
  [ "$HAD_SETTINGS" = 0 ] && q -c "set session_replication_role = replica; delete from contentpilot_private.cp08_hub_settings where hub_id='$HUB'" >/dev/null 2>&1 || true
  [ "$HAD_MODE" = 0 ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  [ "$HAD_ROUTE" = 0 ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  [ "$HAD_CFG" = 0 ] && q -c "set session_replication_role = replica; delete from public.cp08_channel_automation where channel_id in ('$CH1','$CH2')" >/dev/null 2>&1 || true
  q -c "update public.hubs set inert = '$HAD_INERT'::boolean where id='$HUB'" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
H_open() { rm -f "$HF"; mkfifo "$HF"; PGAPPNAME=${APP}h psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -o /dev/null <"$HF" & HPID=$!; exec 9>"$HF"; }
H_send() { printf '%s\n' "$1" >&9; }
H_ready() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='${APP}h' and state='idle in transaction'")" -ge 1 ] && return 0; sleep 0.2; done; fail "holder never took its lock"; }
H_close() { printf "commit;\n" >&9; exec 9>&-; wait "$HPID"; }
# a contender is BLOCKED when its backend waits on a Lock (row / advisory); $1 = how many contenders must be waiting
blocked() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; fail "expected $1 contender(s) blocked on a lock, got $(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w%' and wait_event_type='Lock'")"; }
bg() { local n=$1; shift; ( set +e; exec 9>&-; "$@" >"$TMP/o_$n.out" 2>&1; echo $? >"$TMP/o_$n.rc" ) & }
out() { cat "$TMP/o_$1.out"; }
waitall() { wait; }
scal() { q -c "$1"; }

# ---- fixture (committed, restored on exit): Send gate ON, dynamic route, Semi mode, participating Semi channel, explicit caps, hub not inert, one group (for C-14)
q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$HUB',true) \g /dev/null
select public.set_sports_delivery_route('$WS','$PROJ','dynamic','$CH2') \g /dev/null
select public.cp08_set_channel_automation('$CH1', null, '{"participates":true,"configured_mode":"semi","daily_quota":50}') \g /dev/null
SQL
DEST=$(q -c "select destination_id from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')")
[ -n "$DEST" ] || fail "route destination missing"
q <<SQL
update public.hubs set inert = false where id='$HUB';
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values ('$WS','$HUB',true) on conflict (workspace_id, hub_id) do update set send_enabled = true;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values ('$WS','$HUB','hub',null,50), ('$WS','$HUB','platform','telegram',50)
  on conflict (workspace_id, hub_id, scope_kind, coalesce(platform, '')) do update set daily_cap = 50;
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40)
  on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40;
SQL
wipe
mk() { # a real 'sending' delivery with a real begin_send reservation; sets D T F
  D=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$D','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',0,1,'$SNAP1','$AS1','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$D';
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, v.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions v on (v.workspace_id, v.hub_id, v.variant_id, v.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id='$D';
update public.cp08_approvals set status = 'approved', approver_id = '$OWNER', revision_author_id = '$MGR', decided_at = now() where workspace_id = '$WS';
SQL
  local CL; CL=$(sess $DW ${APP}s "select (e->>'lease_token')||' '||(e->>'fence') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e where e->>'delivery_id'='$D';")
  T=${CL% *}; F=${CL#* }; [ -n "$T" ] && [ -n "$F" ] || fail "claim failed: $CL"
  local R; R=$(sess $DW ${APP}s "select public.pq_begin_send('$D','$T',$F)->>'result';")
  [ "$R" = sending ] || fail "begin_send did not allow: $R"
}

# ---- Phase 6 fixture: timed Auto (no approval to consume, so a SECOND attempt M can be authorized after N's abort); restored on exit
HAD_WIN=$(q -c "select count(*) from contentpilot_private.sports_auto_publish_windows where (workspace_id,project_id)=('$WS','$PROJ')")
q <<SQL
delete from contentpilot_private.sports_auto_publish_windows where (workspace_id,project_id)=('$WS','$PROJ');
update contentpilot_private.sports_automation_modes set mode = 'auto' where (workspace_id,project_id)=('$WS','$PROJ');
update public.cp08_channel_automation set configured_mode = 'auto', window_start_min = 0, window_end_min = 1440, days_mask = 127, version = version + 1 where channel_id = '$CH1';
insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values ('$WS','$PROJ','$DEST', now() - interval '1 hour', now() + interval '2 hours');
SQL
cleanup_extra() {
  q -c "set session_replication_role = replica; delete from contentpilot_private.sports_auto_publish_windows where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  q -c "update contentpilot_private.sports_automation_modes set mode = 'semi' where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  q -c "update public.cp08_channel_automation set configured_mode = 'semi', version = version + 1 where channel_id = '$CH1'" >/dev/null 2>&1 || true
}
trap 'cleanup_extra; cleanup' EXIT

# ---- the FAKE provider (test-only, in this shell; NO network): every invocation appends one line to the counter file. The response BODY carries a canary and stays in a
# tmp file / this process: only the class and the external id are ever passed to SQL (N-13). The canary itself is never written to SQL or to the server log by this script.
CAN="CANARY-SECRET-$(uuid)"
: >"$TMP/calls"
fake_call() { echo "$1" >>"$TMP/calls"; printf 'body token=%s' "$CAN" >"$TMP/body_$1"; echo "fake-$1-$D"; }
ncalls() { wc -l <"$TMP/calls" | tr -d ' '; }
dstate() { scal "select state||'/'||attempt_count from public.pq_deliveries where id='$D'"; }
nev() { scal "select count(*) from public.cp08_abort_late_evidence where delivery_id='$D'"; }
# worker M's final precall decision, ONE precall only. Worker contract: the fake provider is invoked ONLY on an exact `allow`; anything else (deny or hard error) => no call.
m_worker() {
  local pr; pr=$(sess $DW ${APP}w_m "select public.cp08_precall_check('$D','$T2',$F2);" 2>&1 || true)
  if printf '%s\n' "$pr" | grep -qx allow; then M_ALLOW=1; EXTM=$(fake_call M); else M_ALLOW=0; M_OUT=$pr; fi
}
# N's attempt 1 aborts before its call (committed), then M = attempt 2 is released, claimed and begins sending (all committed, separate sessions)
setup_nm() {
  wipe; : >"$TMP/calls"; mk; T1=$T; F1=$F
  sess $DW ${APP}w_n "select public.pq_abort_before_call('$D','$T1',$F1,'mode_off')::text;" >/dev/null
  [ "$(dstate)" = held/1 ] || fail "round $r: N abort did not hold the delivery: $(dstate)"
  local REL; REL=$(sess $OWNER ${APP}w_o "select public.pq_release('$D')->>'result';" | tail -1)
  [ "$REL" = queued ] || fail "round $r: M release not queued: $REL"
  q -c "update public.pq_deliveries set next_attempt_at = now() - interval '1 minute' where id='$D'"
  local CL; CL=$(sess $DW ${APP}w_m "select (e->>'lease_token')||' '||(e->>'fence') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e where e->>'delivery_id'='$D';" | tail -1)
  T2=${CL% *}; F2=${CL#* }; [ -n "$T2" ] && [ -n "$F2" ] || fail "round $r: M claim failed: $CL"
  local R2; R2=$(sess $DW ${APP}w_m "select public.pq_begin_send('$D','$T2',$F2)->>'result';" | tail -1)
  [ "$R2" = sending ] && [ "$(dstate)" = sending/2 ] && [ "$F2" != "$F1" ] || fail "round $r: M begin_send: $R2 / $(dstate)"
}
nreport() { # N's old token reports the provider success AFTER its abort (the explicit contradictory late success, not a normal resend)
  sess $DW ${APP}w_n "select public.pq_finish_delivery('$D','$T1',$F1,'sent','$EXTN')->>'incident_kind';" | tail -1
}

BEF=0; AFT=0
for r in $(seq 0 $((ROUNDS - 1))); do
  setup_nm
  if [ $((r % 2)) = 0 ]; then
    # ---- BEFORE: N's report commits BEFORE M's one and only precall decision. M must take the normal guarded path and must NEVER invoke the fake provider.
    [ "$(ncalls)" = 0 ] || fail "round $r BEFORE: no provider call may exist before the handshake"
    EXTN=$(fake_call N)                                             # N crossed its OWN provider boundary (call #1)
    IK=$(nreport)
    [ "$IK" = possible_duplicate_inflight ] && [ "$(dstate)" = reconciled_sent/2 ] || fail "round $r BEFORE: N report: $IK / $(dstate)"
    m_worker                                                        # M's first (and only) precall AFTER N's committed report
    [ "$M_ALLOW" = 0 ] || fail "round $r BEFORE: M precall allowed after N's report committed"
    [ "$(ncalls)" = 1 ] || fail "round $r BEFORE: fake provider calls must stay 1 (M never invoked), got $(ncalls)"
    [ "$(nev)" = 1 ] || fail "round $r BEFORE: expected exactly the N evidence row, got $(nev)"
    BEF=$((BEF + 1))
  else
    # ---- AFTER: M's precall allowed and M invoked the provider (barrier = counter file) BEFORE N's report commits. The DB cannot recall that call (S-1 gap): 2 calls, 2 distinct ids, both recorded.
    m_worker
    [ "$M_ALLOW" = 1 ] && [ "$(ncalls)" = 1 ] && [ "$(dstate)" = sending/2 ] || fail "round $r AFTER: M barrier not reached (allow=$M_ALLOW calls=$(ncalls) $(dstate)): ${M_OUT:-}"
    EXTN=$(fake_call N)                                             # N's call (#2) + its late report commit AFTER M's invocation
    IK=$(nreport)
    [ "$IK" = possible_duplicate_inflight ] && [ "$(dstate)" = reconciled_sent/2 ] || fail "round $r AFTER: N report: $IK / $(dstate)"
    FR=$(sess $DW ${APP}w_m "select public.pq_finish_delivery('$D','$T2',$F2,'sent','$EXTM')->>'result';" | tail -1)
    [ "$FR" = late_report_evidence ] || fail "round $r AFTER: M finish: $FR"
    [ "$(ncalls)" = 2 ] && [ "$EXTM" != "$EXTN" ] || fail "round $r AFTER: expected 2 calls with distinct ids"
    [ "$(scal "select count(*)||'/'||count(distinct external_post_id) from public.cp08_abort_late_evidence where delivery_id='$D'")" = 2/2 ] || fail "round $r AFTER: expected 2 evidence rows with 2 distinct external ids"
    AFT=$((AFT + 1))
  fi
done
[ "$BEF" -ge 1 ] && [ "$AFT" -ge 1 ] || fail "both orderings must run (before=$BEF after=$AFT; ROUNDS=$ROUNDS)"

# ---- server-log scans (CP07_PG_LOG, same convention as cp07_queue.sh): no deadlock, and the provider-body canary never reached the server log; a control proves the scan can see a marker
if [ -n "${CP07_PG_LOG:-}" ]; then
  q -c "do \$\$ begin raise warning 'C8P6_LOG_CONTROL_MARKER'; end \$\$" >/dev/null 2>&1 || true
  sleep 1
  [ "$(grep -c 'C8P6_LOG_CONTROL_MARKER' "$CP07_PG_LOG" || true)" -ge 1 ] || fail "N-13 log scan control: marker not visible in the server log"
  [ "$(grep -c "$CAN" "$CP07_PG_LOG" || true)" = 0 ] || fail "N-13: provider-body canary found in the PostgreSQL server log"
  LOG1=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true); [ "$LOG1" = "$LOG0" ] || fail "server log shows $((LOG1 - LOG0)) deadlock(s)"
  LOGMSG="server log scanned ($(wc -l <"$CP07_PG_LOG" | tr -d ' ') lines, canary absent, control present)"
else LOGMSG="server log NOT scanned (CP07_PG_LOG unset)"; fi
echo "-- phase 6 boundary race OK: $ROUNDS rounds (BEFORE=$BEF: M never invoked, calls=1; AFTER=$AFT: calls=2, distinct ids, 2 evidence rows); S-1 gap documented, no second precall used; $LOGMSG"
