#!/usr/bin/env bash
# Runs the browser E2E suites against a FRESH local build of the app and the LOCAL
# Supabase stack, in a standard environment:
#
#   npx supabase start           # Docker; see CLAUDE.md for the cloud-session flags
#   npm run test:e2e:local                       # all suites
#   npm run test:e2e:local -- content agent-ui   # some suites
#
# - Refuses anything that is not localhost / 127.0.0.1 (never production or a preview).
# - Builds the app with the LOCAL Supabase URL and key (they override .env.local).
# - Starts its own `next start` on a free port and stops exactly that process at
#   the end; it never reuses or depends on a server that is already running.
# - OpenAI: a dummy key and model so the agent page shows the chat, and
#   OPENAI_BASE_URL pointing to a closed local port, so even an accidental
#   server-side call cannot reach OpenAI. (agent-ui intercepts /api/agent in the
#   browser anyway.) No real key is read or needed.
# - SKIP_BUILD=1 reuses an existing .next build; E2E_PORT picks the port (default 3100).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SUITES=("$@")
if [[ ${#SUITES[@]} -eq 0 ]]; then SUITES=(smoke entry-routing content agent-ui approval-ui bulk-approval profiles content-profiles automation-qa); fi
# CP05: the on-demand workflow only allow-lists fixed suite names (hub-management is its default, run on every browser). The Content
# Profiles suite is HUB-scoped, so it rides along with hub-management until the Owner approves adding it to the workflow allow-list.
expanded=()
for s in "${SUITES[@]}"; do
  expanded+=("$s")
  if [[ "$s" == "hub-management" ]]; then
    already=0; for t in "${SUITES[@]}"; do [[ "$t" == "content-profiles" ]] && already=1; done
    [[ "$already" == "1" ]] || expanded+=("content-profiles")
    already=0; for t in "${SUITES[@]}"; do [[ "$t" == "channel-automation" ]] && already=1; done
    [[ "$already" == "1" ]] || expanded+=("channel-automation")
  fi
done
SUITES=("${expanded[@]}")

# #167 static preflight (cheap, no npm/DB/build): allow-listed suite names, suite/browser combination, and `node --check` of every
# file that will actually run (including the expanded hub-management companions). Focused `channel-automation` is never expanded.
# E2E_PREFLIGHT_ONLY=1 stops here, so CI can fail in seconds before npm ci / browser / Docker setup.
ALLOWED_SUITES=" smoke entry-routing content agent-ui approval-ui bulk-approval profiles content-profiles automation-qa hub-management channel-automation "
BROWSER="${E2E_BROWSER:-chromium}"
[[ "$BROWSER" =~ ^(chromium|firefox|webkit)$ ]] || { echo "Invalid E2E_BROWSER: ${BROWSER}" >&2; exit 2; }
for s in "${SUITES[@]}"; do
  [[ "$ALLOWED_SUITES" == *" $s "* ]] || { echo "Suite not allow-listed: ${s}" >&2; exit 2; }
  if [[ " hub-management content-profiles channel-automation " != *" $s "* && "$BROWSER" != chromium ]]; then
    echo "Suite ${s} only runs on chromium (got ${BROWSER})." >&2; exit 2
  fi
  node --check "tests/e2e/${s}.cjs" || { echo "Syntax error in tests/e2e/${s}.cjs" >&2; exit 2; }
done
echo "==> Preflight OK: suites=${SUITES[*]} browser=${BROWSER}"
if [[ "${E2E_PREFLIGHT_ONLY:-0}" == "1" ]]; then exit 0; fi
T0=$SECONDS
PORT="${E2E_PORT:-3100}"
LOCAL_RE='^(https?://|postgres(ql)?://[^@]*@)(localhost|127\.0\.0\.1)(:[0-9]+)?(/|$)'

status="$(npx supabase status -o env 2>/dev/null)" || {
  echo "Local Supabase is not running. Start it with: npx supabase start" >&2
  exit 1
}
value() { printf '%s\n' "$status" | sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" | head -n1; }
SUPABASE_URL="$(value API_URL)"
SUPABASE_KEY="$(value PUBLISHABLE_KEY)"
SUPABASE_KEY="${SUPABASE_KEY:-$(value ANON_KEY)}"
DB_URL="$(value DB_URL)"
BASE_URL="http://127.0.0.1:${PORT}"

for url in "$SUPABASE_URL" "$DB_URL" "$BASE_URL"; do
  if ! [[ "$url" =~ $LOCAL_RE ]]; then
    echo "Refusing to run: every target must be localhost / 127.0.0.1." >&2
    exit 2
  fi
done
if [[ -z "$SUPABASE_KEY" ]]; then
  echo "Refusing to run: no local Supabase publishable/anon key found." >&2
  exit 2
fi
if (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null; then
  echo "Port ${PORT} is already in use. Stop that process or set E2E_PORT." >&2
  exit 1
fi

# Standard app environment (process env takes precedence over .env.local).
export NEXT_PUBLIC_SUPABASE_URL="$SUPABASE_URL"
export NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY="$SUPABASE_KEY"
export OPENAI_API_KEY="sk-test-local-dummy-00000000000000000000"
export OPENAI_MODEL="test-model"
export OPENAI_BASE_URL="http://127.0.0.1:9/v1"
# CP04: throw-away local-only 32-byte key (all zero bytes, base64) so the channel credential form is enabled. E2E tokens are dummies.
export CHANNEL_CREDENTIAL_KEY="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
# Fixed local-only ids so the Automation page (FN08) is available to the automation-qa suite.
export SPORTS_NEWS_WORKSPACE_ID="7c000000-0000-4000-8000-000000000001"
export SPORTS_NEWS_PROJECT_ID="7c100000-0000-4000-8000-000000000001"
export SPORTS_NEWS_TELEGRAM_DESTINATION_ID="7c600000-0000-4000-8000-000000000001"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  echo "==> Building the app against the local Supabase stack"
  npx next build >/dev/null
fi
T_BUILD=$SECONDS

LOG="$(mktemp)"
echo "==> Starting the app on ${BASE_URL}"
setsid node node_modules/next/dist/bin/next start -p "$PORT" -H 127.0.0.1 >"$LOG" 2>&1 &
SERVER_PID=$!
cleanup() {
  kill -- "-${SERVER_PID}" 2>/dev/null || kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
  rm -f "$LOG"
}
trap cleanup EXIT

for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null "${BASE_URL}/api/health"; then break; fi
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "The app failed to start:" >&2
    tail -20 "$LOG" >&2
    exit 1
  fi
  sleep 1
done
curl -fsS -o /dev/null "${BASE_URL}/api/health" || { echo "The app did not become healthy." >&2; exit 1; }

export BASE_URL
export LOCAL_DB_URL="$DB_URL"
T_READY=$SECONDS
failed=()
for suite in "${SUITES[@]}"; do
  file="tests/e2e/${suite}.cjs"
  [[ -f "$file" ]] || { echo "Unknown suite: ${suite}" >&2; exit 2; }
  echo "==> E2E ${suite}"
  T_S=$SECONDS
  if ! node "$file"; then failed+=("$suite"); fi
  echo "==> TIMING suite=${suite} seconds=$((SECONDS - T_S))"
done
echo "==> TIMING build=$((T_BUILD - T0))s start=$((T_READY - T_BUILD))s suites=$((SECONDS - T_READY))s total=$((SECONDS - T0))s (excludes npm/browser/Supabase setup)"

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "==> Failed suites: ${failed[*]}" >&2
  exit 1
fi
echo "==> All E2E suites passed: ${SUITES[*]}"
