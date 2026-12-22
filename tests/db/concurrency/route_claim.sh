#!/usr/bin/env bash
# CP04.1 concurrency (two real sessions, disposable database of scripts/test-db.sh): the route/mode setters
# (set_sports_automation_mode, set_sports_delivery_route) hold pg_advisory_xact_lock('automation:'||workspace||project). The delivery claim
# and queue-creation triggers take the same lock in SHARED mode. Barriers are deterministic: the first session holds its transaction open
# (pg_sleep inside the transaction) while the second one starts; every wait is bounded by lock_timeout/statement_timeout.
# Not covered (documented residual): an external HTTP call already in flight cannot be rolled back by any database lock.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=cc000000-0000-0000-0000-000000000001
PROJECT=cc000000-0000-0000-0000-0000000000a1
OWNER=00000000-0000-0000-0000-000000000cc1
WORKER=00000000-0000-0000-0000-000000000cc2
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"

# ---- fixture (no real credentials: dummy envelope shape only) ----
q -o /dev/null <<SQL
insert into auth.users (id,email) values ('$OWNER','cc-1@example.test'),('$WORKER','cc-2@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP04.1 concurrency WS','$OWNER');
insert into public.workspace_members (workspace_id,user_id,role) values ('$WS','$WORKER','member');
insert into contentpilot_private.sports_news_workers (workspace_id,user_id) values ('$WS','$WORKER');
select set_config('request.jwt.claim.sub','$OWNER',false);
insert into public.content_projects (id,workspace_id,name) values ('$PROJECT','$WS','Football');
SQL
HUB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_hub('$WS','CC Hub','cc-hub');
SQL
)
CH=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS','$HUB','telegram','CC TG','-1004000000001');
SQL
)
q -o /dev/null <<SQL
insert into public.channel_credentials (workspace_id,hub_id,channel_id,version,key_id,ciphertext)
values ('$WS','$HUB','$CH',1,'k1abcd','v1.k1abcd.'||repeat('S',22)||'.'||repeat('I',16)||'.'||repeat('T',22)||'.BODYBODYBODY');
update public.social_channels set credential_status='active', credential_version=1 where id='$CH';
SQL
LEGACY=$(q -c "insert into public.publishing_destinations (workspace_id,kind,name,target_ref) values ('$WS','telegram','CC legacy','-1004999999999') returning id" | head -1)
q -c "insert into contentpilot_private.sports_automation_modes (workspace_id,project_id,destination_id,mode) values ('$WS','$PROJECT','$LEGACY','semi')"
mkpost() { # <n> -> pending request on LEGACY
  q -o /dev/null <<SQL
select set_config('request.jwt.claim.sub','$OWNER',false);
insert into public.content_posts (id,workspace_id,project_id,title,body) values ('cc000000-0000-0000-0000-0000000000b$1','$WS','$PROJECT','Tin $1','Noi dung');
insert into public.content_publish_requests (id,workspace_id,post_id,post_version,request_source,requested_by,expires_at,destination_id)
values ('cc000000-0000-0000-0000-0000000000c$1','$WS','cc000000-0000-0000-0000-0000000000b$1',1,'user','$OWNER',now()+interval '7 days','$LEGACY');
SQL
}
approve_row() {
  q -o /dev/null <<SQL
select set_config('request.jwt.claim.sub','$OWNER',false);
update public.content_publish_requests set status='approved', decided_by='$OWNER', decided_at=clock_timestamp()+interval '1 second' where id='cc000000-0000-0000-0000-0000000000c$1';
insert into public.publish_deliveries (id,workspace_id,request_id,destination_id,post_id,post_version,status,attempt_count,completed_at,last_error_code,next_attempt_at,idempotency_key)
values ('cc000000-0000-0000-0000-0000000000d$1','$WS','cc000000-0000-0000-0000-0000000000c$1','$LEGACY','cc000000-0000-0000-0000-0000000000b$1',1,'${2:-queued}',
  case when '${2:-queued}'='failed' then 1 else 0 end, case when '${2:-queued}'='failed' then now() end, case when '${2:-queued}'='failed' then 'telegram_error' end, now(),'request:cc000000-0000-0000-0000-0000000000c$1');
SQL
}
sending() { q -c "select count(*) from public.publish_deliveries where status='sending' and workspace_id='$WS'"; }
route() { q -c "select coalesce((select route from contentpilot_private.sports_delivery_routes where project_id='$PROJECT'),'legacy')"; }
claim() { # <outfile> [hold seconds]
  q <<SQL >"$1" 2>&1 || true
$BOUND
begin;
$(as $WORKER)
select count(*) from public.claim_social_deliveries('$WS', array['$LEGACY'::uuid]);
select pg_sleep(${2:-0});
commit;
SQL
}
OUT=$(mktemp -d)
RACE_APP=rc$$
cleanup() { # reap holder + contender sessions of section 6, then remove temp files
  exec 9>&- 2>/dev/null || true
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${RACE_APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$OUT"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# Fixture images: the claim needs rss_image_ok; bypass for this test only by claiming a row whose gate is satisfied.
# (rss_image_ok is true for non-RSS posts: see 95_rss_image_guard.sql.)

# ---- 1. EMERGENCY STOP vs a claim whose statement already read mode=semi: the claim waits for the Off setter, then fails closed ----
# (A queued / retryable / approved-undelivered row is "outstanding", so it also blocks a route switch; see scenario 2.)
mkpost 1; approve_row 1
(
  q <<SQL >"$OUT/setter1" 2>&1 || true
$BOUND
begin;
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$LEGACY','off',10);
select pg_sleep(4);
commit;
SQL
) &
sleep 1.5
S=$(date +%s)
claim "$OUT/claim1" 0
E=$(date +%s)
wait
[[ "$(q -c "select mode from contentpilot_private.sports_automation_modes where project_id='$PROJECT'")" == "off" ]] || { cat "$OUT/setter1" >&2; fail "setter did not switch Off"; }
grep -q 'route_revalidation_failed:automation_off' "$OUT/claim1" || { cat "$OUT/claim1" >&2; fail "claim that started before Off committed was not refused (claim output above)"; }
[[ "$(sending)" == "0" ]] || fail "a claim started after Off committed"
(( E - S >= 1 )) || fail "claim did not wait for the setter's lock (waited $((E - S))s); the barrier is not effective"
echo "  ok - a claim that started before Off committed waits for it and then fails closed (emergency stop is a hard barrier)"
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$LEGACY','semi',10);
SQL
q -o /dev/null -c "update public.publish_deliveries set status='cancelled', completed_at=now() where workspace_id='$WS' and status not in ('cancelled','succeeded')"

# ---- 2. CLAIM FIRST, setter second: the setter waits for the claim, then sees the sending row and refuses ----
mkpost 2; approve_row 2
( claim "$OUT/claim2" 4 ) &
sleep 1.5
S=$(date +%s)
q <<SQL >"$OUT/setter2" 2>&1 || true
$BOUND
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$LEGACY','off',10);
select public.set_sports_delivery_route('$WS','$PROJECT','dynamic','$CH');
SQL
E=$(date +%s)
wait
grep -qx '1' "$OUT/claim2" || { cat "$OUT/claim2" >&2; fail "first claim did not succeed"; }
grep -q 'route_blocked_outstanding' "$OUT/setter2" || { cat "$OUT/setter2" >&2; fail "route switch was not refused while a claim was in flight (setter output above)"; }
[[ "$(route)" == "legacy" ]] || fail "route changed although work was outstanding"
(( E - S >= 1 )) || fail "setter did not wait for the in-flight claim (waited $((E - S))s)"
echo "  ok - a route switch started during an in-flight claim waits, then is refused (route_blocked_outstanding); route stays legacy"
q -o /dev/null -c "update public.publish_deliveries set status='cancelled', completed_at=now() where workspace_id='$WS' and status not in ('cancelled','succeeded')"
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$LEGACY','semi',10);
SQL

# ---- 3. duplicate claims: two concurrent claims of ONE queued row => exactly one wins ----
mkpost 3; approve_row 3
( claim "$OUT/dup1" 0 ) & ( claim "$OUT/dup2" 0 ) &
wait
WON=$(cat "$OUT/dup1" "$OUT/dup2" | grep -cx '1' || true)
[[ "$WON" == "1" && "$(sending)" == "1" ]] || fail "duplicate claim: $WON winners, $(sending) sending rows (expected exactly 1)"
echo "  ok - concurrent claims of one delivery: exactly one winner, no duplicate"
q -o /dev/null -c "update public.publish_deliveries set status='cancelled', completed_at=now() where workspace_id='$WS' and status not in ('cancelled','succeeded')"

# ---- 4. approval/queue creation vs route switch: a request cannot be queued onto the legacy destination once the route owns the project ----
mkpost 4
(
  q <<SQL >"$OUT/setter4" 2>&1 || true
$BOUND
begin;
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$LEGACY','off',10);
select public.set_sports_delivery_route('$WS','$PROJECT','dynamic','$CH');
select pg_sleep(4);
commit;
SQL
) &
sleep 1.5
S=$(date +%s)
q <<SQL >"$OUT/approve4" 2>&1 || true
$BOUND
$(as $OWNER)
select public.approve_publish_request('cc000000-0000-0000-0000-0000000000c4'::uuid, 1, '$LEGACY'::uuid);
SQL
E=$(date +%s)
wait
[[ "$(route)" == "dynamic" ]] || { cat "$OUT/setter4" >&2; fail "setter 4 did not switch the route"; }
grep -q 'route_revalidation_failed' "$OUT/approve4" || { cat "$OUT/approve4" >&2; fail "approval was queued onto the legacy destination after the route switch"; }
[[ "$(q -c "select count(*) from public.publish_deliveries where request_id='cc000000-0000-0000-0000-0000000000c4'")" == "0" ]] || fail "a delivery was queued for the stale approval"
[[ "$(q -c "select status from public.content_publish_requests where id='cc000000-0000-0000-0000-0000000000c4'")" == "pending" ]] || fail "refused approval must stay pending (no retarget)"
(( E - S >= 1 )) || fail "approval did not wait for the route switch (waited $((E - S))s)"
echo "  ok - approval racing a route switch waits, then fails closed; request stays pending on its original destination (no retarget)"

# ---- 5. rotation/revocation race: a dynamic claim after the credential was revoked is refused (fresh state, no stale pass) ----
CD=$(q -c "select id from public.publishing_destinations where channel_id='$CH'")
q -o /dev/null <<SQL
select set_config('request.jwt.claim.sub','$OWNER',false);
insert into public.content_posts (id,workspace_id,project_id,title,body) values ('cc000000-0000-0000-0000-0000000000b5','$WS','$PROJECT','Tin 5','Noi dung');
insert into public.content_publish_requests (id,workspace_id,post_id,post_version,request_source,requested_by,expires_at,destination_id)
values ('cc000000-0000-0000-0000-0000000000c5','$WS','cc000000-0000-0000-0000-0000000000b5',1,'user','$OWNER',now()+interval '7 days','$CD');
update public.content_publish_requests set status='approved', decided_by='$OWNER', decided_at=clock_timestamp()+interval '1 second' where id='cc000000-0000-0000-0000-0000000000c5';
insert into public.publish_deliveries (id,workspace_id,request_id,destination_id,post_id,post_version,status,next_attempt_at,idempotency_key)
values ('cc000000-0000-0000-0000-0000000000d5','$WS','cc000000-0000-0000-0000-0000000000c5','$CD','cc000000-0000-0000-0000-0000000000b5',1,'queued',now(),'request:cc000000-0000-0000-0000-0000000000c5');
SQL
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$CD','semi',10);
SQL
q -o /dev/null -c "update public.social_channels set credential_status='revoked' where id='$CH'"
claim_dyn() { q <<SQL >"$1" 2>&1 || true
$BOUND
begin;
$(as $WORKER)
select count(*) from public.claim_social_deliveries('$WS', array['$CD'::uuid]);
commit;
SQL
}
claim_dyn "$OUT/dyn1"
grep -qx '1' "$OUT/dyn1" && fail "claim succeeded with a revoked credential"
[[ "$(sending)" == "0" ]] || fail "revoked-credential claim left a sending row"
echo "  ok - claim after credential revocation is refused (nothing sending, no fallback to the legacy destination)"

# ---- 6. FQ-5 (CP08 design 16): legacy in-flight claim (SHARED advisory) vs the project setters (EXCLUSIVE), both orders, >=200 rounds ----
# Own project (P2) on the legacy destination, mode Semi, no route row (= legacy). Per round three REAL independent sessions: C = claim_social_deliveries (SHARED),
# M = set_sports_automation_mode(off) and R = set_sports_delivery_route(dynamic) (both EXCLUSIVE). A holder session keeps the project's EXCLUSIVE lock; the contenders are
# started one at a time in a rotating permutation of all 6 queue orders and each is seen BLOCKED (pg_locks: 1 ShareLock + 2 ExclusiveLock ungranted) before the holder is released.
# Postgres grants waiters FIFO, so the outcome is exact: the claim is allowed <=> C queued BEFORE M; denied => route_revalidation_failed:automation_off, nothing sending.
# R never succeeds: before M it is refused because the mode is not Off, after M because the destination has an outstanding delivery (queued or sending); route stays legacy.
# No provider call, no deadlock, no lock timeout, nothing left behind (delivery cancelled each round, holder/contenders reaped).
ROUNDS=${CP07_RACE_ROUNDS:-200}
P2=cc000000-0000-0000-0000-0000000000a2
q -o /dev/null <<SQL
select set_config('request.jwt.claim.sub','$OWNER',false);
insert into public.content_projects (id,workspace_id,name) values ('$P2','$WS','Football FQ5');
SQL
LEG2=$(q -c "insert into public.publishing_destinations (workspace_id,kind,name,target_ref) values ('$WS','telegram','CC legacy FQ5','-1004999999998') returning id" | head -1)
HF=$OUT/holder.fifo
KEY="automation:$WS$P2"
bgs() { local n=$1; shift; ( set +e; PGAPPNAME=$RACE_APP$n q <<SQL >"$OUT/r_$n.out" 2>&1
$BOUND
$*
SQL
) 9>&- & } # 9>&-: the contender must not inherit the holder's fifo write end
waiting() { q -c "select count(*) from pg_locks l join pg_stat_activity a using (pid) where l.locktype='advisory' and not l.granted and a.application_name like '${RACE_APP}%'"; }
wait_blocked() { for _ in $(seq 400); do [ "$(waiting)" -ge "$1" ] && return 0; sleep 0.05; done; fail "FQ-5 round $RND: expected $1 contender(s) blocked on the advisory lock, got $(waiting)"; }
PERMS=(cmr crm mcr mrc rcm rmc)
ALLOWED=0; DENIED=0
echo "-- FQ-5: $ROUNDS rounds x 4 sessions (holder + claim + mode setter + route setter), real advisory locks"
for RND in $(seq 0 $((ROUNDS - 1))); do
  P=${PERMS[$((RND % 6))]}
  PO=$(cat /proc/sys/kernel/random/uuid); RQ=$(cat /proc/sys/kernel/random/uuid); DL=$(cat /proc/sys/kernel/random/uuid)
  q -o /dev/null <<SQL
update public.publish_deliveries set status='cancelled', completed_at=now() where workspace_id='$WS' and status not in ('cancelled','succeeded');
select set_config('request.jwt.claim.sub','$OWNER',false);
select public.set_sports_automation_mode('$WS','$P2','$LEG2','semi',10);
insert into public.content_posts (id,workspace_id,project_id,title,body) values ('$PO','$WS','$P2','FQ5 $RND','Noi dung');
insert into public.content_publish_requests (id,workspace_id,post_id,post_version,request_source,requested_by,expires_at,destination_id)
values ('$RQ','$WS','$PO',1,'user','$OWNER',now()+interval '7 days','$LEG2');
update public.content_publish_requests set status='approved', decided_by='$OWNER', decided_at=clock_timestamp()+interval '1 second' where id='$RQ';
SQL
  q -o /dev/null -c "insert into public.publish_deliveries (id,workspace_id,request_id,destination_id,post_id,post_version,status,attempt_count,next_attempt_at,idempotency_key) values ('$DL','$WS','$RQ','$LEG2','$PO',1,'queued',0,now(),'request:$RQ')"
  rm -f "$HF"; mkfifo "$HF"
  PGAPPNAME=${RACE_APP}h q -o /dev/null <"$HF" & HPID=$!
  exec 9>"$HF"
  printf '%s\n' "begin;" "select pg_advisory_xact_lock(hashtextextended('$KEY',0));" >&9
  for _ in $(seq 400); do [ "$(q -c "select count(*) from pg_stat_activity where application_name='${RACE_APP}h' and state='idle in transaction'")" -ge 1 ] && break; sleep 0.05; done
  n=0
  for ch in $(echo "$P" | grep -o .); do
    n=$((n + 1))
    case $ch in
      c) bgs c "begin;
$(as $WORKER)
select count(*) from public.claim_social_deliveries('$WS', array['$LEG2'::uuid]);
commit;" ;;
      m) bgs m "$(as $OWNER)
select public.set_sports_automation_mode('$WS','$P2','$LEG2','off',10);" ;;
      r) bgs r "$(as $OWNER)
select public.set_sports_delivery_route('$WS','$P2','dynamic','$CH');" ;;
    esac
    wait_blocked $n
  done
  MODES=$(q -c "select string_agg(l.mode, ',' order by l.mode) from pg_locks l join pg_stat_activity a using (pid) where l.locktype='advisory' and not l.granted and a.application_name like '${RACE_APP}%'")
  [ "$MODES" = "ExclusiveLock,ExclusiveLock,ShareLock" ] || fail "FQ-5 round $RND ($P): waiter lock modes '$MODES' (expected 1 SHARED claim + 2 EXCLUSIVE setters)"
  exec 9>&-; wait "$HPID" || fail "FQ-5 round $RND: holder session failed"
  wait  # bounded by lock_timeout/statement_timeout inside every contender
  cat "$OUT"/r_c.out "$OUT"/r_m.out "$OUT"/r_r.out | grep -qiE 'deadlock|lock timeout|statement timeout' && { cat "$OUT"/r_*.out >&2; fail "FQ-5 round $RND ($P): deadlock/timeout"; }
  cpos=${P%%c*}; mpos=${P%%m*}; rpos=${P%%r*}
  if [ ${#cpos} -lt ${#mpos} ]; then
    grep -qx '1' "$OUT/r_c.out" || { cat "$OUT"/r_c.out >&2; fail "FQ-5 round $RND ($P): claim queued before the Off setter was not allowed"; }
    [ "$(sending)" = 1 ] || fail "FQ-5 round $RND ($P): allowed claim must leave exactly one sending delivery, got $(sending)"
    ALLOWED=$((ALLOWED + 1))
  else
    grep -q 'route_revalidation_failed:automation_off' "$OUT/r_c.out" || { cat "$OUT"/r_c.out >&2; fail "FQ-5 round $RND ($P): claim queued after the Off setter was not refused"; }
    [ "$(sending)" = 0 ] || fail "FQ-5 round $RND ($P): refused claim left a sending delivery"
    DENIED=$((DENIED + 1))
  fi
  [ "$(q -c "select status from public.publish_deliveries where id='$DL'")" = "$([ ${#cpos} -lt ${#mpos} ] && echo sending || echo queued)" ] || fail "FQ-5 round $RND ($P): delivery state"
  [ "$(q -c "select count(*) from public.publish_deliveries where request_id='$RQ'")" = 1 ] || fail "FQ-5 round $RND ($P): duplicate delivery"
  [ "$(q -c "select mode from contentpilot_private.sports_automation_modes where project_id='$P2'")" = off ] || fail "FQ-5 round $RND ($P): mode is not Off after the setter"
  [ "$(q -c "select count(*) from contentpilot_private.sports_delivery_routes where project_id='$P2' and route='dynamic'")" = 0 ] || fail "FQ-5 round $RND ($P): route switched although Off+outstanding was required"
  if [ ${#rpos} -lt ${#mpos} ]; then WANT='Automation must be Off'; else WANT='route_blocked_outstanding'; fi
  grep -q "$WANT" "$OUT/r_r.out" || { cat "$OUT/r_r.out" >&2; fail "FQ-5 round $RND ($P): route setter expected '$WANT'"; }
done
[ "$ALLOWED" -gt 0 ] && [ "$DENIED" -gt 0 ] && [ $((ALLOWED + DENIED)) = "$ROUNDS" ] || fail "FQ-5: allowed=$ALLOWED denied=$DENIED over $ROUNDS rounds (both orders must occur)"
q -o /dev/null -c "update public.publish_deliveries set status='cancelled', completed_at=now() where workspace_id='$WS' and status not in ('cancelled','succeeded')"
[ -z "${CP07_PG_LOG:-}" ] || ! grep -q "deadlock detected" "$CP07_PG_LOG" || fail "FQ-5: 'deadlock detected' in the server log"
echo "  ok - FQ-5: $ROUNDS rounds, claim allowed iff queued before the Off setter (allowed=$ALLOWED denied=$DENIED); route setter never succeeds; no duplicate, deadlock or timeout"
