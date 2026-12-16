#!/usr/bin/env bash
# Applies every migration in supabase/migrations to a DISPOSABLE Postgres database
# and runs the SQL tests in supabase/tests against it.
#
# Usage:
#   TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres npm run test:db
#   npm run test:db            # no URL: starts a throwaway local cluster (needs initdb)
#
# Never point TEST_DATABASE_URL at a real Supabase project: the database is wiped.
set -euo pipefail
shopt -s nullglob

# TEST_DB_MODE: "full" (default, what the required CI check runs) or "fast" (advisory: same migrations, RLS/security/core SQL
# and every concurrency suite; runs CP07 race loops at 20 rounds instead of 200; skips ONLY the CP07 benchmark and the destructive rollback regressions). Anything else fails closed.
MODE="${TEST_DB_MODE:-full}"
case "$MODE" in
  full | fast) ;;
  *) echo "Invalid TEST_DB_MODE='$MODE' (expected full|fast)" >&2; exit 2 ;;
esac
echo "==> DB test mode: $MODE"
# Fast mode keeps every CP07 concurrency scenario and assertion but runs fewer race rounds (full/default: 200, design section 8).
if [[ "$MODE" == "fast" ]]; then export CP07_RACE_ROUNDS="${CP07_RACE_ROUNDS:-20}"; fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
TESTS="$ROOT/tests/db"
TMP_CLUSTER=""
PG_BIN=""
RUN_AS=()

cleanup() {
  if [[ -n "$TMP_CLUSTER" ]]; then
    "${RUN_AS[@]}" "$PG_BIN/pg_ctl" -D "$TMP_CLUSTER/data" -m immediate stop >/dev/null 2>&1 || true
    rm -rf "$TMP_CLUSTER"
  fi
}
trap cleanup EXIT

if [[ -z "${TEST_DATABASE_URL:-}" ]]; then
  PG_BIN="$(dirname "$(command -v initdb 2>/dev/null || ls -d /usr/lib/postgresql/*/bin/initdb 2>/dev/null | sort -V | tail -1)")"
  if [[ ! -x "$PG_BIN/initdb" ]]; then
    echo "No TEST_DATABASE_URL and no local initdb found. Set TEST_DATABASE_URL to a disposable database." >&2
    exit 1
  fi
  TMP_CLUSTER="$(mktemp -d)"
  PORT="${TEST_DB_PORT:-54329}"
  if [[ "$(id -u)" == "0" ]]; then
    # Postgres refuses to run as root; use the unprivileged postgres account.
    chown -R postgres "$TMP_CLUSTER"
    RUN_AS=(runuser -u postgres --)
  fi
  # UTF-8 like Supabase (the default here would be SQL_ASCII, where char_length counts
  # bytes and multibyte letters look like control bytes to the regex engine).
  "${RUN_AS[@]}" "$PG_BIN/initdb" -D "$TMP_CLUSTER/data" -U postgres --auth=trust --encoding=UTF8 --locale=C.UTF-8 >/dev/null
  "${RUN_AS[@]}" "$PG_BIN/pg_ctl" -D "$TMP_CLUSTER/data" -l "$TMP_CLUSTER/pg.log" -o "-p $PORT -k $TMP_CLUSTER -c listen_addresses=''" -w start >/dev/null
  export CP07_PG_LOG="$TMP_CLUSTER/pg.log" # server log for the CP07 N-8 log scan (cp07_queue.sh)
  TEST_DATABASE_URL="postgresql://postgres@/postgres?host=$TMP_CLUSTER&port=$PORT"
fi

PSQL=(psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1)

echo "==> Resetting test database"
"${PSQL[@]}" -c "drop schema if exists public cascade; create schema public; drop schema if exists auth cascade;"

echo "==> Installing Supabase compatibility shim"
"${PSQL[@]}" -f "$TESTS/00_supabase_shim.sql"

for f in "$MIGRATIONS"/*.sql; do
  # Optional fixture run just BEFORE a migration, to test its backfill on data
  # that existed before it (tests/db/hooks/before_<migration file name>).
  hook="$TESTS/hooks/before_$(basename "$f")"
  if [[ -f "$hook" ]]; then
    echo "==> Seeding pre-migration data: $(basename "$hook")"
    "${PSQL[@]}" -o /dev/null -f "$hook" 2>&1 | sed -E 's/^psql:[^ ]+ NOTICE:  /  /'
  fi
  echo "==> Applying migration $(basename "$f")"
  "${PSQL[@]}" -f "$f"
done

for f in "$TESTS"/[1-9]*.sql; do
  echo "==> Running $(basename "$f")"
  # Query results are discarded; assertion notices ("ok - ...") are printed.
  "${PSQL[@]}" -o /dev/null -f "$f" 2>&1 | sed -E 's/^psql:[^ ]+ NOTICE:  /  /' 
done

for f in "$TESTS"/concurrency/*.sh; do
  echo "==> Running concurrency test $(basename "$f")"
  TEST_DATABASE_URL="$TEST_DATABASE_URL" bash "$f"
done

if [[ "$MODE" == "full" ]]; then
  # CP07 design section 7 mock benchmark (invariants asserted, throughput only printed): after the CP07 concurrency suite, before the destructive rollback tests.
  echo "==> Running CP07 mock benchmark"
  TEST_DATABASE_URL="$TEST_DATABASE_URL" bash "$TESTS/benchmark/cp07_bench.sh"

  # Destructive rollback regression: runs LAST and only inside its own scratch database (see the script header).
  for f in "$TESTS"/rollback/*.sh; do
    echo "==> Running rollback regression $(basename "$f")"
    TEST_DATABASE_URL="$TEST_DATABASE_URL" bash "$f"
  done
else
  echo "==> SKIPPED in fast mode: CP07 benchmark + rollback regressions (required CI runs full)"
fi

echo "==> Database tests passed ($MODE)"
