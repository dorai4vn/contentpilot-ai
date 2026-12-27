#!/usr/bin/env bash
# Multi-channel P4c concurrency: enabling a Facebook channel and revoking the workspace's App Review flag never both commit.
# Two real sessions, both orders; the second session must WAIT on the fbreview:<ws> advisory lock, then see the first one's result.
# Runs against the disposable database of scripts/test-db.sh after tests/db/99zm_mc_p1_multi_channel.sql (workspace mc1, dynamic route,
# Facebook App Review flag set). Uses its own new Facebook channel so earlier fixtures are not changed.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=3c100000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-00000003c101
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
# wait until a session is blocked on an advisory lock (proves the second call really waited), max ~10 s
wait_blocked() {
  for _ in $(seq 1 100); do
    [[ "$(q -c "select count(*) from pg_stat_activity where wait_event_type = 'Lock' and wait_event = 'advisory' and datname = current_database()")" -ge 1 ]] && return 0
    sleep 0.1
  done
  fail "$1: the second session never waited on the advisory lock"
}

HUB=$(q -c "select id from public.hubs where workspace_id = '$WS' and slug = 'mc-hub'")
[[ -n "$HUB" ]] || fail "fixture HUB mc-hub missing (99zm must run first)"
FB=$(q <<SQL | tail -1
$(as $OWNER)
select public.create_channel('$WS', '$HUB', 'facebook', 'MC Race FB', '4000$(date +%s)');
SQL
)
q -o /dev/null <<SQL
insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext)
select c.workspace_id, c.hub_id, c.id, 1, 'k1mc01', 'v1.k1mc01.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.BODYBODYBODY'
  from public.social_channels c where c.id = '$FB';
update public.social_channels set credential_status = 'active', credential_version = 1 where id = '$FB';
SQL
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_fanout_cap('$WS', 1000);
select public.set_facebook_app_review('$WS', true);
SQL
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT

# 1. enable first (holds the shared lock until commit), revoke second: revoke waits, then refuses (a Facebook channel is enabled)
( q > "$OUT/enable1" <<SQL
$(as $OWNER)
begin;
select public.set_route_channel_enabled('$WS', '$FB', true)->>'ok';
select pg_sleep(2);
commit;
SQL
) &
sleep 0.5
( q > "$OUT/revoke1" <<SQL
$(as $OWNER)
select coalesce(public.set_facebook_app_review('$WS', false)->>'code', 'ok');
SQL
) &
wait_blocked "enable-then-revoke"
wait
grep -qx true "$OUT/enable1" || fail "enable-then-revoke: enable did not succeed ($(cat "$OUT/enable1"))"
[[ "$(tail -1 "$OUT/revoke1")" == "facebook_channels_enabled" ]] || fail "enable-then-revoke: revoke returned $(cat "$OUT/revoke1")"
[[ "$(q -c "select count(*) from contentpilot_private.pq_config where workspace_id = '$WS' and key = 'facebook_app_review'")" == "1" ]] \
  || fail "enable-then-revoke: flag deleted while a Facebook channel is enabled"
echo "  ok - enable then revoke: revoke waited and was refused, flag kept"

# reset: channel off (disable never blocked)
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_route_channel_enabled('$WS', '$FB', false);
SQL

# 2. revoke first (holds the exclusive lock until commit), enable second: enable waits, then is refused (flag gone)
( q > "$OUT/revoke2" <<SQL
$(as $OWNER)
begin;
select coalesce(public.set_facebook_app_review('$WS', false)->>'code', 'ok');
select pg_sleep(2);
commit;
SQL
) &
sleep 0.5
( q > "$OUT/enable2" 2>&1 <<SQL
$(as $OWNER)
select coalesce(public.set_route_channel_enabled('$WS', '$FB', true)->>'code', 'ok');
SQL
) &
wait_blocked "revoke-then-enable"
wait || true
grep -qx ok "$OUT/revoke2" || fail "revoke-then-enable: revoke did not succeed ($(cat "$OUT/revoke2"))"
grep -q "facebook_app_review_pending" "$OUT/enable2" || fail "revoke-then-enable: enable was not refused ($(cat "$OUT/enable2"))"
[[ "$(q -c "select enabled from public.social_channels where id = '$FB'")" == "f" ]] || fail "revoke-then-enable: Facebook channel enabled without the flag"
echo "  ok - revoke then enable: enable waited and was refused, channel stays off"

# leave the 99zm state as found: flag back on, race channel archived-off
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_facebook_app_review('$WS', true);
SQL
echo "  multi-channel P4c Facebook review race OK"
