#!/usr/bin/env bash
# CP02 Newsroom query benchmark on a DISPOSABLE local Postgres cluster (never a real project).
# Applies shim + all migrations, seeds ~12k synthetic news rows, then times the Newsroom queries
# (EXPLAIN ANALYZE "Execution Time", as the `authenticated` role so RLS applies) before and after the PROPOSED indexes.
# Usage: bash scripts/cp02-bench.sh > docs/benchmarks/cp02/raw.json
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BENCH="$ROOT/docs/benchmarks/cp02"
PG_BIN="$(dirname "$(ls -d /usr/lib/postgresql/*/bin/initdb | sort -V | tail -1)")"
TMP="$(mktemp -d)"; PORT="${TEST_DB_PORT:-54331}"
cleanup() { "$PG_BIN/pg_ctl" -D "$TMP/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$TMP"; }
trap cleanup EXIT
"$PG_BIN/initdb" -D "$TMP/data" -U postgres --auth=trust --encoding=UTF8 --locale=C.UTF-8 >/dev/null
"$PG_BIN/pg_ctl" -D "$TMP/data" -o "-p $PORT -k $TMP -c listen_addresses=''" -w start >/dev/null
URL="postgresql://postgres@/postgres?host=$TMP&port=$PORT"
P=(psql "$URL" -X -q -v ON_ERROR_STOP=1)
"${P[@]}" -c "drop schema if exists public cascade; create schema public; drop schema if exists auth cascade;" >&2
"${P[@]}" -f "$ROOT/tests/db/00_supabase_shim.sql" >&2
for f in "$ROOT"/supabase/migrations/*.sql; do "${P[@]}" -f "$f" >&2; done
"${P[@]}" -f "$BENCH/seed.sql" >&2
"${P[@]}" -At -c "select 'env', version(), current_setting('shared_buffers'), current_setting('work_mem'), (select count(*) from public.sports_news_items), pg_size_pretty(pg_table_size('public.sports_news_items')), pg_size_pretty(pg_total_relation_size('public.sports_news_items')) " >&2
python3 -I "$BENCH/bench.py" "$URL" "$BENCH/proposal.sql" "${CP02_SCOPE:-workspace}"
