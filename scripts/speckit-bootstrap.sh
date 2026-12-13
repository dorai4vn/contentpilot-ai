#!/usr/bin/env bash
# Reproducible Spec Kit install for ephemeral runners / cloud sessions (never production servers).
#   bash scripts/speckit-bootstrap.sh          install pinned CLI + verify
#   bash scripts/speckit-bootstrap.sh --check  verify only (exit 1 if missing/wrong version/assets absent)
# Upgrade/rollback: change SPECKIT_VERSION below (and re-run `specify init --here --force --integration claude`).
set -euo pipefail

SPECKIT_VERSION="1.5.0" # tag v1.5.0 = commit 5e688358d1b016b4ea9ff0c06d463e0a526bdecf (reviewed 2026-12-13)
SPECKIT_COMMIT="5e688358d1b016b4ea9ff0c06d463e0a526bdecf"
UV_VERSION="0.13.15"
export PATH="$HOME/.local/bin:$PATH"

check() {
  command -v specify >/dev/null || { echo "specify not installed" >&2; return 1; }
  specify version 2>&1 | grep -q "$SPECKIT_VERSION" || { echo "specify version != $SPECKIT_VERSION" >&2; return 1; }
  [ -f .specify/memory/constitution.md ] && [ -f .claude/skills/speckit-specify/SKILL.md ] ||
    { echo "Spec Kit assets missing (run from repo root)" >&2; return 1; }
  echo "OK: specify $SPECKIT_VERSION + Claude skills present"
}

if [ "${1:-}" != "--check" ]; then
  command -v uv >/dev/null || python3 -m pip install --user "uv==$UV_VERSION" 2>/dev/null || pipx install "uv==$UV_VERSION"
  # Pin to the immutable commit, not the movable tag.
  uv tool install specify-cli --force --from "git+https://github.com/github/spec-kit.git@$SPECKIT_COMMIT"
fi
check
