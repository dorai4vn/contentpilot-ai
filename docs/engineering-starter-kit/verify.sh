#!/usr/bin/env bash
# Starter-kit verification.
#   bash docs/engineering-starter-kit/verify.sh           offline: hygiene + behavioral tests (tests/behavior.py)
#   bash docs/engineering-starter-kit/verify.sh --fresh   also a real install/init/verify in a scratch repo + scratch HOME
#                                                         (needs network: PyPI, github.com; no uv/specify from the runner image is used)
# Needs: bash, python3 + PyYAML, jq, node, git. Never touches the calling repo.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git init -q "$T/scratch"; cp -r "$KIT" "$T/scratch/kit"; cd "$T/scratch/kit"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# 1. hygiene: pins, inert, secret-free, sanitized
bash -n spec-kit/speckit-bootstrap.sh.template && bash -n plugins/github-prepare.sh.template && bash -n verify.sh || fail "shell syntax"
bad=$(grep -hE '^\s*-?\s*uses:' */*.yml.template | grep -vE '@[0-9a-f]{40}( |$)' || true); [ -z "$bad" ] || fail "unpinned action: $bad"
ok "syntax + actions SHA-pinned"
[ -z "$(find . \( -name '*.yml' -o -name '*.yaml' \) -print -quit)" ] || fail "active yaml present"
if grep -rEn --exclude=verify.sh --exclude=behavior.py '(ghp_|github_pat_|sk-[A-Za-z0-9]{10,}|sk-ant-|eyJ[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN)' .; then fail "secret-like string"; fi
if grep -rEn 'contentpilot|mandarin|dorai4vn' . | grep -v 'verify.sh\|README.md'; then fail "project identifier leaked"; fi
ok "inert + secret-free + sanitized"

# 2. behavioral tests (rendered YAML/JSON parsed; guard, validate, claim and bootstrap actually executed against mocks)
python3 -c 'import yaml' 2>/dev/null || fail "python3 PyYAML missing"
command -v jq >/dev/null || fail "jq missing"
python3 -I tests/behavior.py || fail "behavioral tests"
ok "behavioral tests"

# 3. optional real fresh install/init/verify (scratch repo, scratch HOME, runner-image uv/specify removed from PATH)
if [ "${1:-}" = "--fresh" ]; then
  F="$T/fresh"; mkdir -p "$F/home" "$F/repo/scripts" "$F/repo/.claude/cloud" "$F/tmp"; cd "$F/repo"; git init -q .
  cp "$KIT/spec-kit/speckit-bootstrap.sh.template" scripts/speckit-bootstrap.sh
  cp "$KIT/plugins/settings.json.template" .claude/settings.json
  cp "$KIT/plugins/github-prepare.sh.template" .claude/cloud/github-prepare.sh
  CLEAN_PATH="$(echo "$PATH" | tr ':' '\n' | grep -v '/\.local/bin$' | paste -sd: -)"
  run() { echo "\$ $*"; set +e; HOME="$F/home" PATH="$CLEAN_PATH" "$@"; local rc=$?; set -e; echo "exit=$rc"; return $rc; }
  ! HOME="$F/home" PATH="$CLEAN_PATH" command -v uv >/dev/null && ! HOME="$F/home" PATH="$CLEAN_PATH" command -v specify >/dev/null || fail "uv/specify still on clean PATH"
  run bash scripts/speckit-bootstrap.sh verify && fail "verify must fail on an empty repo before install" || ok "verify fails closed on empty repo (expected)"
  run bash scripts/speckit-bootstrap.sh install || fail "install"
  run bash scripts/speckit-bootstrap.sh init || fail "init"
  run bash scripts/speckit-bootstrap.sh verify || fail "verify"
  run bash scripts/speckit-bootstrap.sh all || fail "idempotent all"
  run env RUNNER_TEMP="$F/tmp" GITHUB_OUTPUT="$F/out" bash .claude/cloud/github-prepare.sh || fail "plugin prepare"
  [ "$(grep -c "^$F/tmp/cc-plugins/" "$F/out")" = 5 ] && grep -q '^humanizer@humanizer$' "$F/out" || fail "plugin outputs"
  ok "fresh scratch install/init/verify + plugin preparation"
fi
echo "ALL CHECKS PASSED"
