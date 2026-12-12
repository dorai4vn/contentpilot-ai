#!/usr/bin/env bash
# CP06 step 2H: runs the TS ingestSource -> selection -> batch -> claim -> runGenerationResult path against the REAL engine RPCs of this disposable DB.
# Needs node_modules (local runs without it skip LOUDLY; CP06_REQUIRE_PG=1, set by CI, turns a missing dependency into a FAILURE).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
if [[ ! -x node_modules/.bin/vitest ]]; then
  if [[ "${CP06_REQUIRE_PG:-}" == "1" ]]; then echo "  FAILED - node_modules missing but CP06_REQUIRE_PG=1"; exit 1; fi
  echo "  SKIPPED - node_modules missing: e2e-vs-real-RPC test not run in this environment"; exit 0
fi
CP06_PG_URL="$TEST_DATABASE_URL" npx vitest run src/lib/variants/e2e.pg.test.ts src/lib/variants/diff.pg.test.ts src/lib/variants/rights.pg.test.ts
