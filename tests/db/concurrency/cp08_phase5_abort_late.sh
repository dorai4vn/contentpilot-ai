#!/usr/bin/env bash
# CP08 phase 5 AO-6 / AB-9 / C-13 / C-14 race: REAL separate psql sessions on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a). The REAL installed pq_abort_before_call / pq_finish_delivery / pq_expire_leases / pq_cancel / pq_release / pq_claim_deliveries / pq_begin_send / cp08_precall_check run (no stub, no provider, no network).
# Deterministic hooks, no sleeps-as-proof: a HOLDER session takes a real row lock (delivery row, or a stop row) and every contender is seen BLOCKED (pg_stat_activity wait_event_type=Lock) before the holder commits; contender START ORDER rotates with the round.
# Per round (CP07_RACE_ROUNDS, default 200 = full, 20 = fast) one scenario of 8 (round % 8):
#   0 AO-6 abort vs live finish(sent)          1 AO-6 abort vs sweeper (the holder lapses the lease in the SAME transaction: abort must re-validate the lease after its wait)   2 AO-6 abort vs owner cancel
#   3 AB-9 late success vs release->claim->begin_send   4 AB-9 late success vs cancel   5 AB-9 late success vs second late success (once-only reinstate)
#   6 C-14 membership writer (committed during the wait) vs precall blocked on the HUB stop row: the fresh re-read must deny:membership_changed (never allow)
#   7 C-14 real group stop (holder updates the group stop row) vs precall already holding the group in its first read: result deny:stopped_group (never allow)
# C-13: catalog once (VOLATILE, no write statement); then on a FRESH live sending fixture (valid identity+lease, READ COMMITTED control allows) a REPEATABLE READ caller must get the exact hard deny CP714/precall_hard_deny with zero writes (stale_lease is NEVER accepted) - once, and again before each S6/S7 round.
# READ COMMITTED fresh snapshot (once per writer): precall already finished its earlier reads and is BLOCKED on the hub stop row; a credential-version bump / hub-archive writer commits during the wait; after the release the LATER eligibility read must return deny:channel_ineligible (a stale snapshot would allow).
# Invariants every round: 0 deadlock, released_precall in {0,4}, reinstated in {0,4}, evidence <= 1 (=1 only with 4 released + 4 reinstated), ledger hub used == 1 - released/4 + reinstated/4 (exactly once, original scope/day).
# Every contender's rc and result is asserted per scenario AND start order (no swallowed error, no accepted no-op).
# NOT covered here (documented in docs/CP08_ACCEPTANCE.md): an exact commit-BETWEEN-two-statements-inside-one-function observation needs a hook inside the function (none is added to production code).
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
GRP=$(q -c "insert into public.channel_groups (workspace_id, hub_id, name) values ('$WS','$HUB','C08 P5 race group $RUN') returning id" | head -1)
[ -n "$GRP" ] || fail "group fixture"
wipe

# ---- C-13 (once): catalog + non-READ-COMMITTED caller is a HARD deny
q <<SQL
do \$\$ begin
  if not exists (select 1 from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure and p.provolatile = 'v' and p.prosrc !~* '\m(insert|update|delete)\s')
     or not exists (select 1 from pg_proc p where p.oid = 'contentpilot_private.cp08_precall_gate(uuid)'::regprocedure and p.provolatile = 'v' and p.prosrc ~ 'read committed') then
    raise exception 'C-13 catalog assertion failed';
  end if;
end \$\$;
SQL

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
abort() { sess $DW "${APP}w_$1" "select public.pq_abort_before_call('$D','$T',$F,'mode_off')::text;"; }
late() { sess $DW "${APP}w_$1" "select public.pq_finish_delivery('$D','$T',$F,'sent','ext_race_$1')::text;"; }
relclaim() { # prints one marker line per REAL operation: REL/CLAIM/BEGIN rc=<psql rc> <first line>; nothing is swallowed
  local o rc CL
  o=$(sess $OWNER "${APP}w_rc" "select public.pq_release('$D')::text;" 2>&1); rc=$?; echo "REL rc=$rc $(printf '%s' "$o" | head -1 | cut -c1-160)"
  [ $rc = 0 ] || return 0
  o=$(sess $DW "${APP}w_rc" "select coalesce((e->>'lease_token')||' '||(e->>'fence'),'') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e where e->>'delivery_id'='$D';" 2>&1); rc=$?; echo "CLAIM rc=$rc ${o:-none}" | cut -c1-200
  CL=$o; [ $rc = 0 ] && [ -n "$CL" ] || return 0
  o=$(sess $DW "${APP}w_rc" "select public.pq_begin_send('$D','${CL% *}',${CL#* })::text;" 2>&1); rc=$?; echo "BEGIN rc=$rc $(printf '%s' "$o" | head -1 | cut -c1-200)"; }
# run N contenders (commands) in the given order while the holder SQL ($HOLD) keeps a real lock
race() { local order=$1; shift; H_open; H_send "$HOLD"; H_ready; local k=0 c
  for c in $order; do "bg_$c"
    if [ "$c" = "${NOBLOCK:-}" ]; then for _ in $(seq 150); do [ -f "$TMP/o_$c.rc" ] && break; sleep 0.2; done # the sweeper is FOR UPDATE SKIP LOCKED: on a locked row it must return at once, not wait
    else k=$((k + 1)); blocked $k; fi; done
  H_close; waitall; }

rrcheck() { # REPEATABLE READ caller on the LIVE sending fixture $D: exact hard deny CP714 precall_hard_deny, never allow, never stale_lease, no write
  local ISO; ISO=$(PGAPPNAME=${APP}iso psql "$TEST_DATABASE_URL" -X -q -At -v VERBOSITY=verbose 2>&1 <<SQL || true
$(as $DW)
begin isolation level repeatable read;
select public.cp08_precall_check('$D','$T',$F);
rollback;
SQL
)
  case "$ISO" in *CP714*precall_hard_deny*|*precall_hard_deny*CP714*) ;; *) fail "$1 C-13: REPEATABLE READ precall must be the exact hard deny CP714/precall_hard_deny, got: $ISO";; esac
  case "$ISO" in *allow*|*stale_lease*) fail "$1 C-13: REPEATABLE READ outcome must be neither allow nor stale_lease: $ISO";; esac
  [ "$(scal "select state from public.pq_deliveries where id='$D'")" = sending ] && [ "$(scal "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$D' and kind <> 'reserved'")" = 0 ] || fail "$1 C-13: the hard deny wrote"
}
# ---- C-13 (once, fresh LIVE sending fixture; identity + lease valid, so only the isolation level can deny): exact hard deny, zero writes. Control: the same call at READ COMMITTED allows.
wipe; mk
CTL=$(sess $DW ${APP}w_c "select public.cp08_precall_check('$D','$T',$F);")
[ "$CTL" = allow ] || fail "C-13 control: READ COMMITTED precall on a live sending fixture must allow, got: $CTL"
rrcheck once
# ---- READ COMMITTED fresh snapshot (once x2 writers): precall has ALREADY completed its earlier reads (hub settings, membership) and is BLOCKED on a real stop row (holder FOR UPDATE on the hub stop). An eligibility writer
# (not behind the automation advisory) commits meanwhile; after the release the LATER eligibility read must see it: deny:channel_ineligible, never allow, precall writes nothing.
HAD_CV=$(q -c "select credential_version from public.social_channels where id='$CH1'")
fresh() { # $1 = label, $2 = writer SQL, $3 = undo SQL
  wipe; mk
  rm -f "$TMP"/o_p.*
  H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='hub' and scope_id='$HUB' for update;"; H_ready
  bg p sess $DW "${APP}w_p" "select public.cp08_precall_check('$D','$T',$F);"; blocked 1
  q -c "$2"; [ -f "$TMP/o_p.rc" ] && { q -c "$3" >/dev/null; fail "fresh/$1: precall returned before the stop lock was released (writer was not committed during the wait): $(out p)"; }
  H_close; waitall
  RES=$(out p); [ "$RES" = "deny:channel_ineligible" ] || { q -c "$3" >/dev/null; fail "fresh/$1: precall must see the writer committed during its wait: deny:channel_ineligible, got: $RES"; }
  q -c "$3" >/dev/null
  [ "$(scal "select state from public.pq_deliveries where id='$D'")" = sending ] && [ "$(scal "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$D' and kind <> 'reserved'")" = 0 ] || fail "fresh/$1: precall wrote"
  FR=$((FR + 1)); }
FR=0
fresh credential_version "update public.social_channels set credential_version = credential_version + 1 where id='$CH1'" "update public.social_channels set credential_version = $HAD_CV where id='$CH1'"
fresh hub_status "update public.hubs set status = 'archived', archived_at = now(), inert = true where id='$HUB'" "update public.hubs set status = 'active', archived_at = null, inert = '$HAD_INERT'::boolean where id='$HUB'"
[ "$(scal "select count(*) from public.hubs where id='$HUB' and status='active'")" = 1 ] || fail "hub status not restored"

SEEN=""; DEADLOCKS=0; RRN=0
echo "-- AO-6 / AB-9 / C-14: $ROUNDS rounds (8 scenarios x both start orders), real row locks, holder-gated, C-13 catalog checked"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe
  S=$((r % 8)); FLIP=$(( (r / 8) % 2 ))
  mk
  HOLDRO="begin; select 1 from public.pq_deliveries where id='$D' for update;"
  NOBLOCK=""; ORD="x y"; [ $FLIP = 1 ] && ORD="y x"
  case $S in
  0) bg_x() { bg x abort x; }; bg_y() { bg y late y; }; HOLD=$HOLDRO ;;
  1) NOBLOCK=y; bg_x() { bg x abort x; }; bg_y() { bg y sess $DW "${APP}w_y" "select public.pq_expire_leases('$WS')::text;"; }
     HOLD="$HOLDRO update contentpilot_private.pq_leases set lease_expires_at = clock_timestamp() - interval '1 second' where delivery_id='$D';" ;;
  2) bg_x() { bg x abort x; }; bg_y() { bg y sess $OWNER "${APP}w_y" "select public.pq_cancel('$D','race')::text;"; }; HOLD=$HOLDRO ;;
  3|4|5) abort_out=$(abort pre) || fail "round $r: pre-abort failed: $abort_out"
     bg_x() { bg x late x; }; HOLD="begin; select 1 from public.pq_deliveries where id='$D' for update;"
     case $S in 3) bg_y() { bg y relclaim; } ;; 4) bg_y() { bg y sess $OWNER "${APP}w_y" "select public.pq_cancel('$D','race')::text;"; } ;; 5) bg_y() { bg y late y; } ;; esac ;;
  6|7) ;;
  esac
  if [ $S -le 5 ]; then
    race "$ORD"
    case " $SEEN " in *" $S:$ORD "*) ;; *) SEEN="$SEEN $S:$ORD";; esac
    ST=$(scal "select state from public.pq_deliveries where id='$D'")
    REL=$(scal "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$D' and kind='released_precall'")
    REI=$(scal "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$D' and kind='reinstated_late_success'")
    EV=$(scal "select count(*) from public.cp08_abort_late_evidence where delivery_id='$D'")
    USED=$(scal "select coalesce(sum(used),0) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind='hub'")
    cat "$TMP"/o_*.out 2>/dev/null | grep -qi "deadlock" && fail "round $r scenario $S: deadlock reported"
    [ "$REL" = 0 ] || [ "$REL" = 4 ] || fail "round $r/$S: released_precall=$REL"
    [ "$REI" = 0 ] || [ "$REI" = 4 ] || fail "round $r/$S: reinstated=$REI"
    [ "$EV" -le 1 ] || fail "round $r/$S: $EV evidence rows"
    [ "$EV" = 0 ] || { [ "$REL" = 4 ] && [ "$REI" = 4 ]; } || fail "round $r/$S: evidence without exact release+reinstate ($REL/$REI)"
    [ "$USED" = $((1 - REL / 4 + REI / 4)) ] || fail "round $r/$S: hub used=$USED, expected $((1 - REL / 4 + REI / 4)) (rel=$REL rei=$REI)"
    OX=$(out x); OY=$(out y); RX=$(cat "$TMP/o_x.rc"); RY=$(cat "$TMP/o_y.rc")
    has() { case "$1" in *"$2"*) return 0;; esac; return 1; }
    FIRST=x; [ "$ORD" = "y x" ] && FIRST=y # contenders queue behind the holder in start order (each verified BLOCKED before the next starts)
    [ "$RY" = 0 ] || fail "round $r/$S: contender y rc=$RY: $OY"
    case $S in
    0) if [ "$FIRST" = x ]; then # abort first, then the live finish arrives late
         [ "$RX" = 0 ] && has "$OX" '"result": "aborted"' && has "$OY" late_success_after_abort && [ "$EV" = 1 ] && [ "$ST" = reconciled_sent ] || fail "r$r/0 abort-first: rc=$RX x=$OX y=$OY st=$ST ev=$EV"
       else # finish first: the abort must lose on the exact identity (CP710 stale_lease), nothing released
         [ "$RX" != 0 ] && has "$OX" CP710 && has "$OY" '"result": "settled"' && [ "$ST" = sent ] && [ "$REL" = 0 ] && [ "$EV" = 0 ] || fail "r$r/0 finish-first: rc=$RX x=$OX y=$OY st=$ST rel=$REL ev=$EV"; fi ;;
    1) [ "$REL" = 0 ] || fail "r$r/1: lapsed lease must never release quota"
       [ "$RX" != 0 ] && has "$OX" CP710 && has "$OX" stale_lease || fail "r$r/1: abort must re-validate the lapsed lease after its wait (CP710 stale_lease), rc=$RX x=$OX"
       sess $DW "${APP}w_z" "select public.pq_expire_leases('$WS');" >/dev/null
       ST=$(scal "select state from public.pq_deliveries where id='$D'"); [ "$ST" = outcome_unknown ] || fail "r$r/1: lapsed lease => outcome_unknown, got $ST" ;;
    2) [ "$RX" = 0 ] && has "$OX" '"result": "aborted"' || fail "r$r/2: abort rc=$RX $OX"
       if [ "$FIRST" = x ]; then has "$OY" '"result": "cancelled"' && [ "$ST" = cancelled ] || fail "r$r/2 abort-first: cancel must cancel the held row: y=$OY st=$ST"
       else has "$OY" '"result": "too_late"' && [ "$ST" = held ] || fail "r$r/2 cancel-first: cancel of a sending row must be too_late and the abort then holds it: y=$OY st=$ST"; fi
       [ "$REL" = 4 ] || fail "r$r/2: abort releases the reservation once, got $REL" ;;
    3) [ "$RX" = 0 ] && has "$OX" '"result": "late_success_after_abort"' && [ "$EV" = 1 ] && [ "$REI" = 4 ] && [ "$ST" = reconciled_sent ] || fail "r$r/3: late success => 1 evidence, reinstated once, reconciled_sent (rc=$RX $OX ev=$EV rei=$REI st=$ST)"
       # contender outcomes are asserted, not swallowed: release really ran, claim really ran and found nothing, begin never got a lease
       has "$OY" "REL rc=0" && has "$OY" "CLAIM rc=0 none" && ! has "$OY" "BEGIN" || fail "r$r/3: relclaim markers wrong: $OY"
       if [ "$FIRST" = x ]; then has "$OY" '"result": "not_held"' || fail "r$r/3 late-first: post-reconcile release must be not_held: $OY"
       else has "$OY" approval_required && has "$OY" '"result": "refused"' || fail "r$r/3 release-first: release under a consumed Semi approval must be refused approval_required: $OY"; fi
       [ "$(scal "select attempt_count from public.pq_deliveries where id='$D'")" = 1 ] || fail "r$r/3: a second attempt began after the abort+late success"
       BG=$(sess $DW "${APP}w_b" "select public.pq_begin_send('$D','$T',$F)::text;" 2>&1 || true); has "$BG" CP710 || fail "r$r/3: begin_send with the original identity after reconcile must be refused (CP710), got: $BG"
       [ "$(scal "select attempt_count from public.pq_deliveries where id='$D'")" = 1 ] || fail "r$r/3: begin_send after reconcile created an attempt" ;;
    4) [ "$EV" = 1 ] && [ "$REI" = 4 ] && has "$OX" '"result": "late_success_after_abort"' || fail "r$r/4: evidence/reinstate x=$OX"; K=$(scal "select incident_kind from public.cp08_abort_late_evidence where delivery_id='$D'")
       if [ "$FIRST" = x ]; then has "$OY" '"result": "too_late"' && [ "$ST" = reconciled_sent ] && [ "$K" = late_success_unsent ] || fail "r$r/4 late-first: y=$OY st=$ST kind=$K"
       else has "$OY" '"result": "cancelled"' && [ "$ST" = cancelled ] && [ "$K" = late_success_after_cancel ] || fail "r$r/4 cancel-first: y=$OY st=$ST kind=$K"; fi ;;
    5) [ "$EV" = 1 ] && [ "$REI" = 4 ] && [ "$ST" = reconciled_sent ] || fail "r$r/5: two late reports => ONE evidence, reinstated once"
       [ "$(cat "$TMP"/o_*.out | grep -c late_success_after_abort)" = 1 ] || fail "r$r/5: exactly one report may win (the other already_recorded)"
       if [ "$FIRST" = x ]; then has "$OY" already_recorded || fail "r$r/5: second report must be already_recorded: $OY"; else has "$OX" already_recorded || fail "r$r/5: second report must be already_recorded: $OX"; fi ;;
    esac
  else
    # C-14. precall needs the sending delivery of mk. 6: membership writer commits while precall waits on the HUB stop row (holder). 7: holder flips the group stop while precall waits on it.
    rrcheck "round $r"; RRN=$((RRN + 1))
    q -c "set session_replication_role = replica; delete from public.channel_group_members where group_id='$GRP'; update public.cp08_stops set active = false where scope_kind='group' and scope_id='$GRP'"
    if [ $S = 6 ]; then
      q -c "update public.cp08_stops set active = true, version = version + 1 where scope_kind='group' and scope_id='$GRP'"
      H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='hub' and scope_id='$HUB' for update;"; H_ready
      bg p sess $DW "${APP}w_p" "select public.cp08_precall_check('$D','$T',$F);"; blocked 1
      q -c "insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values ('$WS','$HUB','$GRP','$CH1')"
      H_close; waitall
      RES=$(cat "$TMP/o_p.out"); case "$RES" in *deny:membership_changed*|*deny:stopped_group*) ;; *) fail "round $r C-14/6: expected membership_changed|stopped_group, got: $RES";; esac
    else
      q -c "insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values ('$WS','$HUB','$GRP','$CH1')"
      H_open; H_send "begin; update public.cp08_stops set active = true, version = version + 1 where scope_kind='group' and scope_id='$GRP';"; H_ready
      bg p sess $DW "${APP}w_p" "select public.cp08_precall_check('$D','$T',$F);"; blocked 1
      H_close; waitall
      RES=$(cat "$TMP/o_p.out"); [ "$RES" = "deny:stopped_group" ] || fail "round $r C-14/7: expected deny:stopped_group after the group stop committed, got: $RES"
    fi
    # after both writers committed a precall is NEVER allowed; and it wrote nothing
    FIN=$(sess $DW ${APP}w_f "select public.cp08_precall_check('$D','$T',$F);")
    [ "$FIN" = "deny:stopped_group" ] || fail "round $r C-14: final precall must deny:stopped_group, got $FIN"
    [ "$(scal "select state from public.pq_deliveries where id='$D'")" = sending ] && [ "$(scal "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$D' and kind <> 'reserved'")" = 0 ] || fail "round $r C-14: precall wrote"
    q -c "set session_replication_role = replica; delete from public.channel_group_members where group_id='$GRP'; update public.cp08_stops set active = false where scope_kind='group' and scope_id='$GRP'"
  fi
done

[ "$S" != "" ] || fail "no round ran"
if [ -n "${CP07_PG_LOG:-}" ]; then LOG1=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true); [ "$LOG1" = "$LOG0" ] || fail "server log shows $((LOG1 - LOG0)) deadlock(s)"; fi
echo "-- phase 5 abort/late/precall race OK: $ROUNDS rounds, C-13 catalog 1 + REPEATABLE READ hard-deny 1 + $RRN per-round (S6/S7), READ COMMITTED fresh-snapshot $FR, scenario:order seen:$SEEN"
