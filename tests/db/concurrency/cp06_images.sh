#!/usr/bin/env bash
# CP06 concurrency (two real sessions, disposable database): the shared image cache.
#  1. same story + same original raced by two sessions => one asset row, both get the same id
#  2. same (asset, spec) derivative raced by two sessions => one derivative row, both get the same id (built once, shared)
#  3. the same bytes raced for two different stories => exactly one wins, the other is refused (cross-story reuse)
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c6600000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-000000000c66
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"
q -o /dev/null <<SQL
insert into auth.users (id,email) values ('$OWNER','c66-1@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP06 image concurrency WS','$OWNER');
SQL
HUB=$(q <<SQL | tail -1
set role authenticated; select set_config('request.jwt.claim.sub','$OWNER',false);
select public.create_hub('$WS','C63 Hub','c66-hub');
SQL
)
S1=$(q <<SQL | tail -1
set role authenticated; select set_config('request.jwt.claim.sub','$OWNER',false);
select public.set_cp06_hub_enabled('$WS','$HUB',true);
reset role; set role contentpilot_cp06_engine;
select s from (select cp06_test.create_canonical_story('$WS','$HUB','key-c66-story-1','event-v4',true,null,'https://example.test/1','t','s','$(sha r1)') s) x where cp06_test.pin_rights('$WS','$HUB',x.s,1) is not null;
SQL
)
S2=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select s from (select cp06_test.create_canonical_story('$WS','$HUB','key-c66-story-2','event-v4',true,null,'https://example.test/2','t','s','$(sha r2)') s) x where cp06_test.pin_rights('$WS','$HUB',x.s,1) is not null;
SQL
)
# real bytes: PNG header (800x600) + a unique seed; the DB derives sha256/MIME/size itself, so we ask it for them in the same transaction
png() { echo "\\x89504e470d0a1a0a0000000d4948445200000320000002580802000000000000$(printf '%s' "$1" | od -An -tx1 | tr -d ' \n')"; }
jpg() { echo "\\xffd8ffc0001108025803200301000002000003000000000000000000000000000000$(printf '%s' "$1" | od -An -tx1 | tr -d ' \n')"; }
img() { echo "select public.record_story_image('$WS','$HUB','$1','rss','https://img.example.test/$1.png',now(),'{}','{}',x->>'sha256','image/png',800,600,(x->>'bytes')::int,x->>'blob_ref','ipl-1.0') from (select public.store_image_blob('$WS','$HUB','original','$(png "$2")'::bytea) x) y;"; }
run() { # run <name> <sql> : engine session, sleeps inside the transaction to force overlap
  ( rc=0; q <<SQL >/tmp/c66_$1.out 2>&1 || rc=$?; echo $rc >/tmp/c66_$1.rc ) &
$BOUND
set role contentpilot_cp06_engine;
begin;
$2
select pg_sleep(1);
commit;
SQL
}
wait_all() { wait; }

echo "-- 1. same story + same original"
H=img-1
run a "$(img "$S1" "$H")"; run b "$(img "$S1" "$H")"; wait_all
[[ "$(cat /tmp/c66_a.rc)" == 0 && "$(cat /tmp/c66_b.rc)" == 0 ]] || fail "same-original race failed: $(cat /tmp/c66_a.out /tmp/c66_b.out)"
[[ "$(grep -E '^[0-9a-f-]{36}$' /tmp/c66_a.out)" == "$(grep -E '^[0-9a-f-]{36}$' /tmp/c66_b.out)" ]] || fail "sessions got different asset ids"
[[ "$(q -c "select count(*) from public.cv_image_assets where story_id='$S1'")" == 1 ]] || fail "expected one asset row"
echo "  ok - one asset row, same id for both sessions"
ASSET=$(q -c "select id from public.cv_image_assets where story_id='$S1'")

echo "-- 2. same derivative"
der() { echo "select public.record_image_derivative('$WS','$HUB','$S1','$ASSET','telegram_photo','$(sha dk)',x->>'sha256',800,600,(x->>'bytes')::int,x->>'blob_ref') from (select public.store_image_blob('$WS','$HUB','derivative','$(jpg d)'::bytea) x) y;"; }
run c "$(der)"; run d "$(der)"; wait_all
[[ "$(cat /tmp/c66_c.rc)" == 0 && "$(cat /tmp/c66_d.rc)" == 0 ]] || fail "derivative race failed: $(cat /tmp/c66_c.out /tmp/c66_d.out)"
[[ "$(grep -E '^[0-9a-f-]{36}$' /tmp/c66_c.out)" == "$(grep -E '^[0-9a-f-]{36}$' /tmp/c66_d.out)" ]] || fail "sessions got different derivative ids"
[[ "$(q -c "select count(*) from public.cv_image_derivatives where asset_id='$ASSET'")" == 1 ]] || fail "expected one derivative row"
echo "  ok - derivative built once and shared"

echo "-- 3. same bytes for two stories (S2, S3): exactly one wins"
S3=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select s from (select cp06_test.create_canonical_story('$WS','$HUB','key-c66-story-3','event-v4',true,null,'https://example.test/3','t','s','$(sha r3)') s) x where cp06_test.pin_rights('$WS','$HUB',x.s,1) is not null;
SQL
)
H2=img-shared
run e "$(img "$S2" "$H2")"; run f "$(img "$S3" "$H2")"; wait_all
RC=$(( $(cat /tmp/c66_e.rc) + $(cat /tmp/c66_f.rc) ))
[[ "$RC" != 0 ]] || fail "both stories got the same bytes"
[[ "$(q -c "select count(*) from public.cv_image_assets where story_id in ('$S2','$S3')")" == 1 ]] || fail "expected exactly one asset for the shared bytes"
grep -q 'cross_story_reuse' /tmp/c66_e.out /tmp/c66_f.out || fail "loser was not refused as cross-story reuse: $(cat /tmp/c66_e.out /tmp/c66_f.out)"
echo "  ok - one winner, loser refused (image_cross_story_reuse)"
