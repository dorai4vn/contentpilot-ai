#!/usr/bin/env bash
# EQG v1.0 Stage 2B: run the L2 fixture preflight on a PRIVATE, native, disposable PG cluster (no app, no browser, no secrets,
# no hooks, no tests/db suites, never the regular test DB). This wrapper owns the cluster: it is the only thing it ever stops/removes.
#   bash scripts/eqg-l2-run.sh
# Env: EQG_PG_MAJOR (default 17; any other value is reported as NOT PG17 evidence), EQG_PG_BIN (default /usr/lib/postgresql/$MAJOR/bin),
#      EQG_TIMEOUT (seconds per psql/start step, default 120). Exit: 0 pass, 1 fixture failure, 2 refused/UNRUN (never a silent pass).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Scrub every inherited PG* variable BEFORE any pg command (routing/auth overrides must not reach our own cluster or the preflight).
while IFS= read -r v; do unset "$v"; done < <(env | sed -n 's/^\(PG[A-Za-z0-9_]*\)=.*/\1/p')
[[ "$(id -u)" != "0" ]] || { echo "UNRUN: refusing to run as root (initdb/postgres need an unprivileged user)" >&2; exit 2; }
MAJOR="${EQG_PG_MAJOR:-17}"; [[ "$MAJOR" =~ ^[0-9]{2}$ ]] || { echo "UNRUN: EQG_PG_MAJOR must be 2 digits" >&2; exit 2; }
BIN="${EQG_PG_BIN:-/usr/lib/postgresql/$MAJOR/bin}"; T="${EQG_TIMEOUT:-120}"
[[ "$T" =~ ^[1-9][0-9]{0,2}$ ]] || { echo "UNRUN: EQG_TIMEOUT must be 1–999 seconds" >&2; exit 2; }
[[ "${TMPDIR:-/tmp}" =~ ^/[A-Za-z0-9_./-]+$ ]] || { echo "UNRUN: unsafe temporary directory path" >&2; exit 2; }
for b in initdb pg_ctl psql; do [[ -x "$BIN/$b" ]] || { echo "UNRUN: $BIN/$b not found (PG$MAJOR not installed)" >&2; exit 2; }; done
"$BIN/initdb" --version | grep -q " $MAJOR\." || { echo "UNRUN: $BIN/initdb is not PG$MAJOR" >&2; exit 2; }
[[ "$MAJOR" == "17" ]] || echo "NOTE: running on PG$MAJOR - this is NOT PG17 evidence"

DIR=""
cleanup() { # never remove a cluster directory unless its own server has stopped
  local rc=$? status=0
  if [[ -n "$DIR" && -d "$DIR" && "$DIR" == "${TMPDIR:-/tmp}"/eqg-l2.* ]]; then
    if [[ -f "$DIR/data/postmaster.pid" ]]; then
      "$BIN/pg_ctl" -D "$DIR/data" -m immediate -w -t "$T" stop >/dev/null 2>&1 || true
      "$BIN/pg_ctl" -D "$DIR/data" status >/dev/null 2>&1 || status=$?
      if [[ "$status" != 3 ]]; then
        echo "FAIL: private cluster stop not confirmed; retaining its directory for safe cleanup" >&2
        return 1
      fi
    fi
    rm -rf -- "$DIR" || return 1
  fi
  return "$rc"
}
trap 'cleanup || exit $?' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
DIR="$(mktemp -d "${TMPDIR:-/tmp}/eqg-l2.XXXXXX")"
DB="eqg_preflight_$(date +%s)_$$"
USERNAME=eqg_l2
"$BIN/initdb" -D "$DIR/data" -U "$USERNAME" --auth=trust --encoding=UTF8 --locale=C.UTF-8 >/dev/null
started=""
for _ in 1 2 3 4 5; do # random ephemeral loopback port; retry on collision, no fixed port
  PORT=$((20000 + RANDOM % 30000))
  if "$BIN/pg_ctl" -D "$DIR/data" -l "$DIR/pg.log" -o "-p $PORT -h 127.0.0.1 -k $DIR" -w -t "$T" start >/dev/null 2>&1; then started=1; break; fi
  # A timed-out startup can have a live postmaster. Never retry on its data directory.
  if [[ -f "$DIR/data/postmaster.pid" ]]; then echo "UNRUN: private cluster startup incomplete; stopping it" >&2; exit 2; fi
done
[[ -n "$started" ]] || { echo "UNRUN: could not start a private cluster on a free loopback port" >&2; exit 2; }
P=(timeout "$T" "$BIN/psql" -X -q -h 127.0.0.1 -p "$PORT" -U "$USERNAME" -v ON_ERROR_STOP=1)
T0=$SECONDS
"${P[@]}" -d postgres -c "create database $DB"
"${P[@]}" -d "$DB" -f "$ROOT/tests/db/00_supabase_shim.sql" >/dev/null
for f in "$ROOT"/supabase/migrations/*.sql; do "${P[@]}" -d "$DB" -f "$f" >/dev/null; done
echo "provisioned $DB on PG$MAJOR (shim + migrations, no hooks) in $((SECONDS - T0))s"
set +e
EQG_PREFLIGHT_DISPOSABLE=1 EQG_PREFLIGHT_DB_URL="postgresql://$USERNAME@127.0.0.1:$PORT/$DB" PATH="$BIN:$PATH" timeout "$T" node "$ROOT/scripts/eqg-fixture-preflight.cjs"
rc=$?
set -e
echo "L2 exit=$rc total=$((SECONDS - T0))s (PG$MAJOR)"
exit "$rc"
