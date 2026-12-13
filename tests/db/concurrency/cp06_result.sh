#!/usr/bin/env bash
# CP06 generation-result concurrency (real sessions, DISPOSABLE database of scripts/test-db.sh), synthetic data only:
#  1. two sessions record the SAME result at once => both succeed, exactly one first-writer, one revision, ledger settled once
#  2. two sessions record DIFFERENT responses for one batch => exactly one wins, the other is CP614, one revision
#  2b/2c/2d. a result racing a differentiation round: organic race, then BOTH lock orderings forced (round first => CP620 selection_not_ready; result first => CP617 stale_round)
#  3. a result racing the HUB switch Off => either mapped (1 revision) or discarded_hub_off (0 revisions); settled and in_flight 0 in both orders
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c6900000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-000000000c69
MGR=00000000-0000-0000-0000-000000000c6a
PV=cp05-2026-12-08
PH=40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc
FACT=f_0123456789abcdef
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
# exact refusal identity: psql VERBOSITY=verbose prints "ERROR:  <SQLSTATE>: <message>" (default psql hides the SQLSTATE); a bare grep for a code or word is NOT enough
round_refusal() { grep -qx 'ERROR:  CP620: selection_not_ready' "$1" || grep -qx 'ERROR:  CP617: stale_round' "$1"; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"
ENV="v1.k1abcd.$(printf 'S%.0s' $(seq 22)).$(printf 'I%.0s' $(seq 16)).$(printf 'T%.0s' $(seq 22)).$(printf 'A%.0s' $(seq 40))"
q -o /dev/null <<SQL
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1','facts',true) on conflict do nothing;
insert into auth.users (id,email) values ('$OWNER','c69-1@example.test'),('$MGR','c69-2@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP06 result concurrency WS','$OWNER');
insert into public.workspace_members (workspace_id,user_id,role) values ('$WS','$MGR','admin');
SQL
HUB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_hub('$WS','C69 Hub','c69-hub');
SQL
)
q -o /dev/null <<SQL
$(as $OWNER)
select public.grant_hub_member('$WS','$HUB','$MGR','manager');
select public.create_content_profile('$WS','$HUB','platform','telegram',null,null,'C69 TG',true);
select public.create_channel('$WS','$HUB','telegram','C69 TG'||n,'-100690000000'||n) from generate_series(1,6) n;
select public.store_channel_credential('$WS','$HUB',id,1,'k1abcd','$ENV') from public.social_channels where hub_id='$HUB';
select public.set_cp06_hub_enabled('$WS','$HUB',true);
select public.set_generation_budget('$WS','$HUB',20000,90);
SQL
q -o /dev/null <<SQL
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = '$HUB';
alter table public.social_channels enable trigger social_channels_enabled_guard;
update contentpilot_private.cv_budget_ledgers set max_in_flight = 6 where hub_id = '$HUB'; -- fixture only: six batches are in flight at once (default cap 4)
SQL
STORY=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story('$WS','$HUB','key-c69-story-1','event-v4',true,null,'https://example.test/a','Alpha thang Beta 2-1','Tin.','$(sha r1)');
SQL
)
q -o /dev/null <<SQL
set role contentpilot_cp06_engine;
select cp06_test.add_story_facts('$WS','$HUB','$STORY', jsonb_build_array(jsonb_build_object('fact_id','$FACT','claim_sha256','$(sha c1)',
  'claim', jsonb_build_object('subject','Alpha','predicate','match_result','object','Beta','value','2-1','unit','goals','polarity','affirmed','modality','stated'),
  'evidence', jsonb_build_array(jsonb_build_object('source_revision',1,'field','title','start',0,'end',20,'span_sha256','$(sha 'Alpha thang Beta 2-1')')))));
SQL
SEL=$(q <<SQL | tail -1
$(as $MGR)
select public.create_variant_selection('$WS','$HUB','$STORY',(select array_agg(id) from public.social_channels where hub_id='$HUB'),'$PV','$PH','qc-1','req-key-c69');
SQL
)
PLAN=$(q <<SQL | tail -1
select jsonb_agg(jsonb_build_object('channel_id',id,'compat_key',encode(sha256(convert_to('k'||name,'UTF8')),'hex'),'language','vi'))::text from public.social_channels where hub_id='$HUB';
SQL
)
N=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select public.create_generation_batches('$WS','$HUB','$SEL','$PLAN'::jsonb,'initial',1);
SQL
)
[ "$N" = "6" ] || fail "expected 6 batches, got $N"
mapfile -t B < <(q <<SQL
select id from public.cv_generation_batches where selection_id='$SEL' order by id;
SQL
)
TOK=(c0000000-0000-0000-0000-0000000000e0 c0000000-0000-0000-0000-0000000000e1 c0000000-0000-0000-0000-0000000000e2 c0000000-0000-0000-0000-0000000000e3 c0000000-0000-0000-0000-0000000000e4 c0000000-0000-0000-0000-0000000000e5)
for i in 0 1 2 3 4 5; do
  R=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select public.reserve_generation_budget('$WS','$HUB','${B[$i]}','$(sha "req$i")',1000,100,1000) ->> 'result';
SQL
)
  [ "$R" = reserved ] || fail "reserve $i: $R"
  C=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select public.claim_batch_for_send('$WS','$HUB','${B[$i]}','${TOK[$i]}'::uuid);
SQL
)
  [ "$C" = t ] || fail "claim $i: $C"
done
# one valid item for output o1 (every batch has exactly one channel); $1 = text marker so two responses can differ
res() { echo "{\"kind\":\"mapped\",\"items\":[{\"output_id\":\"o1\",\"model_id\":\"fake\",\"qc_code_version\":\"qc-1\",\"segments\":[{\"field\":\"body\",\"text\":\"Alpha thang Beta 2-1 $1\",\"break_after\":false,\"intent\":\"assert\",\"claim_ids\":[\"$FACT\"]}],\"qc\":{\"outcome\":\"qc_text_pass\",\"results\":[{\"rule_id\":\"facts\",\"result\":\"pass\"}]}}]}"; }
rec() { echo "set role contentpilot_cp06_engine; $BOUND select public.record_generation_result('$WS','$HUB','${B[$1]}','${TOK[$1]}'::uuid,1500,'$(sha "$2")','$(res "$2")'::jsonb) ->> 'replayed';"; }
revs() { q <<<"select count(*) from public.cv_variant_revisions where batch_id='${B[$1]}'"; }

echo "-- 1. same result twice at once"
for s in 0 1; do (set +e; q <<<"$(rec 0 same)" >/tmp/c69_a$s.out 2>&1; echo $? >/tmp/c69_a$s.rc) & done
wait
for s in 0 1; do [ "$(cat /tmp/c69_a$s.rc)" = 0 ] || fail "same-result session $s failed: $(cat /tmp/c69_a$s.out)"; done
[ "$(cat /tmp/c69_a0.out /tmp/c69_a1.out | grep -c '^false$')" = 1 ] && [ "$(cat /tmp/c69_a0.out /tmp/c69_a1.out | grep -c '^true$')" = 1 ] || fail "expected one writer and one replay"
[ "$(revs 0)" = 1 ] || fail "exactly one revision expected"
echo "ok - one writer, one replay, one revision"

echo "-- 2. two different responses for one batch"
for s in 0 1; do (set +e; q <<<"$(rec 1 "diff$s")" >/tmp/c69_b$s.out 2>&1; echo $? >/tmp/c69_b$s.rc) & done
wait
OK=$(cat /tmp/c69_b0.rc /tmp/c69_b1.rc | grep -c '^0$')
[ "$OK" = 1 ] || fail "exactly one response may win, got $OK"
grep -q "CP614\|response_conflict" /tmp/c69_b0.out /tmp/c69_b1.out || fail "the loser must see the conflict"
[ "$(revs 1)" = 1 ] || fail "exactly one revision expected"
echo "ok - one winner, loser conflicted, one revision"

hset() { q <<<"select contentpilot_private.cv_diff_set_hash('$SEL')"; }
round_sql() { printf '%s\n' '\set VERBOSITY verbose' 'set role contentpilot_cp06_engine;' "$BOUND" "select public.record_differentiation_round('$WS','$HUB','$SEL',$1,'$2','[]'::jsonb);"; }
rounds() { q <<<"select count(*) from public.cv_differentiation_rounds where selection_id='$SEL'"; }
H0=$(hset)
echo "-- 2b. result racing a differentiation round of the same selection (organic race: shared selection lock, no deadlock, no abort of the settlement)"
(set +e; q <<<"$(rec 3 racer)" >/tmp/c69_d0.out 2>&1; echo $? >/tmp/c69_d0.rc) &
(set +e; round_sql 1 "$H0" | q >/tmp/c69_d1.out 2>&1; echo $? >/tmp/c69_d1.rc) &
wait
[ "$(cat /tmp/c69_d0.rc)" = 0 ] || fail "the settlement must never be aborted by a racing round: $(cat /tmp/c69_d0.out)"
if [ "$(cat /tmp/c69_d1.rc)" != 0 ]; then round_refusal /tmp/c69_d1.out || fail "round may only refuse cleanly (CP620 selection_not_ready or CP617 stale_round), got: $(cat /tmp/c69_d1.out)"; fi
grep -q "deadlock\|lock timeout" /tmp/c69_d0.out /tmp/c69_d1.out && fail "no deadlock/lock timeout expected"
[ "$(revs 3)" = 1 ] || fail "the racing settlement must still persist its revision"
echo "ok - result vs round: no deadlock, settlement intact"

# Forced ordering: a helper session holds the selection lock; the FIRST session queues on it, then the SECOND (PG lock queues are FIFO); then release.
# Harness safety: private temp dir + unique application_name per run (never matches another run), exact selection-lock key in pg_locks
# (classid/objid of hashtextextended('cv_selection:<sel>',0), objsubid 1) instead of any advisory lock, every wait bounded (holder 60s, polls 15s),
# and an EXIT trap that always releases the holder, terminates only this run's sessions, reaps children and proves none are left.
ORD_PFX="c69_$$_$(date +%s)"; ORD_DIR=""
KEYQ="select ((k>>32)&4294967295)::bigint::oid as c, (k&4294967295)::bigint::oid as o from (select hashtextextended('cv_selection:$SEL',0) as k) s"
lk() { PGOPTIONS='-c statement_timeout=5000' PGCONNECT_TIMEOUT=5 q <<<"$1"; }
sel_locks() { lk "select count(*) from pg_locks l, ($KEYQ) k where l.locktype='advisory' and l.objsubid=1 and l.classid=k.c and l.objid=k.o and l.granted=$1 ${2:-}"; }
ord_sessions() { lk "select count(*) from pg_stat_activity where application_name like '$ORD_PFX%' and pid<>pg_backend_pid()"; }
ord_cleanup() {
  local rc=$? n=1 i
  [ -n "$ORD_DIR" ] || return 0
  touch "$ORD_DIR/release" 2>/dev/null || true
  lk "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '$ORD_PFX%' and pid<>pg_backend_pid()" >/dev/null 2>&1 || true
  wait 2>/dev/null || true
  for i in $(seq 50); do n=$(ord_sessions 2>/dev/null || echo "?"); [ "$n" = 0 ] && break; sleep 0.1; done
  rm -rf "$ORD_DIR"; ORD_DIR=""
  if [ "$n" != 0 ]; then echo "ASSERTION FAILED: harness cleanup left $n lingering session(s) named $ORD_PFX*" >&2; exit 1; fi
  return "$rc"
}
trap ord_cleanup EXIT
# $1 = round|result goes first, $2 = batch index of the settlement, $3 = expected round error line, $4 = tag
ordered() {
  local first=$1 b=$2 want=$3 tag=$4 hh i n D
  hh=$(hset); D=$(mktemp -d /tmp/c69_ord.XXXXXX); ORD_DIR=$D
  local HP="${ORD_PFX}_${tag}_holder"
  (set +e; PGAPPNAME=$HP q >"$D/oh.out" 2>&1 <<SQL; echo $? >"$D/oh.rc") &
select pg_advisory_lock(hashtextextended('cv_selection:$SEL',0));
\\! n=0; while [ ! -e "$D/release" ] && [ \$n -lt 600 ]; do sleep 0.1; n=\$((n+1)); done; [ -e "$D/release" ]
SQL
  # holder readiness: exactly one granted exact-selection lock held by THIS run's holder session, else fail (no fall-through)
  n=0; for i in $(seq 150); do n=$(sel_locks true "and l.pid in (select pid from pg_stat_activity where application_name='$HP')"); [ "$n" = 1 ] && break; sleep 0.1; done
  [ "$n" = 1 ] || fail "$tag: holder never took the exact selection lock (saw $n)"
  waiting() { local w; for i in $(seq 150); do w=$(sel_locks false); [ "$w" = "$1" ] && return 0; sleep 0.1; done; fail "$tag: expected $1 exact-selection lock waiters, saw $w"; }
  start_round() { (set +e; round_sql 1 "$hh" | PGAPPNAME="${ORD_PFX}_${tag}_round" q >"$D/or.out" 2>&1; echo $? >"$D/or.rc") & }
  start_result() { (set +e; PGAPPNAME="${ORD_PFX}_${tag}_result" q <<<"$(rec "$b" "$tag")" >"$D/os.out" 2>&1; echo $? >"$D/os.rc") & }
  [ -z "${C69_FORCE_FAIL:-}" ] || fail "$tag: forced harness failure (cleanup negative test)"
  if [ "$first" = round ]; then start_round; waiting 1; start_result; waiting 2; else start_result; waiting 1; start_round; waiting 2; fi
  touch "$D/release"
  wait
  [ "$(cat "$D/oh.rc")" = 0 ] || fail "$tag: lock holder helper failed (rc $(cat "$D/oh.rc")): $(cat "$D/oh.out")"
  [ "$(cat "$D/os.rc")" = 0 ] || fail "$tag: settlement aborted: $(cat "$D/os.out")"
  [ "$(cat "$D/or.rc")" != 0 ] || fail "$tag: round was expected to refuse"
  grep -qx "$want" "$D/or.out" || fail "$tag: expected '$want', got: $(cat "$D/or.out")"
  round_refusal "$D/or.out" || fail "$tag: matcher must accept the exact refusal"
  grep -q "deadlock\|lock timeout" "$D/or.out" "$D/os.out" && fail "$tag: no deadlock/lock timeout expected"
  [ "$(revs "$b")" = 1 ] || fail "$tag: the settlement must persist exactly one revision"
  [ "$(rounds)" = 0 ] || fail "$tag: a refused round must write nothing"
  [ "$(ord_sessions)" = 0 ] || fail "$tag: harness sessions still alive after the ordering"
  rm -rf "$D"; ORD_DIR=""
}
echo "-- 2c. forced order: round takes the selection lock FIRST (batch still outstanding => CP620 selection_not_ready)"
ordered round 4 'ERROR:  CP620: selection_not_ready' ord-round-first
echo "ok - round first: clean CP620, settlement intact"
echo "-- 2d. forced order: result takes the selection lock FIRST (set hash changes => CP617 stale_round)"
ordered result 5 'ERROR:  CP617: stale_round' ord-result-first
echo "ok - result first: clean CP617 stale_round, settlement intact"

echo "-- 2e. negative control: unrelated errors must NOT pass the matcher"
printf 'ERROR:  CP614: round_conflict\n' >/tmp/c69_n1; printf 'ERROR:  deadlock detected\n' >/tmp/c69_n2
printf 'ERROR:  CP620: stale_round\n' >/tmp/c69_n3; printf 'ERROR:  CP617: selection_not_ready\n' >/tmp/c69_n4; printf 'ERROR:  CP617: stale_round_x\n' >/tmp/c69_n5
for k in 1 2 3 4 5; do round_refusal /tmp/c69_n$k && fail "negative control $k wrongly accepted"; done
# a REAL unrelated refusal with the same SQLSTATE CP617 (round out of order) must be rejected too
round_sql 7 "$(hset)" | q >/tmp/c69_n6 2>&1 && fail "out-of-order round should have failed"
grep -qx 'ERROR:  CP617: Round out of order' /tmp/c69_n6 || fail "expected the real out-of-order error, got: $(cat /tmp/c69_n6)"
round_refusal /tmp/c69_n6 && fail "negative control: CP617 'Round out of order' wrongly accepted"
echo "ok - matcher rejects unrelated errors (synthetic and real)"

echo "-- 3. result racing the HUB switch Off"
(set +e; q <<<"$(rec 2 off)" >/tmp/c69_c0.out 2>&1; echo $? >/tmp/c69_c0.rc) &
(set +e; q <<SQL >/tmp/c69_c1.out 2>&1; echo $? >/tmp/c69_c1.rc) &
$(as $OWNER)
$BOUND
select public.set_cp06_hub_enabled('$WS','$HUB',false);
SQL
wait
[ "$(cat /tmp/c69_c0.rc)$(cat /tmp/c69_c1.rc)" = "00" ] || fail "race sessions failed: $(cat /tmp/c69_c0.out /tmp/c69_c1.out)"
KIND=$(q <<<"select kind from public.cv_batch_results where batch_id='${B[2]}'")
case "$KIND" in
  mapped) [ "$(revs 2)" = 1 ] || fail "mapped result must have its revision";;
  discarded_hub_off) [ "$(revs 2)" = 0 ] || fail "late Off must admit no revision";;
  *) fail "unexpected result kind '$KIND'";;
esac
[ "$(q <<<"select reserved_tokens||':'||in_flight||':'||consumed_tokens from contentpilot_private.cv_budget_ledgers where hub_id='$HUB'")" = "0:0:9000" ] || fail "all six results must be settled once (consumed 6 x 1500)"
echo "ok - Off race ($KIND): settled, no stuck reservation"
