#!/usr/bin/env bash
# CP06 step 3d: runs the TS image adapter (acquire -> validate -> atomic store+record -> bind) against the REAL engine RPCs of this disposable DB.
# Needs node_modules (not available in the migrations-only CI job: then it is skipped LOUDLY; the unit job covers the adapter against doubles).
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
if [[ ! -x node_modules/.bin/vitest ]]; then echo "  SKIPPED - node_modules missing: adapter-vs-real-RPC test not run in this environment"; exit 0; fi
CP06_PG_URL="$TEST_DATABASE_URL" npx vitest run src/lib/variant-images/process.pg.test.ts
