#!/usr/bin/env bash
# CP06 budget concurrency (real sessions, DISPOSABLE database of scripts/test-db.sh), synthetic data only:
#  1. three sessions reserve three batches of one ledger at once (limit fits exactly two) => exactly 2 reserved, 1 budget_exhausted,
#     ledger reserved = 2 x amount, never above the limit (atomic reservation under the budget lock)
#  2. two sessions claim the same reserved batch => exactly one CAS winner
#  3. a reserve racing set_generation_budget lowering the limit => either order keeps consumed + reserved <= limit
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c6300000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-000000000c64
MGR=00000000-0000-0000-0000-000000000c65
PV=cp05-2026-12-08
PH=40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"
ENV="v1.k1abcd.$(printf 'S%.0s' $(seq 22)).$(printf 'I%.0s' $(seq 16)).$(printf 'T%.0s' $(seq 22)).$(printf 'A%.0s' $(seq 40))"
q -o /dev/null <<SQL
insert into auth.users (id,email) values ('$OWNER','c64-1@example.test'),('$MGR','c64-2@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP06 budget concurrency WS','$OWNER');
insert into public.workspace_members (workspace_id,user_id,role) values ('$WS','$MGR','admin');
SQL
HUB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_hub('$WS','C63 Hub','c63-hub');
SQL
)
q -o /dev/null <<SQL
$(as $OWNER)
select public.grant_hub_member('$WS','$HUB','$MGR','manager');
select public.create_content_profile('$WS','$HUB','platform','telegram',null,null,'C63 TG',true);
select public.create_channel('$WS','$HUB','telegram','C63 TG'||n,'-100630000000'||n) from generate_series(1,3) n;
select public.store_channel_credential('$WS','$HUB',id,1,'k1abcd','$ENV') from public.social_channels where hub_id='$HUB';
select public.set_cp06_hub_enabled('$WS','$HUB',true);
select public.set_generation_budget('$WS','$HUB',5000,90);
SQL
q -o /dev/null <<SQL
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where hub_id = '$HUB';
alter table public.social_channels enable trigger social_channels_enabled_guard;
SQL
STORY=$(q <<SQL | tail -1
set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story('$WS','$HUB','key-c63-story-1','event-v4',true,null,'https://example.test/a','Alpha thang Beta 2-1','Tin.','$(sha r1)');
SQL
)
q -o /dev/null <<SQL
set role contentpilot_cp06_engine;
select cp06_test.add_story_facts('$WS','$HUB','$STORY', jsonb_build_array(jsonb_build_object('fact_id','f_0123456789abcdef','claim_sha256','$(sha c1)',
  'claim', jsonb_build_object('subject','Alpha','predicate','match_result','object','Beta','value','2-1','unit','goals','polarity','affirmed','modality','stated'),
  'evidence', jsonb_build_array(jsonb_build_object('source_revision',1,'field','title','start',0,'end',20,'span_sha256','$(sha 'Alpha thang Beta 2-1')')))));
SQL
SEL=$(q <<SQL | tail -1
$(as $MGR)
select public.create_variant_selection('$WS','$HUB','$STORY',(select array_agg(id) from public.social_channels where hub_id='$HUB'),'$PV','$PH','qc-1','req-key-c63');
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
[ "$N" = "3" ] || fail "expected 3 batches, got $N"
mapfile -t B < <(q <<SQL
select id from public.cv_generation_batches where selection_id='$SEL' order by id;
SQL
)
rsv() { echo "set role contentpilot_cp06_engine; $BOUND select public.reserve_generation_budget('$WS','$HUB','$1','$(sha "req$1")',1000,100,1000) ->> 'result';"; }

echo "-- 1. three reservations race for a ledger that fits two"
for i in 0 1 2; do (set +e; q <<<"$(rsv "${B[$i]}")" >/tmp/c63_r$i.out 2>&1; echo $? >/tmp/c63_r$i.rc) & done
wait
RES=$(cat /tmp/c63_r0.out /tmp/c63_r1.out /tmp/c63_r2.out | sort | uniq -c | tr -s ' ' | tr '\n' ';')
for i in 0 1 2; do [ "$(cat /tmp/c63_r$i.rc)" = 0 ] || fail "reserve session $i failed: $(cat /tmp/c63_r$i.out)"; done
[ "$(cat /tmp/c63_r*.out | grep -c '^reserved$')" = 2 ] && [ "$(cat /tmp/c63_r*.out | grep -c '^budget_exhausted$')" = 1 ] || fail "expected 2 reserved + 1 budget_exhausted, got $RES"
[ "$(q <<<"select reserved_tokens||':'||in_flight from contentpilot_private.cv_budget_ledgers where hub_id='$HUB'")" = "4200:2" ] || fail "ledger must hold exactly two reservations"
echo "ok - atomic reservation: 2 reserved, 1 budget_exhausted, ledger 4200 <= limit 5000"

echo "-- 2. two claimers, one reserved batch"
RB=$(q <<SQL | tail -1
select batch_id from public.cv_batch_state where workspace_id='$WS' and hub_id='$HUB' and status='reserved' order by batch_id limit 1;
SQL
)
clm() { echo "set role contentpilot_cp06_engine; $BOUND select public.claim_batch_for_send('$WS','$HUB','$RB','$1'::uuid);"; }
(set +e; q <<<"$(clm c0000000-0000-0000-0000-00000000000a)" >/tmp/c63_c0.out 2>&1; echo $? >/tmp/c63_c0.rc) &
(set +e; q <<<"$(clm c0000000-0000-0000-0000-00000000000b)" >/tmp/c63_c1.out 2>&1; echo $? >/tmp/c63_c1.rc) &
wait
[ "$(cat /tmp/c63_c0.rc)$(cat /tmp/c63_c1.rc)" = "00" ] || fail "claim sessions failed: $(cat /tmp/c63_c0.out /tmp/c63_c1.out)"
[ "$(cat /tmp/c63_c0.out /tmp/c63_c1.out | grep -c '^t$')" = 1 ] && [ "$(cat /tmp/c63_c0.out /tmp/c63_c1.out | grep -c '^f$')" = 1 ] || fail "exactly one CAS winner expected"
echo "ok - exactly one claim winner"

echo "-- 3. reserve vs lowering the limit"
PB=$(q <<SQL | tail -1
select batch_id from public.cv_batch_state where workspace_id='$WS' and hub_id='$HUB' and status='planned' order by batch_id limit 1;
SQL
)
(set +e; q <<<"$(rsv "$PB")" >/tmp/c63_x.out 2>&1; echo $? >/tmp/c63_x.rc) &
(set +e; q <<SQL >/tmp/c63_y.out 2>&1; echo $? >/tmp/c63_y.rc) &
$(as $OWNER)
$BOUND
select public.set_generation_budget('$WS','$HUB',4300,90);
SQL
wait
[ "$(cat /tmp/c63_x.rc)" = 0 ] || fail "reserve session failed: $(cat /tmp/c63_x.out)"
# the limit change either fails (CP613, usage above 4300) or lands first; in every order consumed + reserved <= limit
[ "$(q <<<"select (consumed_tokens + reserved_tokens <= limit_tokens)::text from contentpilot_private.cv_budget_ledgers where hub_id='$HUB'")" = true ] || fail "ledger exceeded its limit"
echo "ok - consumed + reserved <= limit after the race"
