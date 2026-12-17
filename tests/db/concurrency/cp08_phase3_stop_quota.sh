#!/usr/bin/env bash
# CP08 phase 3 quota concurrency: REAL parallel psql sessions on the DISPOSABLE database of scripts/test-db.sh (fixture of 99u/99v, ns c7a). No provider, no send, no network.
#  Q1. shared quota: ATTEMPTS sessions reserve distinct attempts of one delivery at once against FN12 daily_quota = CAP:
#      exactly CAP `reserved`, the rest `quota_exhausted`, every scope (channel/hub/platform/project-day) used = CAP (never over the cap, no partial scope), no deadlock/hidden error
#  Q2. the same attempt raced by several sessions: exactly one `reserved`, the others `already_reserved`, one unit charged
#  Q3. two DISTINCT deliveries on two channels of one HUB/platform race at once; every cap row set explicitly, HUB cap binding: exact 4+ scope accounting, no error/deadlock, no partial write
# Only what this script created is removed (also on failure).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
CAP=3
ATTEMPTS=8
TMP=$(mktemp -d)
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
HUB=$(q -c "select id from public.hubs where workspace_id='$WS' and name='C07 Hub'")
PROJ=$(q -c "select project_id from public.hubs where id='$HUB'")
CH=$(q -c "select (array_agg(id order by name))[1] from public.social_channels where hub_id='$HUB'")
VAR1=$(q -c "select id from public.cv_variants where channel_id='$CH'")
STORY=$(q -c "select story_id from public.cv_variants where id='$VAR1'")
SNAP1=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR1' and revision=1")
ASSET=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR1' and revision=1")
[ -n "$HUB$PROJ$CH$VAR1$ASSET" ] || fail "99u/99v fixture not found"
DL2=$(cat /proc/sys/kernel/random/uuid)
CH2=$(q -c "select (array_agg(id order by name))[2] from public.social_channels where hub_id='$HUB'")
VAR2=$(q -c "select id from public.cv_variants where channel_id='$CH2'")
SNAP2=$(q -c "select snapshot_id from public.cv_variant_revisions where variant_id='$VAR2' and revision=1")
ASSET2=$(q -c "select asset_id from public.cv_variant_asset_bindings where variant_id='$VAR2' and revision=1")
[ -n "$CH2$VAR2$SNAP2$ASSET2" ] || fail "second channel fixture not found"
DL=$(cat /proc/sys/kernel/random/uuid) # own queued delivery (earlier concurrency scripts wipe the fixture ones); removed on exit
HAD_MODE=$(q -c "select count(*) from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_ROUTE=$(q -c "select count(*) from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')")
HAD_CFG=$(q -c "select count(*) from public.cp08_channel_automation where channel_id='$CH'")
HAD_CFG2=$(q -c "select count(*) from public.cp08_channel_automation where channel_id='$CH2'")
LOG0=0; [ -n "${CP07_PG_LOG:-}" ] && LOG0=$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)
wipe() { q <<SQL
set session_replication_role = replica;
delete from contentpilot_private.cp08_quota_events where workspace_id='$WS' and delivery_id in ('$DL','$DL2');
delete from contentpilot_private.cp08_quota_ledger where workspace_id='$WS';
SQL
}
cleanup() {
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  wipe >/dev/null 2>&1 || true
  q -c "set session_replication_role = replica; delete from public.pq_delivery_attempts where delivery_id in ('$DL','$DL2'); delete from public.pq_deliveries where id in ('$DL','$DL2'); delete from contentpilot_private.cp08_quota_caps where workspace_id='$WS' and hub_id='$HUB'" >/dev/null 2>&1 || true
  [ "$HAD_MODE" = 0 ] && q -c "delete from contentpilot_private.sports_automation_modes where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  [ "$HAD_CFG" = 0 ] && q -c "set session_replication_role = replica; delete from public.cp08_channel_automation where channel_id='$CH'" >/dev/null 2>&1 || true
  [ "$HAD_CFG2" = 0 ] && q -c "set session_replication_role = replica; delete from public.cp08_channel_automation where channel_id='$CH2'" >/dev/null 2>&1 || true
  [ "$HAD_ROUTE" = 0 ] && q -c "set session_replication_role = replica; delete from contentpilot_private.sports_delivery_routes where (workspace_id,project_id)=('$WS','$PROJ')" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT
wipe
q -c "set session_replication_role = replica; delete from public.pq_deliveries where workspace_id='$WS'"
q <<SQL
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
values ('$DL','$WS','$HUB','$STORY','$CH','telegram','$VAR1',0,1,'$SNAP1','$ASSET','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$DL';
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
values ('$DL2','$WS','$HUB','$STORY','$CH2','telegram','$VAR2',0,1,'$SNAP2','$ASSET2','telegram_photo',1, encode(sha256(convert_to('$WS|$HUB|$STORY|$CH2|0','UTF8')),'hex'));
update public.pq_deliveries set state='queued' where id='$DL2';
set session_replication_role = replica; -- fixture rows for the (deferred) event -> attempt foreign key; phase 4's begin_send is what creates attempts for real
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) select '$WS','$HUB','$DL', n, '$VAR1', 1 from unnest(array[1,2,3,4,5,6,7,8,77]) n;
insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) select '$WS','$HUB','$DL2', n, '$VAR2', 1 from unnest(array[1,2,3]) n;
SQL

# fixture: dynamic route, FN12 mode row with daily_quota CAP, participating channel with a larger quota (so the FN12 cap is the binding one)
q <<SQL
select set_config('request.jwt.claim.sub','$OWNER',false) \g /dev/null
set role authenticated;
select public.set_pq_hub_enabled('$WS','$HUB',true) \g /dev/null
select public.set_sports_delivery_route('$WS','$PROJ','dynamic','$CH') \g /dev/null
select public.cp08_set_channel_automation('$CH', null, '{"participates":true,"configured_mode":"semi","daily_quota":50}') \g /dev/null
select public.cp08_set_channel_automation('$CH2', null, '{"participates":true,"configured_mode":"semi","daily_quota":50}') \g /dev/null
SQL
q <<SQL
insert into contentpilot_private.sports_automation_modes (workspace_id, project_id, destination_id, mode, daily_quota)
  select '$WS','$PROJ', r.destination_id, 'off', $CAP from contentpilot_private.sports_delivery_routes r where (r.workspace_id,r.project_id)=('$WS','$PROJ')
  on conflict (workspace_id, project_id) do update set daily_quota = $CAP;
update public.cp08_channel_automation set participates = true, daily_quota = 50, version = version + 1 where channel_id in ('$CH','$CH2');
-- explicit HUB/platform caps (absent = deny); large so FN12 is binding in Q1/Q2
insert into contentpilot_private.cp08_quota_caps (workspace_id, hub_id, scope_kind, platform, daily_cap) values ('$WS','$HUB','hub',null,50), ('$WS','$HUB','platform','telegram',50)
  on conflict (workspace_id, hub_id, scope_kind, coalesce(platform, '')) do update set daily_cap = 50;
SQL
reserve() { local dl=${3:-$DL}; PGAPPNAME=c8q psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 -c "set lock_timeout='20s'" -c "set statement_timeout='30s'" -c "select coalesce(x->>'result', x->>'code') from (select contentpilot_private.cp08_quota_reserve('$dl', $1) x) s" >"$TMP/r$2" 2>"$TMP/e$2" || echo ERR >"$TMP/r$2"; }

# Q1
for i in $(seq 1 $ATTEMPTS); do reserve "$i" "$i" & done
wait
cat "$TMP"/r* | sort | uniq -c | tr -s ' ' | tr '\n' ';' >"$TMP/sum"
RES=$(cat "$TMP"/r* | grep -c '^reserved$' || true)
EXH=$(cat "$TMP"/r* | grep -c '^quota_exhausted$' || true)
[ "$RES" = "$CAP" ] && [ "$EXH" = "$((ATTEMPTS - CAP))" ] || fail "Q1 expected $CAP reserved + $((ATTEMPTS - CAP)) quota_exhausted, got: $(cat "$TMP/sum") $(cat "$TMP"/e* | head -3)"
BAD=$(q -c "select count(*) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and (used <> $CAP or reserved <> 0)")
N=$(q -c "select count(*) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS'")
[ "$N" = 4 ] && [ "$BAD" = 0 ] || fail "Q1 ledger: $N scopes, $BAD not used=$CAP (partial scope or over cap)"
EV=$(q -c "select count(*) from contentpilot_private.cp08_quota_events where delivery_id='$DL' and kind='reserved'")
[ "$EV" = "$((CAP * 4))" ] || fail "Q1 expected $((CAP * 4)) reserved events (4 scopes x $CAP), got $EV (rolled-back attempt left events)"
echo "ok - Q1 $ATTEMPTS parallel attempts on a shared FN12 quota of $CAP: exactly $CAP reserved, $((ATTEMPTS - CAP)) quota_exhausted, all 4 scopes used=$CAP, no partial scope"

# Q2 (fresh day state)
wipe; rm -f "$TMP"/r* "$TMP"/e*
for i in 1 2 3 4 5; do reserve 77 "$i" & done
wait
RES=$(cat "$TMP"/r* | grep -c '^reserved$' || true); ALR=$(cat "$TMP"/r* | grep -c '^already_reserved$' || true)
[ "$RES" = 1 ] && [ "$ALR" = 4 ] || fail "Q2 expected 1 reserved + 4 already_reserved, got: $(cat "$TMP"/r* | sort | uniq -c | tr -s ' ' | tr '\n' ';') $(cat "$TMP"/e* | head -3)"
BAD=$(q -c "select count(*) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and (used <> 1 or reserved <> 0)")
[ "$BAD" = 0 ] || fail "Q2 the raced attempt charged more than one unit"
echo "ok - Q2 one attempt raced 5x: exactly 1 reserved + 4 already_reserved, one unit charged"

# Q3: two channels (two distinct deliveries) of one HUB/platform; FN12 = 5, HUB cap = 4 (binding), platform cap 50, channel quotas 50
wipe; rm -f "$TMP"/r* "$TMP"/e*
q -c "update contentpilot_private.sports_automation_modes set daily_quota = 5 where (workspace_id,project_id)=('$WS','$PROJ'); update contentpilot_private.cp08_quota_caps set daily_cap = 4 where workspace_id='$WS' and hub_id='$HUB' and scope_kind='hub'"
for i in 1 2 3; do reserve "$i" "a$i" "$DL" & reserve "$i" "b$i" "$DL2" & done
wait
RES=$(cat "$TMP"/r* | grep -c '^reserved$' || true); EXH=$(cat "$TMP"/r* | grep -c '^quota_exhausted$' || true)
[ "$RES" = 4 ] && [ "$EXH" = 2 ] || fail "Q3 expected 4 reserved + 2 quota_exhausted, got: $(cat "$TMP"/r* | sort | uniq -c | tr -s ' ' | tr '\n' ';') $(cat "$TMP"/e* | head -3)"
ROWS=$(q -c "select string_agg(scope_kind || '=' || used || '/' || reserved, ',' order by scope_kind, scope_ref) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind <> 'channel'")
CHU=$(q -c "select coalesce(sum(used),0) || '/' || count(*) from contentpilot_private.cp08_quota_ledger where workspace_id='$WS' and scope_kind = 'channel'")
[ "$ROWS" = "fn12_project_day=4/0,hub=4/0,platform=4/0" ] && [ "$CHU" = "4/2" ] || fail "Q3 scope accounting: $ROWS channels(used/rows)=$CHU"
EV=$(q -c "select count(*) from contentpilot_private.cp08_quota_events where kind='reserved' and workspace_id='$WS'")
[ "$EV" = 16 ] || fail "Q3 expected 16 events (4 reservations x 4 scopes), got $EV"
echo "ok - Q3 two deliveries/two channels of one HUB: 4 reserved + 2 exhausted, HUB/platform/project-day used=4, channels sum 4, 16 events, no partial write"

if [ -n "${CP07_PG_LOG:-}" ]; then
  [ "$(grep -c "deadlock detected" "$CP07_PG_LOG" || true)" = "$LOG0" ] || fail "deadlock detected in the server log"
  echo "ok - no deadlock in the server log"
fi
echo "CP08 phase 3 quota concurrency passed"
