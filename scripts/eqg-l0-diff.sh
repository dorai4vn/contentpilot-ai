#!/usr/bin/env bash
# EQG v1.0 L0 advisory over changed fixture files. Input: base and head SHAs (validated hex). NUL-safe, bounded, never truncates silently.
#   bash scripts/eqg-l0-diff.sh <base-sha> <head-sha>      Exit: 0 advisory printed (NO_FINDING/REVIEW), 1 provable FAIL, 2 UNRUN/over limit.
set -euo pipefail
MAX_FILES=50
[[ "${1:-}" =~ ^[0-9a-f]{7,40}$ && "${2:-}" =~ ^[0-9a-f]{7,40}$ ]] || { echo "UNRUN: need two hex SHAs" >&2; exit 2; }
diff_file="$(mktemp)"
trap 'rm -f -- "$diff_file"' EXIT
# Explicit status: process substitution would hide git diff's exit code from the read loop.
if ! git diff --no-renames -z --name-only --diff-filter=AM "$1" "$2" -- 'tests/e2e/**' 'tests/e2e/*' 'tests/db/**' 'tests/db/*' > "$diff_file"; then
  echo "UNRUN: git diff failed" >&2; exit 2
fi
files=()
while IFS= read -r -d '' f; do files+=("$f"); done < "$diff_file"
if (( ${#files[@]} > MAX_FILES )); then echo "REVIEW: ${#files[@]} changed fixture files > $MAX_FILES: L0 not run, REQUIRES L2" >&2; exit 2; fi
(( ${#files[@]} )) || { echo "L0: no fixture files changed (nothing checked)"; exit 0; }
echo "L0 advisory (heuristic, NOT validation) over ${#files[@]} file(s):"
node "$(dirname "${BASH_SOURCE[0]}")/eqg-fixture-lint.mjs" "${files[@]}"
