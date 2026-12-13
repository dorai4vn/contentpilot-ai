#!/usr/bin/env bash
# CP06 step 3d: runs the TS image adapter (acquire -> validate -> atomic store+record -> bind) against the REAL engine RPCs of this disposable DB.
# Needs node_modules (local runs without it skip LOUDLY; CP06_REQUIRE_PG=1, set by CI, turns a missing dependency into a FAILURE).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
if [[ ! -x node_modules/.bin/vitest ]]; then
  if [[ "${CP06_REQUIRE_PG:-}" == "1" ]]; then echo "  FAILED - node_modules missing but CP06_REQUIRE_PG=1"; exit 1; fi
  echo "  SKIPPED - node_modules missing: adapter-vs-real-RPC test not run in this environment"; exit 0
fi
CP06_PG_URL="$TEST_DATABASE_URL" npx vitest run src/lib/variant-images/process.pg.test.ts
