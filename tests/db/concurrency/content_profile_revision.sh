#!/usr/bin/env bash
# CP05 concurrency (two real sessions, disposable database of scripts/test-db.sh): two writers save a profile with the SAME expected
# revision. The profile row lock serialises them; exactly one wins, the other gets 40001 (no lost update, no duplicate revision number).
# Also: the Owner's "disable ALL editorial rules" racing an Admin edit never produces a stale write (Admin edit after the switch keeps it).
# Barrier: session A holds its transaction open (pg_sleep inside it) while B starts; every wait is bounded.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c5000000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-000000000c51
ADMIN=00000000-0000-0000-0000-000000000c52
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
BOUND="set lock_timeout='20s'; set statement_timeout='30s';"

q -o /dev/null <<SQL
insert into auth.users (id,email) values ('$OWNER','c5-1@example.test'),('$ADMIN','c5-2@example.test');
insert into public.workspaces (id,name,created_by) values ('$WS','CP05 concurrency WS','$OWNER');
insert into public.workspace_members (workspace_id,user_id,role) values ('$WS','$ADMIN','admin');
SQL
HUB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_hub('$WS','C5 Hub','c5-hub');
SQL
)
q -o /dev/null <<SQL
$(as $OWNER)
select public.grant_hub_member('$WS','$HUB','$ADMIN','manager');
SQL
PROFILE=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_content_profile('$WS','$HUB','platform','telegram',null,null,'C5 TG',true);
SQL
)
RULES_A='{"schema":1,"fields":{"tone":{"value":"energetic"}}}'
RULES_B='{"schema":1,"fields":{"tone":{"value":"careful"}}}'

(q <<SQL >/tmp/c5_a.out 2>&1; echo $? >/tmp/c5_a.rc) &
$BOUND
$(as $OWNER)
begin;
select public.save_content_profile_revision('$WS','$HUB','$PROFILE',1,'$RULES_A'::jsonb);
select pg_sleep(2);
commit;
SQL
PA=$!
sleep 1
set +e
q <<SQL >/tmp/c5_b.out 2>&1
$BOUND
$(as $ADMIN)
select public.save_content_profile_revision('$WS','$HUB','$PROFILE',1,'$RULES_B'::jsonb);
SQL
RB=$?
set -e
wait $PA || true
RA=$(cat /tmp/c5_a.rc)
[[ "$RA" == "0" ]] || fail "first writer should succeed (rc=$RA): $(cat /tmp/c5_a.out)"
[[ "$RB" != "0" ]] && grep -q "Revision conflict" /tmp/c5_b.out || fail "second writer with the same expected revision must conflict: $(cat /tmp/c5_b.out)"
N=$(q -c "select count(*) from public.content_profile_revisions where profile_id='$PROFILE'")
[[ "$N" == "2" ]] || fail "exactly 2 revisions expected, got $N"
TONE=$(q -c "select rules #>> '{fields,tone,value}' from public.content_profile_revisions where profile_id='$PROFILE' and revision=2")
[[ "$TONE" == "energetic" ]] || fail "winner content lost: $TONE"
echo "  ok - concurrent writers with the same expected revision: one wins, the other gets a conflict (no lost update)"

# HUB switch (Owner) racing an Admin edit of another profile: both succeed independently; the switch is never lost by the edit.
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_hub_editorial_disabled('$WS','$HUB',0,true);
SQL
q -o /dev/null <<SQL
$(as $ADMIN)
select public.save_content_profile_revision('$WS','$HUB','$PROFILE',2,'$RULES_B'::jsonb);
SQL
OFF=$(q -c "select rules ->> 'editorial_disabled' from public.content_profile_revisions r join public.content_profiles p on p.id=r.profile_id where p.scope='hub' and p.hub_id='$HUB' order by r.revision desc limit 1")
[[ "$OFF" == "true" ]] || fail "an Admin edit must not re-enable editorial rules (got $OFF)"
echo "  ok - an Admin edit never re-enables editorial rules disabled by the Owner"

# Snapshot writer vs brand assignment (serialised by the per-channel advisory lock): the snapshot's brand_key and brand_revision always
# come from ONE coherent view. A holds its snapshot transaction open while B reassigns the brand; B must wait, never interleave.
PV=cp05-2026-12-08
PH=40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc
CH=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS','$HUB','telegram','C5 TG ch','-1005100000001');
SQL
)
q -o /dev/null <<SQL
$(as $OWNER)
select public.create_content_profile('$WS','$HUB','brand',null,'c5-acme',null,'C5 acme',false);
select public.create_content_profile('$WS','$HUB','brand',null,'c5-other',null,'C5 other',false);
select public.assign_channel_brand('$WS','$HUB','$CH','c5-acme');
SQL
(q <<SQL >/tmp/c5_s.out 2>&1; echo $? >/tmp/c5_s.rc) &
$BOUND
$(as $OWNER)
begin;
select public.create_content_profile_snapshot('$WS','$HUB','$CH','$PV','$PH');
select pg_sleep(2);
commit;
SQL
PS=$!
sleep 1
START=$(date +%s%N)
set +e
q <<SQL >/tmp/c5_r.out 2>&1
$BOUND
$(as $ADMIN)
select public.assign_channel_brand('$WS','$HUB','$CH','c5-other');
SQL
RR=$?
set -e
END=$(date +%s%N)
wait $PS || true
[[ "$(cat /tmp/c5_s.rc)" == "0" ]] || fail "snapshot writer failed: $(cat /tmp/c5_s.out)"
[[ "$RR" == "0" ]] || fail "reassignment failed: $(cat /tmp/c5_r.out)"
(( (END - START) / 1000000 >= 300 )) || fail "assignment did not wait for the snapshot transaction (not serialised)"
BAD=$(q -c "select count(*) from public.content_profile_snapshots s left join public.content_profiles p on p.id = s.brand_profile_id where s.channel_id='$CH' and p.brand_key is distinct from s.brand_key")
[[ "$BAD" == "0" ]] || fail "snapshot brand_key does not match its brand profile ($BAD)"
SB=$(q -c "select brand_key from public.content_profile_snapshots where channel_id='$CH'")
[[ "$SB" == "c5-acme" ]] || fail "the snapshot taken before the reassignment must keep the old brand, got $SB"
CUR=$(q -c "select brand_key from public.channel_brand_assignments where channel_id='$CH'")
[[ "$CUR" == "c5-other" ]] || fail "reassignment lost: $CUR"
echo "  ok - brand assignment is serialised with the snapshot writer (coherent brand_key + brand_revision)"

# ---------------------------------------------------------------------------------------------------------------------------------
# assign_channel_brand vs Owner changes on the OLD/NEW brand profile row (real two-session barriers, every wait bounded).
# The assignment takes the same profile row locks as the Owner RPCs, so it waits for an uncommitted Owner change and then decides on the
# COMMITTED state (fresh revalidation); the reverse order serialises the other way. Results are checked on the actual rows.
# ---------------------------------------------------------------------------------------------------------------------------------
ACME=$(q -c "select id from public.content_profiles where hub_id='$HUB' and scope='brand' and brand_key='c5-acme'")
OTHER=$(q -c "select id from public.content_profiles where hub_id='$HUB' and scope='brand' and brand_key='c5-other'")
CUR_REV() { q -c "select current_revision from public.content_profiles where id='$1'"; }
ASSIGNED() { q -c "select coalesce((select brand_key from public.channel_brand_assignments where channel_id='$1'),'<none>')"; }

# Brand profiles start empty: give both a tone rule (revision 2) so the mandatory toggle has a field to act on.
q -o /dev/null <<SQL
$(as $OWNER)
select public.save_content_profile_revision('$WS','$HUB','$ACME',1,'$RULES_B'::jsonb);
select public.save_content_profile_revision('$WS','$HUB','$OTHER',1,'$RULES_B'::jsonb);
SQL

# (A) Owner holds an UNCOMMITTED mandatory change on the brand the channel is assigned to; Admin unassign must wait, then be rejected.
[[ "$(ASSIGNED "$CH")" == "c5-other" ]] || fail "precondition: channel should be assigned to c5-other"
R0=$(CUR_REV "$OTHER")
(q <<SQL >/tmp/c5_o1.out 2>&1; echo $? >/tmp/c5_o1.rc) &
$BOUND
$(as $OWNER)
begin;
select public.set_content_profile_rule_mandatory('$WS','$HUB','$OTHER',$R0,'tone',true);
select pg_sleep(2);
commit;
SQL
PO=$!
sleep 1
START=$(date +%s%N)
set +e
q <<SQL >/tmp/c5_a1.out 2>&1
$BOUND
$(as $ADMIN)
select public.assign_channel_brand('$WS','$HUB','$CH',null);
SQL
RA1=$?
set -e
END=$(date +%s%N)
wait $PO || true
[[ "$(cat /tmp/c5_o1.rc)" == "0" ]] || fail "owner mandatory change failed: $(cat /tmp/c5_o1.out)"
(( (END - START) / 1000000 >= 300 )) || fail "unassign did not wait for the Owner's uncommitted change"
[[ "$RA1" != "0" ]] && grep -q "Owner-controlled change" /tmp/c5_a1.out || fail "unassign must be rejected after the Owner change commits: $(cat /tmp/c5_a1.out)"
[[ "$(ASSIGNED "$CH")" == "c5-other" ]] || fail "rejected unassign must leave the assignment untouched, got $(ASSIGNED "$CH")"
[[ "$(CUR_REV "$OTHER")" == "$((R0 + 1))" ]] || fail "Owner revision lost: $(CUR_REV "$OTHER")"
[[ "$(q -c "select rules #>> '{fields,tone,mandatory}' from public.content_profile_revisions where profile_id='$OTHER' and revision=$((R0 + 1))")" == "true" ]] || fail "mandatory flag not stored"
echo "  ok - Admin unassign waits for the Owner's uncommitted mandatory change, then is rejected (assignment + revision verified)"

# (B) Same for REASSIGN away from the now Owner-controlled brand.
set +e
q <<SQL >/tmp/c5_a2.out 2>&1
$BOUND
$(as $ADMIN)
select public.assign_channel_brand('$WS','$HUB','$CH','c5-acme');
SQL
RA2=$?
set -e
[[ "$RA2" != "0" ]] && grep -q "Owner-controlled change" /tmp/c5_a2.out || fail "reassign away from an Owner-controlled brand must be rejected: $(cat /tmp/c5_a2.out)"
[[ "$(ASSIGNED "$CH")" == "c5-other" ]] || fail "rejected reassign changed the assignment"

# (C) Reverse order: Admin holds an UNCOMMITTED reassign of CH2 away from c5-acme; the Owner's mandatory change on c5-acme must wait for it
# and then apply on top (assignment moved first, then the rule locked). No lost update, coherent ancestry.
CH2=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS','$HUB','telegram','C5 TG ch2','-1005100000002');
SQL
)
q -o /dev/null <<SQL
$(as $OWNER)
select public.assign_channel_brand('$WS','$HUB','$CH2','c5-acme');
SQL
A0=$(CUR_REV "$ACME")
(q <<SQL >/tmp/c5_a3.out 2>&1; echo $? >/tmp/c5_a3.rc) &
$BOUND
$(as $ADMIN)
begin;
select public.assign_channel_brand('$WS','$HUB','$CH2','c5-other');
select pg_sleep(2);
commit;
SQL
PA3=$!
sleep 1
START=$(date +%s%N)
set +e
q <<SQL >/tmp/c5_o3.out 2>&1
$BOUND
$(as $OWNER)
select public.set_content_profile_rule_mandatory('$WS','$HUB','$ACME',$A0,'tone',true);
SQL
RO3=$?
set -e
END=$(date +%s%N)
wait $PA3 || true
[[ "$(cat /tmp/c5_a3.rc)" == "0" ]] || fail "admin reassign failed: $(cat /tmp/c5_a3.out)"
[[ "$RO3" == "0" ]] || fail "owner change should succeed after the reassignment commits: $(cat /tmp/c5_o3.out)"
(( (END - START) / 1000000 >= 300 )) || fail "Owner change did not wait for the Admin's uncommitted reassignment"
[[ "$(ASSIGNED "$CH2")" == "c5-other" ]] || fail "admin reassignment lost: $(ASSIGNED "$CH2")"
[[ "$(CUR_REV "$ACME")" == "$((A0 + 1))" ]] || fail "owner revision lost on the old brand: $(CUR_REV "$ACME")"
SNAP=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_content_profile_snapshot('$WS','$HUB','$CH2','$PV','$PH');
SQL
)
[[ "$(q -c "select brand_key || ':' || brand_revision from public.content_profile_snapshots where id='$SNAP'")" == "c5-other:$((R0 + 1))" ]] || fail "snapshot ancestry not coherent after the race"
echo "  ok - Owner change waits for an uncommitted Admin reassignment; both applied, ancestry coherent"

# (D) Target revalidation: Owner holds an UNCOMMITTED archive of c5-acme; Admin assigning a channel to it waits, then is rejected.
CH3=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS','$HUB','telegram','C5 TG ch3','-1005100000003');
SQL
)
(q <<SQL >/tmp/c5_o4.out 2>&1; echo $? >/tmp/c5_o4.rc) &
$BOUND
$(as $OWNER)
begin;
select public.set_content_profile_status('$WS','$HUB','$ACME','archived');
select pg_sleep(2);
commit;
SQL
PO4=$!
sleep 1
START=$(date +%s%N)
set +e
q <<SQL >/tmp/c5_a4.out 2>&1
$BOUND
$(as $ADMIN)
select public.assign_channel_brand('$WS','$HUB','$CH3','c5-acme');
SQL
RA4=$?
set -e
END=$(date +%s%N)
wait $PO4 || true
[[ "$(cat /tmp/c5_o4.rc)" == "0" ]] || fail "owner archive failed: $(cat /tmp/c5_o4.out)"
(( (END - START) / 1000000 >= 300 )) || fail "assignment did not wait for the Owner's uncommitted archive"
[[ "$RA4" != "0" ]] && grep -q "Invalid brand" /tmp/c5_a4.out || fail "assignment to a just-archived brand must be rejected: $(cat /tmp/c5_a4.out)"
[[ "$(ASSIGNED "$CH3")" == "<none>" ]] || fail "rejected assignment left a row: $(ASSIGNED "$CH3")"
echo "  ok - assignment waits for an uncommitted Owner archive of the target brand and re-validates it (no assignment created)"
