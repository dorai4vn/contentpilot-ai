#!/usr/bin/env bash
# CP08 phase 4 C-12 / FQ-8 race: REAL separate psql sessions on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a). The REAL installed pq_send_authorization
# (no stub, no test double) runs inside the REAL public.pq_begin_send. No provider, no send, no network; send_enabled/caps/mode rows are disposable fixtures restored on exit.
# Per round (CP07_RACE_ROUNDS, default 200 = full, 20 = fast), FIVE sessions:
#   holder     = takes the EXCLUSIVE project advisory lock `automation:<ws><project>` (what a setter holds) and keeps it
#   begin_send A, begin_send B (two deliveries / two channels of the same project, both Semi with an exact approved approval)
#   setter M   = public.set_sports_automation_mode(.., 'off')     (EXCLUSIVE advisory lock)
#   setter R   = public.set_sports_delivery_route(.., 'dynamic')  (EXCLUSIVE advisory lock; refused while the mode is not Off, which is fine: it must still not deadlock/false-allow)
# The 4 contenders are started one at a time in a rotating permutation of all 24 queue orders (both setter orders); each is seen BLOCKED on an ungranted advisory lock (pg_locks: 2 ShareLock = begin_send,
# 2 ExclusiveLock = setters) before the holder is released. Postgres grants waiters in FIFO order, so the expectation is exact:
#   a begin_send is allowed  <=> the round has a mode row (even rounds) AND it was queued BEFORE setter M. Odd rounds have NO mode row (absent = Off): every begin_send must be denied
#   whichever order. Allowed => state sending, 1 attempt, approval consumed by it, 4 quota events; denied => held/mode_off, 0 attempt, approval still approved, 0 quota event.
# Cross-checks per round: ledger (hub scope) == #allowed, consumed approvals == #allowed, reserved events == 4 x #allowed, 0 deadlock / lock timeout / hidden error, mode row = off after the setter.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
MGR=00000000-0000-0000-0000-0000000c7a02
DW=00000000-0000-0000-0000-0000000c7a11
ROUNDS=${CP07_RACE_ROUNDS:-200}
RUN=${CP08_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c8a_$RUN; APP=c8a${RUN//[^0-9a-z]/}
rm -rf "$TMP"; mkdir -m 700 "$TMP"
HF=$TMP/holder.fifo
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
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
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH1'"); VAR2=$(q -c "select id from public.cv_variants where channel_id='$CH2'")
STORY=$(q -c "select story_id from public.cv_variants where id='$VAR1'")
SNAP1=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1"); SNAP2=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR2' and revision=1")
AS1=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR1' and revision=1"); AS2=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR2' and revision=1")
[ -n "$HUB$PROJ$CH1$CH2$VAR1$VAR2$SNAP1$SNAP2$AS1$AS2" ] || fail "99u/99v fixture not found"
HAD_SETTINGS=$(q -c "select count(*) from contentpilot_private.cp08_hub_settings where hub_id='$HUB'")
HAD_MODE=$(q -c "select count(*) from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_ROUTE=$(q -c "select count(*) from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_CFG=$(q -c "select count(*) from public.cp08_channel_automation where channel_id in ('$CH1','$CH2')")
HAD_CAPS=$(q -c "select count(*) from contentpilot_private.cp08_quota_caps where workspace_id='$WS'")
HAD_INERT=$(q -c "select inert from public.hubs where id='$HUB'")
LOG0=0; [ -n "${CP07_PG_LOG:-}" ] && LOG0=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)
wipe() { q <<SQL
set session_replication_role = replica;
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
  exec 9>&- 2>/dev/null || true; exec 8>&- 2>/dev/null || true
  [ -n "${HPID:-}" ] && kill "$HPID" 2>/dev/null || true
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  [ -n "${LEGWIN:-}" ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_auto_publish_deliveries where window_id='$LEGWIN'; delete from contentpilot_private.sports_auto_publish_windows where id='$LEGWIN'" >/dev/null 2>&1 || true
  wipe >/dev/null 2>&1 || true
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
H_close() { exec 9>&-; wait "$HPID"; }
waiters() { q -c "select count(*) from pg_locks where locktype='advisory' and not granted"; }
blocked() { for _ in $(seq 150); do [ "$(waiters)" -ge "$1" ] && return 0; sleep 0.2; done; fail "expected $1 contender(s) blocked on the advisory lock, got $(waiters)"; }
bg() { local n=$1; shift; ( set +e; "$@" >"$TMP/o_$n.out" 2>&1; echo $? >"$TMP/o_$n.rc" ) & }
out() { cat "$TMP/o_$1.out"; }
st() { q -c "select state from public.pq_deliveries where id='$1'"; }
att() { q -c "select count(*) from public.pq_delivery_attempts where delivery_id='$1'"; }
evn() { q -c "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$1' and kind='reserved'"; }
appr() { q -c "select status || ':' || coalesce(consumed_by_delivery::text,'-') from public.cp08_approvals where channel_id='$1' and workspace_id='$WS'"; }

# ---- fixture (committed, restored on exit): Send gate ON, dynamic route, FN12 mode row (Semi), participating Semi channels, explicit caps, hub not inert
q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$HUB',true) \g /dev/null
select public.set_sports_delivery_route('$WS','$PROJ','dynamic','$CH2') \g /dev/null
select public.cp08_set_channel_automation('$CH1', null, '{"participates":true,"configured_mode":"semi","daily_quota":50}') \g /dev/null
select public.cp08_set_channel_automation('$CH2', null, '{"participates":true,"configured_mode":"semi","daily_quota":50}') \g /dev/null
SQL
DEST=$(q -c "select destination_id from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')")
[ -n "$DEST" ] || fail "route destination missing"
q <<SQL
update public.hubs set inert = false where id='$HUB';
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values ('$WS','$HUB',true) on conflict (workspace_id, hub_id) do update set send_enabled = true;
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values ('$WS','$HUB','hub',null,50), ('$WS','$HUB','platform','telegram',50)
  on conflict (workspace_id, hub_id, scope_kind, coalesce(platform, '')) do update set daily_cap = 50;
SQL
wipe

# all 24 queue orders of the 4 contenders (a = begin_send A, b = begin_send B, m = setter M, r = setter R). set_sports_automation_mode now takes the advisory X lock BEFORE the destination row (phase-4 migration), the same order as set_sports_delivery_route, so neither setter order may deadlock.
PERMS=(); for a in a b m r; do for b in a b m r; do [ $b = $a ] && continue; for c in a b m r; do [ $c = $a ] || [ $c = $b ] && continue; for d in a b m r; do [ $d = $a ] || [ $d = $b ] || [ $d = $c ] && continue; p="$a$b$c$d"; PERMS+=("$p"); done; done; done; done
[ "${#PERMS[@]}" = 24 ] || fail "permutation table"
KEY="automation:$WS$PROJ"
SEEN=""; ALLOW_N=0; DENY_N=0; SETR_OK=0; SETR_REFUSED=0
echo "-- C-12 / FQ-8: $ROUNDS rounds x 5 sessions (holder + 2 begin_send + mode setter + route setter), real installed hook, real advisory locks"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe
  D1=$(uuid); D2=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$D1','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',0,1,'$SNAP1','$AS1','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|0','UTF8')),'hex')),
 ('$D2','$WS','$HUB','$STORY','$CH2','telegram','$VAR2',0,1,'$SNAP2','$AS2','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH2|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id in ('$D1','$D2');
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, v.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions v on (v.workspace_id, v.hub_id, v.variant_id, v.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id in ('$D1','$D2');
update public.cp08_approvals set status = 'approved', approver_id = '$OWNER', revision_author_id = '$MGR', decided_at = now() where workspace_id = '$WS';
SQL
  if [ $((r % 2)) = 0 ]; then
    q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40) on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40"
    HASMODE=1
  else
    q -c "set session_replication_role = replica; delete from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')"
    HASMODE=0
  fi
  CL=$(sess $DW ${APP}w_c "select string_agg((e->>'delivery_id')||' '||(e->>'lease_token')||' '||(e->>'fence'), ',') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e;")
  for id in $D1 $D2; do case ",$CL" in *",$id "*) ;; *) fail "round $r: claim did not lease $id: $CL";; esac; done
  tok() { echo "$CL" | tr ',' '\n' | grep "^$1 " | cut -d' ' -f2; }; fen() { echo "$CL" | tr ',' '\n' | grep "^$1 " | cut -d' ' -f3; }
  T1=$(tok $D1); F1=$(fen $D1); T2=$(tok $D2); F2=$(fen $D2)
  ORDER=${PERMS[$(( (r / 2) % 24 ))]}
  H_open; H_send "begin; select pg_advisory_xact_lock(hashtextextended('$KEY',0));"; H_ready
  case " $SEEN " in *" $ORDER:$HASMODE "*) ;; *) SEEN="$SEEN $ORDER:$HASMODE";; esac
  k=0; POS_A=0; POS_B=0; POS_M=0
  for ((i = 0; i < 4; i++)); do
    c=${ORDER:$i:1}; k=$((k + 1))
    case $c in
      a) POS_A=$k; bg a sess $DW ${APP}w_a "select public.pq_begin_send('$D1','$T1',$F1)::text;" ;;
      b) POS_B=$k; bg b sess $DW ${APP}w_b "select public.pq_begin_send('$D2','$T2',$F2)::text;" ;;
      m) POS_M=$k; bg m sess $OWNER ${APP}w_m "select public.set_sports_automation_mode('$WS','$PROJ','$DEST','off',40)::text;" ;;
      r) bg r sess $OWNER ${APP}w_r "select public.set_sports_delivery_route('$WS','$PROJ','dynamic','$CH2')::text;" ;;
    esac
    blocked $k
  done
  SH=$(q -c "select count(*) from pg_locks where locktype='advisory' and not granted and mode='ShareLock'")
  EX=$(q -c "select count(*) from pg_locks where locktype='advisory' and not granted and mode='ExclusiveLock'")
  [ "$SH" = 2 ] && [ "$EX" = 2 ] || fail "round $r order $ORDER: expected 2 SHARED (begin_send) + 2 EXCLUSIVE (setters) advisory waiters, got $SH/$EX"
  H_send "rollback;"; H_close; wait
  for n in a b m r; do [ -f "$TMP/o_$n.rc" ] || fail "round $r: session $n produced no exit code"; done
  if grep -qiE "deadlock|40P01|55P03|lock timeout|canceling statement" "$TMP"/o_*.out; then fail "round $r order $ORDER: deadlock/lock-timeout: $(cat "$TMP"/o_*.out | head -5)"; fi
  [ "$(cat "$TMP/o_a.rc")" = 0 ] && [ "$(cat "$TMP/o_b.rc")" = 0 ] || fail "round $r order $ORDER: begin_send raised (a denial must be a committed hold, never an error): $(out a) $(out b)"
  [ "$(cat "$TMP/o_m.rc")" = 0 ] || fail "round $r order $ORDER: the mode setter must succeed: $(out m)"
  if [ "$(cat "$TMP/o_r.rc")" = 0 ]; then SETR_OK=$((SETR_OK + 1)); else SETR_REFUSED=$((SETR_REFUSED + 1)); fi
  A=0
  for pair in "$D1:$POS_A:$CH1:$AS1" "$D2:$POS_B:$CH2:$AS2"; do
    IFS=: read -r D POS CH _ <<<"$pair"
    if [ "$HASMODE" = 1 ] && [ "$POS" -lt "$POS_M" ]; then
      [ "$(st $D)" = sending ] && [ "$(att $D)" = 1 ] && [ "$(evn $D)" = 4 ] && [ "$(appr $CH)" = "consumed:$D" ] || fail "round $r order $ORDER: $D queued BEFORE the Off setter must be allowed exactly once (state $(st $D), attempts $(att $D), events $(evn $D), approval $(appr $CH))"
      A=$((A + 1)); ALLOW_N=$((ALLOW_N + 1))
    else
      [ "$(st $D)" = held ] && [ "$(q -c "select held_reason from public.pq_deliveries where id='$D'")" = mode_off ] && [ "$(att $D)" = 0 ] && [ "$(evn $D)" = 0 ] && [ "$(appr $CH)" = "approved:-" ] \
        || fail "round $r order $ORDER (mode row=$HASMODE): $D must be DENIED mode_off with no attempt/quota/approval change (false allow?): state $(st $D), attempts $(att $D), events $(evn $D), approval $(appr $CH)"
      DENY_N=$((DENY_N + 1))
    fi
  done
  [ "$(q -c "select coalesce(sum(used + reserved), 0) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind='hub' and dubai_day=(clock_timestamp() at time zone 'Asia/Dubai')::date")" = "$A" ] \
    || fail "round $r order $ORDER: HUB ledger != $A allowed"
  [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS' and status='consumed'")" = "$A" ] || fail "round $r: consumed approvals != $A"
  [ "$(q -c "select mode from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')")" = off ] || fail "round $r: mode must be off after the setter"
  [ $((r % 40)) = 0 ] && echo "ok - round $r order $ORDER mode_row=$HASMODE allowed=$A (positions A=$POS_A B=$POS_B M=$POS_M)"
done
[ "$ALLOW_N" -gt 0 ] && [ "$DENY_N" -gt 0 ] || fail "both outcomes must occur (allow $ALLOW_N, deny $DENY_N)"
NDIST=$(echo $SEEN | wc -w)
echo "-- distinct (order,mode-row) pairs exercised: $NDIST"
if [ "$ROUNDS" -ge 48 ]; then [ "$NDIST" = 48 ] || fail "expected exactly 48 distinct (order, mode-row) pairs, got $NDIST"; fi
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "server log shows a new deadlock"; fi
echo "ok - C-12/FQ-8: $ROUNDS rounds, 5 sessions, $NDIST distinct (queue order, mode-row) pairs (all 24 orders x present/absent when rounds>=48): allowed $ALLOW_N, denied $DENY_N, 0 false allow, 0 deadlock, ledger/approvals exact; route setter ok=$SETR_OK refused=$SETR_REFUSED"

# ---- C-3: REAL cp08_set_stop (channel scope) vs REAL pq_begin_send, both queue orders. Lock proof, no sleeps: a holder session takes the stop row FOR UPDATE; begin_send's step-2 SHARE row lock and set_stop's FOR UPDATE both
# queue behind it (pg_stat_activity wait_event_type = Lock, one contender at a time), then the holder rolls back and FIFO decides. send-first => allowed exactly once (1 attempt, approval consumed, 4 quota events), the stop commits after;
# stop-first => begin_send committed hold stopped_*, 0 attempt / 0 quota event / approval still approved.
STOP_INIT=$(q -c "select active::text || ':' || version from public.cp08_stops where scope_kind='channel' and scope_id='$CH1'")
[ -n "$STOP_INIT" ] || fail "C-3: channel stop row missing"
reset_stop() { q -c "set session_replication_role = replica; update public.cp08_stops set active=false, reason_code=null, version=${STOP_INIT#*:} where scope_kind='channel' and scope_id='$CH1'"; }
lockwait() { for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where application_name like '${APP}w_%' and wait_event_type='Lock'")" -ge "$1" ] && return 0; sleep 0.2; done; fail "C-3: expected $1 contender(s) blocked on the stop row lock"; }
q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40) on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40"
C3_SEND=0; C3_STOP=0
echo "-- C-3: $ROUNDS rounds, set_stop vs begin_send (alternating send-first / stop-first), stop row lock proof"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe; reset_stop
  D1=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$D1','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',0,1,'$SNAP1','$AS1','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$D1';
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, v.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions v on (v.workspace_id, v.hub_id, v.variant_id, v.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id='$D1';
update public.cp08_approvals set status = 'approved', approver_id = '$OWNER', revision_author_id = '$MGR', decided_at = now() where workspace_id = '$WS';
SQL
  CL=$(sess $DW ${APP}w_c "select string_agg((e->>'delivery_id')||' '||(e->>'lease_token')||' '||(e->>'fence'), ',') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e;")
  case ",$CL" in *",$D1 "*) ;; *) fail "C-3 round $r: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  V=$(q -c "select version from public.cp08_stops where scope_kind='channel' and scope_id='$CH1'")
  AUD0=$(q -c "select count(*) from contentpilot_private.cp08_audit_log where action='stop_set' and hub_id='$HUB'")
  H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='channel' and scope_id='$CH1' for update;"; H_ready
  if [ $((r % 2)) = 0 ]; then FIRST=send; else FIRST=stop; fi
  rm -f "$TMP"/o_s.* "$TMP"/o_t.*
  if [ $FIRST = send ]; then
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 1
    bg t sess $OWNER ${APP}w_t "select public.cp08_set_stop('channel','$CH1',$V,'incident')::text;"; lockwait 2
  else
    bg t sess $OWNER ${APP}w_t "select public.cp08_set_stop('channel','$CH1',$V,'incident')::text;"; lockwait 1
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 2
  fi
  H_send "rollback;"; H_close; wait
  for n in s t; do [ -f "$TMP/o_$n.rc" ] || fail "C-3 round $r: session $n produced no exit code"; done
  if grep -qiE "deadlock|40P01|55P03|lock timeout|canceling statement" "$TMP"/o_s.out "$TMP"/o_t.out; then fail "C-3 round $r $FIRST-first: deadlock/lock-timeout: $(cat "$TMP"/o_s.out "$TMP"/o_t.out | head -5)"; fi
  [ "$(cat "$TMP/o_s.rc")" = 0 ] && [ "$(cat "$TMP/o_t.rc")" = 0 ] || fail "C-3 round $r $FIRST-first: begin_send/set_stop raised (a denial is a committed hold, never an error): $(out s) $(out t)"
  grep -q '"result": "stopped"' "$TMP/o_t.out" || fail "C-3 round $r $FIRST-first: set_stop must report stopped: $(out t)"
  [ "$(q -c "select active::text || ':' || version from public.cp08_stops where scope_kind='channel' and scope_id='$CH1'")" = "true:$((V + 1))" ] || fail "C-3 round $r: stop must be active at version $((V + 1)) exactly once"
  [ "$(q -c "select count(*) from contentpilot_private.cp08_audit_log where action='stop_set' and hub_id='$HUB'")" = "$((AUD0 + 1))" ] || fail "C-3 round $r: exactly one new stop_set audit row expected (before $AUD0)"
  if [ $FIRST = send ]; then
    [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] && [ "$(appr $CH1)" = "consumed:$D1" ] || fail "C-3 round $r send-first: must be allowed exactly once (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"
    C3_SEND=$((C3_SEND + 1)); A=1
  else
    [ "$(st $D1)" = held ] && [ "$(q -c "select held_reason like 'stopped_%' from public.pq_deliveries where id='$D1'")" = t ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] && [ "$(appr $CH1)" = "approved:-" ] \
      || fail "C-3 round $r stop-first: must be a committed stopped_* hold with no attempt/quota/approval consumed (false allow?): state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1)"
    C3_STOP=$((C3_STOP + 1)); A=0
  fi
  [ "$(q -c "select coalesce(sum(used + reserved), 0) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind='hub' and dubai_day=(clock_timestamp() at time zone 'Asia/Dubai')::date")" = "$A" ] || fail "C-3 round $r $FIRST-first: HUB ledger != $A"
  [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS' and status='consumed'")" = "$A" ] || fail "C-3 round $r: consumed approvals != $A"
done
reset_stop
[ "$C3_SEND" -gt 0 ] && [ "$C3_STOP" -gt 0 ] || fail "C-3: both orders must occur (send-first $C3_SEND, stop-first $C3_STOP)"
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-3: server log shows a new deadlock"; fi
echo "ok - C-3: $ROUNDS rounds set_stop vs begin_send: send-first allowed $C3_SEND (1 attempt, approval consumed, 4 events, ledger 1), stop-first held stopped_* $C3_STOP (0 attempt/event/consume), 0 deadlock, stop state reset"

# ---- shared seed for C-2 / C-4: one queued delivery + one exact approved approval, then a lease claim (same SQL as the C-12 / C-3 fixtures above)
seed_d() { # delivery channel variant snapshot asset
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$1','$WS','$HUB','$STORY','$2','telegram','$3',0,1,'$4','$5','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$2|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$1';
insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  select d.workspace_id, d.hub_id, d.variant_id, d.revision, d.story_id, d.channel_id, d.platform, d.snapshot_id, v.content_sha256
    from public.pq_deliveries d join public.cv_variant_revisions v on (v.workspace_id, v.hub_id, v.variant_id, v.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) where d.id='$1';
update public.cp08_approvals set status = 'approved', approver_id = '$OWNER', revision_author_id = '$MGR', decided_at = now() where workspace_id = '$WS' and status = 'pending';
SQL
}
claim() { sess $DW ${APP}w_c "select string_agg((e->>'delivery_id')||' '||(e->>'lease_token')||' '||(e->>'fence'), ',') from jsonb_array_elements(public.pq_claim_deliveries('$WS',6)) e;"; }
scope_sum() { q -c "select coalesce(sum(used + reserved), 0) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind='$1' and dubai_day=(clock_timestamp() at time zone 'Asia/Dubai')::date"; }
no_deadlock() { if grep -qiE "deadlock|40P01|55P03|lock timeout|canceling statement" "$TMP"/o_*.out; then fail "$1: deadlock/lock-timeout: $(cat "$TMP"/o_*.out | head -5)"; fi; }
q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40) on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40"

# ---- C-2: TWO concurrent REAL pq_begin_send calls with the SAME delivery / lease token / fence (duplicate or replaying worker) for one valid approval. Lock proof: a holder takes the delivery row FOR UPDATE; both
# calls queue behind it (wait_event_type = Lock), the holder rolls back. begin_send serialises on that row: the first commits (sending, 1 attempt, 1 fence, approval consumed, 4 quota events); the second then sees state <> leased and
# RAISES stale_lease (CP710, hard error, nothing written); a later sequential replay of the same token is refused the same way. Never a second attempt / consume / reservation.
C2_N=0
echo "-- C-2: $ROUNDS rounds, 2 concurrent begin_send on the same delivery/token/fence, delivery row lock proof"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe; rm -f "$TMP"/o_*
  D1=$(uuid); seed_d $D1 $CH1 $VAR1 $SNAP1 $AS1
  CL=$(claim); case ",$CL" in *",$D1 "*) ;; *) fail "C-2 round $r: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  H_open; H_send "begin; select 1 from public.pq_deliveries where id='$D1' for update;"; H_ready
  bg p sess $DW ${APP}w_p "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 1
  bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 2
  H_send "rollback;"; H_close; wait
  for n in p s; do [ -f "$TMP/o_$n.rc" ] || fail "C-2 round $r: session $n produced no exit code"; done
  no_deadlock "C-2 round $r"
  OK=0; BAD=0
  for n in p s; do
    if [ "$(cat "$TMP/o_$n.rc")" = 0 ]; then grep -q '"result": "sending"' "$TMP/o_$n.out" || fail "C-2 round $r: the winner must report sending: $(out $n)"; OK=$((OK + 1))
    else grep -qE "stale_lease|CP710" "$TMP/o_$n.out" || fail "C-2 round $r: the loser must fail with stale_lease (CP710): $(out $n)"; BAD=$((BAD + 1)); fi
  done
  [ "$OK" = 1 ] && [ "$BAD" = 1 ] || fail "C-2 round $r: exactly one winner and one stale_lease loser expected (winners $OK, losers $BAD)"
  RP=$(sess $DW ${APP}w_r "select public.pq_begin_send('$D1','$T1',$F1)::text;" 2>&1 || true)
  echo "$RP" | grep -qE "stale_lease|CP710" || fail "C-2 round $r: a replay of the consumed token must be refused stale_lease: $RP"
  [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] && [ "$(appr $CH1)" = "consumed:$D1" ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 1 ] && [ "$(q -c "select attempt_count from public.pq_deliveries where id='$D1'")" = 1 ] \
    || fail "C-2 round $r: exactly one sending/attempt/fence/approval/4 events expected (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "C-2 round $r: ledger scope $s != 1"; done
  [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS' and status='consumed'")" = 1 ] || fail "C-2 round $r: consumed approvals != 1"
  C2_N=$((C2_N + 1))
done
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-2: server log shows a new deadlock"; fi
echo "ok - C-2: $C2_N rounds, 2 concurrent begin_send on one approval: 1 winner (sending, 1 attempt, 1 fence, approval consumed, 4 events, 4 ledger scopes = 1), 1 loser stale_lease (nothing written), replay refused, 0 deadlock"

# ---- C-4 / FQ-1: two distinct channels / two approved deliveries race the SAME binding cap through the REAL begin_send. Lock proof as C-12 (holder = project advisory X, both begin_send queued SHARED), then released together.
# Exactly one is allowed (sending, 1 attempt, 4 events, approval consumed), the other is a COMMITTED hold quota_exhausted (rc 0, 0 attempt / event, approval still approved); the four ledger scopes (hub, platform, channel, FN12 project-day) = 1.
# (a) binding HUB cap = 1;  (b) binding FN12 cap: mode daily_quota 2 with ONE real legacy claim row (same disposable insert as 99ze D9) => merged usage 1 + 1.
c4_round() { # label round
  local L=$1 r=$2
  wipe; rm -f "$TMP"/o_*
  D1=$(uuid); D2=$(uuid); seed_d $D1 $CH1 $VAR1 $SNAP1 $AS1; seed_d $D2 $CH2 $VAR2 $SNAP2 $AS2
  CL=$(claim); for id in $D1 $D2; do case ",$CL" in *",$id "*) ;; *) fail "$L round $r: claim did not lease $id: $CL";; esac; done
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  T2=$(echo "$CL" | tr ',' '\n' | grep "^$D2 " | cut -d' ' -f2); F2=$(echo "$CL" | tr ',' '\n' | grep "^$D2 " | cut -d' ' -f3)
  H_open; H_send "begin; select pg_advisory_xact_lock(hashtextextended('$KEY',0));"; H_ready
  bg a sess $DW ${APP}w_a "select public.pq_begin_send('$D1','$T1',$F1)::text;"; blocked 1
  bg b sess $DW ${APP}w_b "select public.pq_begin_send('$D2','$T2',$F2)::text;"; blocked 2
  H_send "rollback;"; H_close; wait
  for n in a b; do [ -f "$TMP/o_$n.rc" ] || fail "$L round $r: session $n produced no exit code"; done
  no_deadlock "$L round $r"
  [ "$(cat "$TMP/o_a.rc")" = 0 ] && [ "$(cat "$TMP/o_b.rc")" = 0 ] || fail "$L round $r: a quota denial must be a committed hold, never an error: $(out a) $(out b)"
  local allowed=0 denied=0 pair D CH
  for pair in "$D1:$CH1" "$D2:$CH2"; do
    IFS=: read -r D CH <<<"$pair"
    if [ "$(st $D)" = sending ]; then
      [ "$(att $D)" = 1 ] && [ "$(evn $D)" = 4 ] && [ "$(appr $CH)" = "consumed:$D" ] || fail "$L round $r: the allowed $D must have 1 attempt, 4 events, approval consumed"
      allowed=$((allowed + 1))
    else
      [ "$(st $D)" = held ] && [ "$(q -c "select held_reason from public.pq_deliveries where id='$D'")" = quota_exhausted ] && [ "$(att $D)" = 0 ] && [ "$(evn $D)" = 0 ] && [ "$(appr $CH)" = "approved:-" ] \
        || fail "$L round $r: the loser $D must be a committed quota_exhausted hold with no attempt/event/consume (state $(st $D), attempts $(att $D), events $(evn $D), approval $(appr $CH))"
      denied=$((denied + 1))
    fi
  done
  [ "$allowed" = 1 ] && [ "$denied" = 1 ] || fail "$L round $r: exactly one allow and one quota_exhausted hold expected (allowed $allowed, denied $denied) - over-allow means a lost quota update"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "$L round $r: ledger scope $s != 1 (partial write or double reservation)"; done
  [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS' and status='consumed'")" = 1 ] || fail "$L round $r: consumed approvals != 1"
}
q -c "update contentpilot_private.cp08_quota_caps set daily_cap = 1 where workspace_id='$WS' and hub_id='$HUB' and scope_kind='hub'"
echo "-- C-4 (a): $ROUNDS rounds, 2 channels / 2 approved deliveries, binding HUB cap = 1"
for r in $(seq 0 $((ROUNDS - 1))); do c4_round hub-cap $r; done
q -c "update contentpilot_private.cp08_quota_caps set daily_cap = 50 where workspace_id='$WS' and hub_id='$HUB' and scope_kind='hub'"
LEGWIN=$(q -c "set session_replication_role = replica; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values ('$WS','$PROJ','$DEST', now(), now() + interval '1 hour') returning id" | head -1)
[ -n "$LEGWIN" ] || fail "C-4: legacy window fixture not created"
q -c "set session_replication_role = replica; insert into contentpilot_private.sports_auto_publish_deliveries (window_id, request_id, slot, state) values ('$LEGWIN', gen_random_uuid(), 0, 'failed')"
q -c "update contentpilot_private.sports_automation_modes set daily_quota = 2 where (workspace_id,project_id)=('$WS','$PROJ')"
echo "-- C-4 (b) / FQ-1: $ROUNDS rounds, binding FN12 cap 2 = 1 real legacy claim row + 1 CP08 attempt"
for r in $(seq 0 $((ROUNDS - 1))); do
  c4_round fn12-cap $r
  [ "$(q -c "select contentpilot_private.cp08_fn12_used('$WS','$PROJ',(clock_timestamp() at time zone 'Asia/Dubai')::date)")" = 2 ] || fail "fn12-cap round $r: merged usage must be 1 legacy + 1 CP08 attempt = 2"
  [ "$(q -c "select count(*) from contentpilot_private.sports_auto_publish_deliveries where window_id='$LEGWIN'")" = 1 ] || fail "fn12-cap round $r: the legacy claim row must be unchanged"
done
q -c "update contentpilot_private.sports_automation_modes set daily_quota = 40 where (workspace_id,project_id)=('$WS','$PROJ')"
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-4: server log shows a new deadlock"; fi
echo "ok - C-4/FQ-1: $ROUNDS rounds HUB cap=1 + $ROUNDS rounds FN12 cap (1 legacy + 1 CP08): exactly 1 allow / 1 committed quota_exhausted hold, approvals/events/4 ledger scopes exact, 0 deadlock, legacy row untouched"

# ---- C-5: Auto -> Semi / Off (REAL set_sports_automation_mode) vs REAL pq_begin_send, both queue orders. Fixture = 99zf G3: project mode auto, channel auto, an active TIMED window (created at run time: now-1h .. now+2h, so no wall-clock
# assumption), full-day/all-days channel schedule (0..1440 min, mask 127 = Dubai-time independent), NO approval, aged/no earlier deliveries (wipe). Lock proof as C-12: holder = project advisory X, begin_send queues SHARED, the setter
# queues EXCLUSIVE (pg_locks ungranted ShareLock=1 / ExclusiveLock=1) before release; FIFO decides. send-first => allowed once as Auto (sending, 1 attempt, 4 events, ledger 1, NO approval created/consumed), then the setter commits.
# setter-first => committed hold: target semi => approval_required, target off => mode_off; 0 attempt / event / ledger; mode row = target either way.
[ -n "${LEGWIN:-}" ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_auto_publish_deliveries where window_id='$LEGWIN'; delete from contentpilot_private.sports_auto_publish_windows where id='$LEGWIN'" && LEGWIN=""
CFG0=$(q -c "select format('%L,%L,%L,%L', configured_mode, window_start_min, window_end_min, days_mask) from public.cp08_channel_automation where channel_id='$CH1'")
CFGR=$(q -c "select format('configured_mode=%L, window_start_min=%s, window_end_min=%s, days_mask=%s', configured_mode, coalesce(window_start_min::text,'null'), coalesce(window_end_min::text,'null'), coalesce(days_mask::text,'null')) from public.cp08_channel_automation where channel_id='$CH1'")
[ -n "$CFGR" ] || fail "C-5: channel config row missing"
C5_RESTORE() { q -c "update public.cp08_channel_automation set $CFGR, version = version + 1 where channel_id='$CH1'"; [ -n "${C5WIN:-}" ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_auto_publish_windows where id='$C5WIN'"; C5WIN=""; return 0; }
trap 'C5_RESTORE >/dev/null 2>&1 || true; cleanup' EXIT
C5_AUTO=0; C5_SEMI=0; C5_OFF=0
echo "-- C-5: $ROUNDS rounds, Auto->Semi/Off setter vs begin_send (alternating send-first / setter-first, target semi / off), project advisory lock proof"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe; rm -f "$TMP"/o_*
  [ -n "${C5WIN:-}" ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_auto_publish_windows where id='$C5WIN'"
  C5WIN=$(q -c "set session_replication_role = replica; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at) values ('$WS','$PROJ','$DEST', now() - interval '1 hour', now() + interval '2 hours') returning id" | head -1)
  [ -n "$C5WIN" ] || fail "C-5 round $r: window fixture not created"
  q -c "update public.cp08_channel_automation set configured_mode='auto', window_start_min=0, window_end_min=1440, days_mask=127, version = version + 1 where channel_id='$CH1'"
  q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','auto',40) on conflict (workspace_id, project_id) do update set mode = 'auto', destination_id = excluded.destination_id, daily_quota = 40"
  D1=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$D1','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',0,1,'$SNAP1','$AS1','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$D1';
SQL
  CL=$(claim); case ",$CL" in *",$D1 "*) ;; *) fail "C-5 round $r: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  if [ $((r % 2)) = 0 ]; then FIRST=send; else FIRST=set; fi
  if [ $(((r / 2) % 2)) = 0 ]; then TGT=semi; else TGT=off; fi
  H_open; H_send "begin; select pg_advisory_xact_lock(hashtextextended('$KEY',0));"; H_ready
  if [ $FIRST = send ]; then
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; blocked 1
    bg t sess $OWNER ${APP}w_t "select public.set_sports_automation_mode('$WS','$PROJ','$DEST','$TGT',40)::text;"; blocked 2
  else
    bg t sess $OWNER ${APP}w_t "select public.set_sports_automation_mode('$WS','$PROJ','$DEST','$TGT',40)::text;"; blocked 1
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; blocked 2
  fi
  SH=$(q -c "select count(*) from pg_locks where locktype='advisory' and not granted and mode='ShareLock'"); EX=$(q -c "select count(*) from pg_locks where locktype='advisory' and not granted and mode='ExclusiveLock'")
  [ "$SH" = 1 ] && [ "$EX" = 1 ] || fail "C-5 round $r $FIRST-first: expected 1 SHARED (begin_send) + 1 EXCLUSIVE (setter) advisory waiter, got $SH/$EX"
  H_send "rollback;"; H_close; wait
  for n in s t; do [ -f "$TMP/o_$n.rc" ] || fail "C-5 round $r: session $n produced no exit code"; done
  no_deadlock "C-5 round $r"
  [ "$(cat "$TMP/o_s.rc")" = 0 ] && [ "$(cat "$TMP/o_t.rc")" = 0 ] || fail "C-5 round $r $FIRST-first: begin_send/setter raised (a denial is a committed hold, never an error): $(out s) $(out t)"
  [ "$(q -c "select mode from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')")" = "$TGT" ] || fail "C-5 round $r: mode must be $TGT after the setter"
  [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS'")" = 0 ] || fail "C-5 round $r: an Auto path must never create or consume an approval"
  if [ $FIRST = send ]; then
    [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] || fail "C-5 round $r send-first (Auto): must be allowed exactly once (state $(st $D1), attempts $(att $D1), events $(evn $D1))"
    for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "C-5 round $r send-first: ledger scope $s != 1"; done
    C5_AUTO=$((C5_AUTO + 1))
  else
    if [ $TGT = semi ]; then WANT=approval_required; C5_SEMI=$((C5_SEMI + 1)); else WANT=mode_off; C5_OFF=$((C5_OFF + 1)); fi
    [ "$(st $D1)" = held ] && [ "$(q -c "select held_reason from public.pq_deliveries where id='$D1'")" = "$WANT" ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] \
      || fail "C-5 round $r setter-first ($TGT): must be a committed $WANT hold, no attempt/event (false allow?): state $(st $D1), reason $(q -c "select held_reason from public.pq_deliveries where id='$D1'"), attempts $(att $D1), events $(evn $D1)"
    for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 0 ] || fail "C-5 round $r setter-first: ledger scope $s != 0"; done
  fi
done
C5_RESTORE
q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40) on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40"
[ "$C5_AUTO" -gt 0 ] && [ "$C5_SEMI" -gt 0 ] && [ "$C5_OFF" -gt 0 ] || fail "C-5: all three outcomes must occur (auto-first $C5_AUTO, semi-first $C5_SEMI, off-first $C5_OFF)"
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-5: server log shows a new deadlock"; fi
echo "ok - C-5: $ROUNDS rounds Auto->Semi/Off vs begin_send: send-first allowed as Auto $C5_AUTO (1 attempt, 4 events, 4 ledger scopes = 1, no approval), setter-first held approval_required $C5_SEMI / mode_off $C5_OFF (0 attempt/event/ledger), 0 deadlock, channel config + window restored"

# ---- C-6: worker killed after authorization, before COMMIT. Named disposable worker session (${APP}w_k): BEGIN, REAL pq_begin_send succeeds (its own returned result 'sending' + backend pid are read back), the transaction stays idle in
# transaction (no COMMIT). A second session pg_terminate_backend()s exactly that pid and polls pg_stat_activity until it is gone (no sleep as proof). Proof: before and after the kill nothing is visible to other sessions - delivery still leased
# with the same token, 0 attempt, 0 fence row, 0 quota event, 0 ledger, approval still approved, attempt_count 0, audit row count unchanged. The legitimate retry (same token/fence) then succeeds exactly once (a second retry is stale_lease).
# 99zf J4 remains the separate in-transaction atomicity evidence.
WF=$TMP/worker.fifo
C6_N=0; C6_ROUNDS=$ROUNDS
echo "-- C-6: $C6_ROUNDS rounds, backend of an authorized-but-uncommitted begin_send terminated, then legitimate retry"
for r in $(seq 0 $((C6_ROUNDS - 1))); do
  wipe; rm -f "$TMP"/o_* "$TMP/k.out"
  D1=$(uuid); seed_d $D1 $CH1 $VAR1 $SNAP1 $AS1
  CL=$(claim); case ",$CL" in *",$D1 "*) ;; *) fail "C-6 round $r: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  AUD0=$(q -c "select count(*) from contentpilot_private.cp08_audit_log where hub_id='$HUB'")
  rm -f "$WF"; mkfifo "$WF"; PGAPPNAME=${APP}w_k psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -o "$TMP/k.out" <"$WF" & WPID=$!; exec 8>"$WF"
  { as $DW; echo "begin;"; echo "select pg_backend_pid();"; echo "select public.pq_begin_send('$D1','$T1',$F1)::text;"; } >&8
  for _ in $(seq 150); do grep -q '"result": "sending"' "$TMP/k.out" 2>/dev/null && break; sleep 0.2; done
  grep -q '"result": "sending"' "$TMP/k.out" || fail "C-6 round $r: the worker's begin_send did not return sending: $(cat "$TMP/k.out" 2>/dev/null)"
  KPID=$(head -1 "$TMP/k.out"); case "$KPID" in ''|*[!0-9]*) fail "C-6 round $r: worker backend pid not captured: $KPID";; esac
  [ "$(q -c "select state || '/' || application_name from pg_stat_activity where pid=$KPID")" = "idle in transaction/${APP}w_k" ] || fail "C-6 round $r: worker $KPID must be idle in transaction as ${APP}w_k"
  c6_clean() { # $1 label
    [ "$(st $D1)" = leased ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] && [ "$(appr $CH1)" = "approved:-" ] \
      && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 0 ] && [ "$(q -c "select attempt_count from public.pq_deliveries where id='$D1'")" = 0 ] \
      && [ "$(q -c "select count(*) from contentpilot_private.pq_leases where delivery_id='$D1' and lease_token='$T1'")" = 1 ] \
      && [ "$(q -c "select count(*) from contentpilot_private.cp08_audit_log where hub_id='$HUB'")" = "$AUD0" ] \
      || fail "C-6 round $r $1: uncommitted authorization leaked (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"
    for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 0 ] || fail "C-6 round $r $1: ledger scope $s leaked"; done
  }
  c6_clean "before kill (uncommitted)"
  [ "$(q -c "select pg_terminate_backend(pid) from pg_stat_activity where pid=$KPID and application_name='${APP}w_k'")" = t ] || fail "C-6 round $r: could not terminate worker $KPID"
  for _ in $(seq 150); do [ "$(q -c "select count(*) from pg_stat_activity where pid=$KPID")" = 0 ] && break; sleep 0.2; done
  [ "$(q -c "select count(*) from pg_stat_activity where pid=$KPID")" = 0 ] || fail "C-6 round $r: worker $KPID still alive after terminate"
  exec 8>&-; wait "$WPID" 2>/dev/null || true
  c6_clean "after kill"
  RT=$(sess $DW ${APP}w_r "select public.pq_begin_send('$D1','$T1',$F1)::text;") || fail "C-6 round $r: legitimate retry failed: $RT"
  echo "$RT" | grep -q '"result": "sending"' || fail "C-6 round $r: retry must report sending: $RT"
  [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] && [ "$(appr $CH1)" = "consumed:$D1" ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 1 ] && [ "$(q -c "select attempt_count from public.pq_deliveries where id='$D1'")" = 1 ] \
    || fail "C-6 round $r: retry must produce exactly one sending/attempt/fence/consume/4 events (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "C-6 round $r: after retry ledger scope $s != 1"; done
  RP=$(sess $DW ${APP}w_r2 "select public.pq_begin_send('$D1','$T1',$F1)::text;" 2>&1 || true)
  echo "$RP" | grep -qE "stale_lease|CP710" || fail "C-6 round $r: a second retry must be refused stale_lease: $RP"
  C6_N=$((C6_N + 1))
done
echo "ok - C-6: $C6_N rounds, authorized-but-uncommitted worker backend terminated (pid captured, gone from pg_stat_activity): no attempt/fence/event/ledger/audit/counter leak, approval still approved, lease intact; legitimate retry succeeded exactly once, 2nd retry stale_lease"

# ---- C-9 / C-8 fixture: disposable groups (names c9g_<run>_*), each seeded with its stop row by the REAL cp08_stop_seed insert trigger. CH1 is the delivery channel. Membership rows of these groups are removed on exit.
C9P="c9g_${RUN//[^0-9a-z]/}"
KEEP_G=00000000-0000-0000-0000-000000000000 # G1 (C-9 base group) is kept until C-9 ends; everything else run-owned is purged
# disposable fixture cleanup (privileged, like wipe): run-owned groups only (name prefix), memberships -> stop rows -> groups; errors are NOT swallowed (the group cap is 200)
GM_SQL() { echo "set session_replication_role = replica;
create temp table _g on commit drop as select id from public.channel_groups where workspace_id='$WS' and hub_id='$HUB' and name like '${C9P}%' and id <> '$KEEP_G';
delete from public.channel_group_members where group_id in (select id from public.channel_groups where workspace_id='$WS' and hub_id='$HUB' and name like '${C9P}%');
delete from public.cp08_stops where scope_kind='group' and scope_id in (select id from _g);
delete from public.channel_groups where id in (select id from _g);"; }
gm_clean() { { echo "begin;"; GM_SQL; echo "commit;"; } | q >/dev/null || fail "fixture cleanup of run-owned groups failed"; }
trap '{ KEEP_G=00000000-0000-0000-0000-000000000000; { echo "begin;"; GM_SQL; echo "commit;"; } | q >/dev/null 2>&1; } || true; C5_RESTORE >/dev/null 2>&1 || true; cleanup' EXIT
mkgrp() { local g; g=$(uuid); q -c "insert into public.channel_groups (id, workspace_id, hub_id, name) values ('$g','$WS','$HUB','${C9P}_$1_$g')" >/dev/null; echo "$g"; }
addm() { q -c "insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) values ('$WS','$HUB','$1','$CH1')" >/dev/null; }
gstop_active() { q -c "select active::text || ':' || version from public.cp08_stops where scope_kind='group' and scope_id='$1'"; }
reset_gstop() { q -c "set session_replication_role = replica; update public.cp08_stops set active=false, reason_code=null, version=1 where scope_kind='group' and scope_id='$1'" >/dev/null; }
one_delivery() { # sets D1 T1 F1 (queued -> leased, exact approved approval)
  wipe; rm -f "$TMP"/o_*
  D1=$(uuid); seed_d $D1 $CH1 $VAR1 $SNAP1 $AS1
  CL=$(claim); case ",$CL" in *",$D1 "*) ;; *) fail "$1: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
}
assert_allowed() { [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] && [ "$(appr $CH1)" = "consumed:$D1" ] || fail "$1: must be allowed exactly once (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"; for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "$1: ledger scope $s != 1"; done; }
assert_held() { # label reason-pattern
  [ "$(st $D1)" = held ] && [ "$(q -c "select held_reason like '$2' from public.pq_deliveries where id='$D1'")" = t ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] && [ "$(appr $CH1)" = "approved:-" ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 0 ] || fail "$1: must be a committed '$2' hold, no attempt/fence/event/consume (false allow?): state $(st $D1), reason $(q -c "select held_reason from public.pq_deliveries where id='$D1'"), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1)"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 0 ] || fail "$1: ledger scope $s != 0"; done
}
send_ok() { [ -f "$TMP/o_s.rc" ] && [ "$(cat "$TMP/o_s.rc")" = 0 ] || fail "$1: begin_send raised (a denial is a committed hold, never an error): $(out s)"; no_deadlock "$1"; }
G1=$(mkgrp base); KEEP_G=$G1

# ---- C-9: group membership change / group stop vs REAL begin_send. Lock proof (no sleeps): a holder takes a stop row FOR UPDATE; begin_send has already read the group set (read 1) when it queues on that row (wait_event_type=Lock).
#  r%4=0: a NEW group (created in the same transaction as its membership, so the seeded stop row exists) and CH1's membership in it are committed while begin_send is blocked  => read 2 differs => held membership_changed
#  r%4=1: CH1 is removed from its stable group G1 while begin_send is blocked                                                                                             => held membership_changed
#  r%4=2: stable member of G1; begin_send queued first, set_stop(group G1) second  (send-first)  => allowed once, the stop commits after
#  r%4=3: stable member of G1; set_stop(group G1) queued first, begin_send second (stop-first)  => held stopped_group
# Every outcome: no deadlock / lock timeout, no attempt/fence/consume/quota on a hold, exact ledger on an allow.
C9_ADD=0; C9_DEL=0; C9_SEND=0; C9_STOP=0
echo "-- C-9: $ROUNDS rounds, group membership change / group stop vs begin_send, stop row lock proof"
for r in $(seq 0 $((ROUNDS - 1))); do
  gm_clean; reset_gstop "$G1"; addm "$G1"; L="C-9 round $r"
  one_delivery "$L"
  case $((r % 4)) in
    0|1)
      H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='hub' and scope_id='$HUB' for update;"; H_ready
      bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 1
      if [ $((r % 4)) = 0 ]; then
        GN=$(uuid); q -c "with g as (insert into public.channel_groups (id, workspace_id, hub_id, name) values ('$GN','$WS','$HUB','${C9P}_new_$GN') returning id, workspace_id, hub_id) insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select workspace_id, hub_id, id, '$CH1' from g" >/dev/null
        [ "$(q -c "select count(*) from public.cp08_stops where scope_kind='group' and scope_id='$GN'")" = 1 ] || fail "$L: the new group's stop row was not seeded with the group"
        C9_ADD=$((C9_ADD + 1))
      else
        q -c "delete from public.channel_group_members where group_id='$G1' and channel_id='$CH1'" >/dev/null; C9_DEL=$((C9_DEL + 1))
      fi
      H_send "rollback;"; H_close; wait; send_ok "$L"
      assert_held "$L" membership_changed ;;
    2|3)
      V=$(q -c "select version from public.cp08_stops where scope_kind='group' and scope_id='$G1'")
      H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='group' and scope_id='$G1' for update;"; H_ready
      if [ $((r % 4)) = 2 ]; then
        bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 1
        bg t sess $OWNER ${APP}w_t "select public.cp08_set_stop('group','$G1',$V,'incident')::text;"; lockwait 2
      else
        bg t sess $OWNER ${APP}w_t "select public.cp08_set_stop('group','$G1',$V,'incident')::text;"; lockwait 1
        bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 2
      fi
      H_send "rollback;"; H_close; wait; send_ok "$L"
      [ -f "$TMP/o_t.rc" ] && [ "$(cat "$TMP/o_t.rc")" = 0 ] && grep -q '"result": "stopped"' "$TMP/o_t.out" || fail "$L: set_stop(group) must report stopped: $(out t)"
      [ "$(gstop_active "$G1")" = "true:$((V + 1))" ] || fail "$L: group stop must be active at version $((V + 1)) exactly once"
      if [ $((r % 4)) = 2 ]; then assert_allowed "$L send-first"; C9_SEND=$((C9_SEND + 1)); else assert_held "$L stop-first" stopped_group; C9_STOP=$((C9_STOP + 1)); fi ;;
  esac
done
reset_gstop "$G1"; KEEP_G=00000000-0000-0000-0000-000000000000; gm_clean # C-9 over: purge G1 too
if [ "$ROUNDS" -ge 4 ]; then [ "$C9_ADD" -gt 0 ] && [ "$C9_DEL" -gt 0 ] && [ "$C9_SEND" -gt 0 ] && [ "$C9_STOP" -gt 0 ] || fail "C-9: all four cases must occur (add $C9_ADD, remove $C9_DEL, send-first $C9_SEND, stop-first $C9_STOP)"; fi
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-9: server log shows a new deadlock"; fi
echo "ok - C-9: $ROUNDS rounds: membership added (new group) $C9_ADD / removed $C9_DEL during begin_send => committed membership_changed hold; group set_stop send-first allowed $C9_SEND (1 attempt, consume, 4 events), stop-first stopped_group $C9_STOP; 0 deadlock, no leak on any hold"

# ---- C-8: a NEWLY CREATED group (+ membership of CH1) vs REAL begin_send. The group's stop row is seeded by the insert trigger in the SAME transaction as the group, so there is no window where the group is visible without its stop row.
#  even rounds (send-first): the creator transaction (group + membership + REAL set_stop(group) = active stop, all UNCOMMITTED) is open while begin_send runs: it sees none of it and is allowed once; the creator then commits.
#  odd rounds (create-first): the creator COMMITS first; the next begin_send sees the member group with its ACTIVE stop row and must hold stopped_group (never allow, never stop_state_missing).
#  No sleeps: send-first proves the creator tx is open (idle in transaction) before begin_send; create-first reads the committed state afterwards.
C8_SEND=0; C8_CREATE=0
echo "-- C-8: $ROUNDS rounds, new group+member+stop creation vs begin_send (send-first / create-first)"
for r in $(seq 0 $((ROUNDS - 1))); do
  gm_clean; L="C-8 round $r"; one_delivery "$L"
  # authorized RPCs only (direct table DML is revoked): the group id is the RPC result (\\gset), membership via change_group_members, stop via cp08_set_stop; all in ONE transaction
  CREATE_SQL="select public.create_channel_group('$WS','$HUB','${C9P}_c8_${r}_'||substr(md5(random()::text),1,12)) as gn \\gset
select public.change_group_members('$WS','$HUB',:'gn',array['$CH1']::uuid[],'add');
select public.cp08_set_stop('group',:'gn',1,'incident')::text;"
  if [ $((r % 2)) = 0 ]; then
    # Fresh output per round; do not poll a prior creator's result or buffered output.
    C8_OUT="$TMP/c8_${r}.out"; C8_ERR="$TMP/c8_${r}.err"
    rm -f "$HF" "$C8_OUT" "$C8_ERR"; mkfifo "$HF"
    PGAPPNAME=${APP}h psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -o "$C8_OUT" <"$HF" 2>"$C8_ERR" & HPID=$!; exec 9>"$HF"
    # \o closes and flushes the result file while the creator transaction remains open.
    { as $OWNER; echo "begin;"; echo "$CREATE_SQL"; printf '%s\n' '\o /dev/null'; } >&9
    for _ in $(seq 150); do
      grep -q '"result": "stopped"' "$C8_OUT" 2>/dev/null && break
      kill -0 "$HPID" 2>/dev/null || break
      sleep 0.2
    done
    if ! grep -q '"result": "stopped"' "$C8_OUT" 2>/dev/null; then
      q -c "select state, wait_event_type, wait_event from pg_stat_activity where application_name='${APP}h'" >&2 || true
      fail "$L: creator transaction did not create+stop the group: $(cat "$C8_OUT" "$C8_ERR" 2>/dev/null)"
    fi
    H_ready
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; for _ in $(seq 150); do [ -f "$TMP/o_s.rc" ] && break; sleep 0.2; done
    [ -f "$TMP/o_s.rc" ] || fail "$L: begin_send must not block on an uncommitted creator transaction"
    H_send "commit;"; H_close; wait; send_ok "$L"; assert_allowed "$L send-first"; C8_SEND=$((C8_SEND + 1))
  else
    # The create-first scenario must also commit all three RPCs atomically.
    sess $OWNER ${APP}w_t "begin;
$CREATE_SQL
commit;" >"$TMP/o_t.out" 2>&1 || fail "$L: creator failed: $(cat "$TMP/o_t.out")"
    grep -q '"result": "stopped"' "$TMP/o_t.out" || fail "$L: creator did not report stopped: $(cat "$TMP/o_t.out")"
    GN=$(q -c "select id from public.channel_groups where workspace_id='$WS' and hub_id='$HUB' and name like '${C9P}_c8_${r}_%'")
    [ "$(gstop_active "$GN")" = "true:2" ] || fail "$L: the new group's stop must be active after its creation"
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; wait; send_ok "$L"
    assert_held "$L create-first" stopped_group; C8_CREATE=$((C8_CREATE + 1))
  fi
  GN=$(q -c "select id from public.channel_groups where workspace_id='$WS' and hub_id='$HUB' and name like '${C9P}_c8_${r}_%'")
  [ "$(gstop_active "$GN")" = "true:2" ] || fail "$L: creator must commit one active stop at version 2"
  [ "$(q -c "select count(*) from public.channel_group_members where group_id='$GN' and channel_id='$CH1'")" = 1 ] || fail "$L: creator must commit one membership"
  [ "$(st $D1)" != held ] || [ "$(q -c "select held_reason from public.pq_deliveries where id='$D1'")" != stop_state_missing ] || fail "$L: stop_state_missing means the new group was visible without its stop row"
done
gm_clean
if [ "$ROUNDS" -ge 2 ]; then [ "$C8_SEND" -gt 0 ] && [ "$C8_CREATE" -gt 0 ] || fail "C-8: both orders must occur (send-first $C8_SEND, create-first $C8_CREATE)"; fi
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-8: server log shows a new deadlock"; fi
echo "ok - C-8: $ROUNDS rounds new group+member+stop: send-first (uncommitted creator invisible) allowed $C8_SEND, create-first held stopped_group $C8_CREATE, never stop_state_missing, 0 deadlock, no leak"

# ---- C-10: persistent-Auto writers vs REAL begin_send, both orders (mode writer / absent mode row = C-5 / C-12). Fixture = C-5 Auto fixture but with a PERSISTENT window (infinity, created at run time) + channel opt-in; no timed window, no approval,
# full-day schedule (Dubai-time independent). Lock proof (no sleeps): a holder takes the row the writer must change FOR UPDATE; begin_send's FOR SHARE read and the writer both queue behind it (wait_event_type = Lock, one at a time), FIFO decides.
#  r%4=0 opt-in writer (REAL cp08_set_channel_automation auto_persistent_opt_in=false), send-first => allowed once as Auto (1 attempt, 4 events, ledger 1, no approval)
#  r%4=1 opt-in writer first => committed hold auto_not_opted_in
#  r%4=2 window end (fixture UPDATE ends_at=now on the persistent window row), send-first => allowed once;  r%4=3 window end first => committed hold auto_window_expired
# Honest limit: the only RPC that ends a window (set_sports_auto_publish_control) refuses unless the project mode is Semi, and mode changes are C-5; the window ender here is therefore a disposable-fixture UPDATE of the same column that RPC writes.
su() { local app=$1; shift; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -c "set session_replication_role = replica; $*"; }
c10_held() { # label reason
  [ "$(st $D1)" = held ] && [ "$(q -c "select held_reason from public.pq_deliveries where id='$D1'")" = "$2" ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 0 ] && [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS'")" = 0 ] \
    || fail "$1: must be a committed '$2' hold, no attempt/fence/event/approval (false allow?): state $(st $D1), reason $(q -c "select held_reason from public.pq_deliveries where id='$D1'"), attempts $(att $D1), events $(evn $D1)"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 0 ] || fail "$1: ledger scope $s != 0"; done
}
C5WIN=$(q -c "set session_replication_role = replica; insert into contentpilot_private.sports_auto_publish_windows (workspace_id, project_id, destination_id, starts_at, ends_at, persistent, max_per_slot, max_per_window, max_per_day) values ('$WS','$PROJ','$DEST', now() - interval '1 hour', 'infinity', true, 5, 40, 40) returning id" | head -1)
[ -n "$C5WIN" ] || fail "C-10: persistent window fixture not created"
[ "$(q -c "select auto_persistent_opt_in from public.cp08_channel_automation where channel_id='$CH1'")" = f ] || fail "C-10: fixture expects the channel opt-in to start false (restored afterwards)"
C10_OPT_S=0; C10_OPT_W=0; C10_WIN_S=0; C10_WIN_W=0
echo "-- C-10: $ROUNDS rounds, persistent opt-in writer / window end vs begin_send (both orders), row lock proof"
for r in $(seq 0 $((ROUNDS - 1))); do
  wipe; rm -f "$TMP"/o_*; L="C-10 round $r"
  q -c "set session_replication_role = replica; update contentpilot_private.sports_auto_publish_windows set ends_at = 'infinity' where id='$C5WIN'"
  q -c "update public.cp08_channel_automation set configured_mode='auto', auto_persistent_opt_in=true, window_start_min=0, window_end_min=1440, days_mask=127, version = version + 1 where channel_id='$CH1'"
  q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','auto',40) on conflict (workspace_id, project_id) do update set mode = 'auto', destination_id = excluded.destination_id, daily_quota = 40"
  [ "$(q -c "select count(*) from contentpilot_private.sports_auto_publish_windows where (workspace_id,project_id)=('$WS','$PROJ') and not persistent and starts_at <= clock_timestamp() and ends_at > clock_timestamp()")" = 0 ] || fail "$L: a timed window would mask the persistent source"
  D1=$(uuid)
  q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key) values
 ('$D1','$WS','$HUB','$STORY','$CH1','telegram','$VAR1',0,1,'$SNAP1','$AS1','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH1|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$D1';
SQL
  CL=$(claim); case ",$CL" in *",$D1 "*) ;; *) fail "$L: claim did not lease $D1: $CL";; esac
  T1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f2); F1=$(echo "$CL" | tr ',' '\n' | grep "^$D1 " | cut -d' ' -f3)
  CV=$(q -c "select version from public.cp08_channel_automation where channel_id='$CH1'")
  K=$((r % 4))
  if [ $K -lt 2 ]; then HOLD="select 1 from public.cp08_channel_automation where channel_id='$CH1' for update;"; WRITER="sess $OWNER ${APP}w_t \"select public.cp08_set_channel_automation('$CH1',$CV,'{\\\"auto_persistent_opt_in\\\":false}')::text;\""
  else HOLD="select 1 from contentpilot_private.sports_auto_publish_windows where id='$C5WIN' for update;"; WRITER="su ${APP}w_t \"update contentpilot_private.sports_auto_publish_windows set ends_at = clock_timestamp() where id='$C5WIN'\""; fi
  H_open; H_send "begin; $HOLD"; H_ready
  if [ $((K % 2)) = 0 ]; then
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 1
    bg t eval "$WRITER"; lockwait 2
  else
    bg t eval "$WRITER"; lockwait 1
    bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; lockwait 2
  fi
  H_send "rollback;"; H_close; wait
  for n in s t; do [ -f "$TMP/o_$n.rc" ] || fail "$L: session $n produced no exit code"; done
  no_deadlock "$L"
  [ "$(cat "$TMP/o_s.rc")" = 0 ] && [ "$(cat "$TMP/o_t.rc")" = 0 ] || fail "$L: begin_send/writer raised (a denial is a committed hold, never an error): $(out s) $(out t)"
  if [ $K -lt 2 ]; then [ "$(q -c "select auto_persistent_opt_in from public.cp08_channel_automation where channel_id='$CH1'")" = f ] || fail "$L: opt-in writer did not commit"
  else [ "$(q -c "select ends_at < 'infinity' from contentpilot_private.sports_auto_publish_windows where id='$C5WIN'")" = t ] || fail "$L: window end did not commit"; fi
  case $K in
    0|2) [ "$(st $D1)" = sending ] && [ "$(att $D1)" = 1 ] && [ "$(evn $D1)" = 4 ] && [ "$(q -c "select count(*) from public.cp08_approvals where workspace_id='$WS'")" = 0 ] || fail "$L send-first: must be allowed exactly once as Auto, no approval (state $(st $D1), attempts $(att $D1), events $(evn $D1))"
         for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 1 ] || fail "$L send-first: ledger scope $s != 1"; done
         if [ $K = 0 ]; then C10_OPT_S=$((C10_OPT_S + 1)); else C10_WIN_S=$((C10_WIN_S + 1)); fi ;;
    1) c10_held "$L opt-in writer first" auto_not_opted_in; C10_OPT_W=$((C10_OPT_W + 1)) ;;
    3) c10_held "$L window-end first" auto_window_expired; C10_WIN_W=$((C10_WIN_W + 1)) ;;
  esac
done
q -c "update public.cp08_channel_automation set auto_persistent_opt_in=false, version = version + 1 where channel_id='$CH1'"
C5_RESTORE
q -c "insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota) values ('$WS','$PROJ','$DEST','semi',40) on conflict (workspace_id, project_id) do update set mode = 'semi', destination_id = excluded.destination_id, daily_quota = 40"
if [ "$ROUNDS" -ge 4 ]; then [ "$C10_OPT_S" -gt 0 ] && [ "$C10_OPT_W" -gt 0 ] && [ "$C10_WIN_S" -gt 0 ] && [ "$C10_WIN_W" -gt 0 ] || fail "C-10: all four cases must occur"; fi
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "C-10: server log shows a new deadlock"; fi
echo "ok - C-10: $ROUNDS rounds persistent Auto: opt-in writer send-first allowed $C10_OPT_S / writer-first auto_not_opted_in $C10_OPT_W; window end send-first allowed $C10_WIN_S / end-first auto_window_expired $C10_WIN_W; 0 deadlock, exact state/ledger, no approval"

# ---- C-11: HARD errors roll everything back (focused fault injection on the disposable fixture; 99zf E3/J4 remain the generic fault / outer-insert evidence). REAL begin_send on a Semi delivery with an exact approved approval:
#  r%3=0 SQLSTATE 55P03 from a REAL finite lock_timeout (the authorization function's own SET lock_timeout='3s' is the effective bound; the session 300ms SET is overridden by it) on the project advisory lock held EXCLUSIVE by a holder (what a setter holds)
#  r%3=1 SQLSTATE 55P03 from the same 3s function lock_timeout on the hub stop row held FOR UPDATE (hook step 2)
#  r%3=2 SQLSTATE 40P01 DETERMINISTIC fault injection (a disposable trigger on the outer pq_delivery_attempts insert, as 99zf J4; no real deadlock, whose victim is not a contract) after the authorization allowed
# Expected: begin_send RAISES (rc != 0, exact SQLSTATE in the error) - never an allow, never a quiet hold; afterwards delivery still leased with the same token, 0 attempt/fence/event/ledger/audit change, approval still approved;
# the legitimate retry is then allowed exactly once.
LOG1=0; [ -n "${CP07_PG_LOG:-}" ] && LOG1=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)
C11_A=0; C11_S=0; C11_D=0
echo "-- C-11: $ROUNDS rounds, 55P03 (advisory / stop row) and 40P01 injected-fault into REAL begin_send, hard rollback + clean retry"
for r in $(seq 0 $((ROUNDS - 1))); do
  L="C-11 round $r"; one_delivery "$L"
  AUD0=$(q -c "select count(*) from contentpilot_private.cp08_audit_log where hub_id='$HUB'")
  case $((r % 3)) in
    0) WANT=55P03; H_open; H_send "begin; select pg_advisory_xact_lock(hashtextextended('$KEY',0));"; H_ready
       bg s sess $DW ${APP}w_s "set lock_timeout='300ms'; select public.pq_begin_send('$D1','$T1',$F1)::text;"; SP=$!; wait $SP; C11_A=$((C11_A + 1)) ;;
    1) WANT=55P03; H_open; H_send "begin; select 1 from public.cp08_stops where scope_kind='hub' and scope_id='$HUB' for update;"; H_ready
       bg s sess $DW ${APP}w_s "set lock_timeout='300ms'; select public.pq_begin_send('$D1','$T1',$F1)::text;"; SP=$!; wait $SP; C11_S=$((C11_S + 1)) ;;
    2) WANT=40P01; H_open; H_send "begin; select 1;"; H_ready
       q -c "create function public.cp08_c11_boom() returns trigger language plpgsql as \$f\$ begin raise exception 'injected 40P01 fault' using errcode='40P01'; end \$f\$; create trigger cp08_c11_boom before insert on public.pq_delivery_attempts for each row execute function public.cp08_c11_boom()"
       bg s sess $DW ${APP}w_s "select public.pq_begin_send('$D1','$T1',$F1)::text;"; SP=$!; wait $SP; C11_D=$((C11_D + 1))
       q -c "drop trigger cp08_c11_boom on public.pq_delivery_attempts; drop function public.cp08_c11_boom()" ;;
  esac
  H_send "rollback;"; H_close
  [ -f "$TMP/o_s.rc" ] && [ "$(cat "$TMP/o_s.rc")" != 0 ] && grep -q "$WANT" "$TMP/o_s.out" || fail "$L: begin_send must RAISE SQLSTATE $WANT (rc $(cat "$TMP/o_s.rc" 2>/dev/null)): $(out s)"
  [ "$(st $D1)" = leased ] && [ "$(att $D1)" = 0 ] && [ "$(evn $D1)" = 0 ] && [ "$(appr $CH1)" = "approved:-" ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_attempt_fences where delivery_id='$D1'")" = 0 ] && [ "$(q -c "select attempt_count from public.pq_deliveries where id='$D1'")" = 0 ] \
    && [ "$(q -c "select count(*) from contentpilot_private.pq_leases where delivery_id='$D1' and lease_token='$T1'")" = 1 ] \
    && [ "$(q -c "select count(*) from contentpilot_private.cp08_audit_log where hub_id='$HUB'")" = "$AUD0" ] \
    || fail "$L: hard $WANT error left residue (state $(st $D1), attempts $(att $D1), events $(evn $D1), approval $(appr $CH1))"
  for s in hub platform channel fn12_project_day; do [ "$(scope_sum $s)" = 0 ] || fail "$L: ledger scope $s leaked after $WANT"; done
  RT=$(sess $DW ${APP}w_r "select public.pq_begin_send('$D1','$T1',$F1)::text;") || fail "$L: legitimate retry failed: $RT"
  echo "$RT" | grep -q '"result": "sending"' || fail "$L: retry must report sending: $RT"
  assert_allowed "$L retry"
done
if [ "$ROUNDS" -ge 3 ]; then [ "$C11_A" -gt 0 ] && [ "$C11_S" -gt 0 ] && [ "$C11_D" -gt 0 ] || fail "C-11: all three injections must occur (advisory $C11_A, stop row $C11_S, fault $C11_D)"; fi
if [ -n "${CP07_PG_LOG:-}" ]; then [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG1" ] || fail "C-11: server log shows an unexpected real deadlock"; fi
echo "ok - C-11: $ROUNDS rounds hard errors raised by real begin_send: 55P03 lock_timeout on advisory lock $C11_A / on stop row $C11_S, 40P01 injected fault $C11_D; 0 attempt/fence/event/ledger/audit residue, approval still approved, retry allowed exactly once"
