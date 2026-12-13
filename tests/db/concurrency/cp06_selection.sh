#!/usr/bin/env bash
# CP06 concurrency (two real sessions, disposable database of scripts/test-db.sh) for create_variant_selection:
#  1. same request key raced by two sessions => one selection row, both get the same id (story lock + unique key)
#  2. overlapping channel sets in OPPOSITE input order (different keys) => both complete, no 40P01, same snapshot per shared channel (T-LOCK)
#  3. the Owner's Off switch racing an open selection transaction => the switch waits for it (FOR SHARE vs upsert), afterwards new work is refused
# Barrier: session A keeps its transaction open (pg_sleep) while B starts; every wait is bounded by lock_timeout/statement_timeout.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c6200000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-000000000c62
MGR=00000000-0000-0000-0000-000000000c63
PV=cp05-2026-12-08
PH=40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"
q -o /dev/null <<SQL
insert into auth.users (id,email) values ('$OWNER','c62-1@example.test'),('$MGR','c62-2@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP06 selection concurrency WS','$OWNER');
insert into public.workspace_members (workspace_id,user_id,role) values ('$WS','$MGR','admin');
SQL
HUB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_hub('$WS','C62 Hub','c62-hub');
SQL
)
CH1=$(q <<SQL | tail -1
$(as $OWNER)
select public.grant_hub_member('$WS','$HUB','$MGR','manager');
select public.create_content_profile('$WS','$HUB','platform','telegram',null,null,'C62 TG',true);
select public.create_channel('$WS','$HUB','telegram','C62 TG1','-1006200000001');
SQL
)
CH2=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS','$HUB','telegram','C62 TG2','-1006200000002');
SQL
)
SPAN=$(sha 'Alpha thang Beta 2-1')
STORY=$(q <<SQL | tail -1
$(as $OWNER)
select public.set_cp06_hub_enabled('$WS','$HUB',true);
reset role; set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story('$WS','$HUB','key-c62-story-1','event-v4',true,null,'https://example.test/a','Alpha thang Beta 2-1','Theo bao X, Alpha thang Beta 2-1 hom nay.','$(sha r1)');
SQL
)
q -o /dev/null <<SQL
set role contentpilot_cp06_engine;
select cp06_test.add_story_facts('$WS','$HUB','$STORY', jsonb_build_array(jsonb_build_object('fact_id','f_0123456789abcdef','claim_sha256','$(sha c1)',
  'claim', jsonb_build_object('subject','Alpha','predicate','match_result','object','Beta','value','2-1','unit','goals','polarity','affirmed','modality','stated'),
  'evidence', jsonb_build_array(jsonb_build_object('source_revision',1,'field','title','start',0,'end',20,'span_sha256','$SPAN')))));
SQL
sel() { # sel <key> <channel-array-literal> : call as the manager
  echo "select public.create_variant_selection('$WS','$HUB','$STORY',$2,'$PV','$PH','qc-1','$1');"
}

echo "-- 1. same request key, two sessions"
(q <<SQL >/tmp/c62_a.out 2>&1; echo $? >/tmp/c62_a.rc) &
$BOUND
$(as $MGR)
begin;
$(sel req-key-conc-1 "array['$CH1','$CH2']::uuid[]")
select pg_sleep(2);
commit;
SQL
PA=$!
sleep 1
set +e
q <<SQL >/tmp/c62_b.out 2>&1
$BOUND
$(as $MGR)
$(sel req-key-conc-1 "array['$CH2','$CH1']::uuid[]")
SQL
RB=$?
set -e
wait $PA || true
[[ "$(cat /tmp/c62_a.rc)" == 0 && $RB == 0 ]] || fail "same-key race: a session failed: $(cat /tmp/c62_a.out /tmp/c62_b.out)"
IDA=$(grep -E '^[0-9a-f-]{36}$' /tmp/c62_a.out | tail -1); IDB=$(grep -E '^[0-9a-f-]{36}$' /tmp/c62_b.out | tail -1)
[[ -n "$IDA" && "$IDA" == "$IDB" ]] || fail "same-key race returned different selections ($IDA vs $IDB)"
[[ "$(q -c "select count(*) from public.cv_selections where request_key='req-key-conc-1'")" == 1 ]] || fail "same-key race created more than one selection"
echo "ok - same key raced by two sessions: one selection, same id"

echo "-- 2. opposite channel order, different keys (T-LOCK)"
(q <<SQL >/tmp/c62_a.out 2>&1; echo $? >/tmp/c62_a.rc) &
$BOUND
$(as $MGR)
begin;
$(sel req-key-conc-2 "array['$CH1','$CH2']::uuid[]")
select pg_sleep(2);
commit;
SQL
PA=$!
sleep 1
set +e
q <<SQL >/tmp/c62_b.out 2>&1
$BOUND
$(as $MGR)
$(sel req-key-conc-3 "array['$CH2','$CH1']::uuid[]")
SQL
RB=$?
set -e
wait $PA || true
grep -q 40P01 /tmp/c62_a.out /tmp/c62_b.out && fail "deadlock between opposite-order selections"
[[ "$(cat /tmp/c62_a.rc)" == 0 && $RB == 0 ]] || fail "opposite-order race: a session failed: $(cat /tmp/c62_a.out /tmp/c62_b.out)"
[[ "$(q -c "select count(distinct snapshot_id) from public.cv_selection_channels where selection_id in (select id from public.cv_selections where request_key in ('req-key-conc-2','req-key-conc-3'))")" == 2 ]] \
  || fail "shared channels did not reuse the same snapshot across the two selections"
echo "ok - opposite-order selections: no deadlock, shared snapshots reused"

echo "-- 3. Off switch vs an open selection"
START=$(date +%s)
(q <<SQL >/tmp/c62_a.out 2>&1; echo $? >/tmp/c62_a.rc) &
$BOUND
$(as $MGR)
begin;
$(sel req-key-conc-4 "array['$CH1']::uuid[]")
select pg_sleep(3);
commit;
SQL
PA=$!
sleep 1
q <<SQL >/tmp/c62_b.out 2>&1
$BOUND
$(as $OWNER)
select public.set_cp06_hub_enabled('$WS','$HUB',false);
SQL
ELAPSED=$(( $(date +%s) - START ))
wait $PA || true
[[ "$(cat /tmp/c62_a.rc)" == 0 ]] || fail "selection racing the Off switch failed: $(cat /tmp/c62_a.out)"
(( ELAPSED >= 3 )) || fail "Off switch did not wait for the open selection transaction (${ELAPSED}s)"
[[ "$(q -c "select count(*) from public.cv_selections where request_key='req-key-conc-4'")" == 1 ]] || fail "selection committed before Off must exist"
set +e
q <<SQL >/tmp/c62_c.out 2>&1
$(as $MGR)
$(sel req-key-conc-5 "array['$CH1']::uuid[]")
SQL
set -e
grep -q "feature_disabled" /tmp/c62_c.out || fail "new selection after Off must be refused: $(cat /tmp/c62_c.out)"
echo "ok - Off switch serialises behind the open selection; new work refused afterwards"
