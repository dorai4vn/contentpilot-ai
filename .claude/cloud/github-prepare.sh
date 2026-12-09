#!/bin/bash
# GitHub Actions (claude.yml) only: prepare commit-pinned plugin marketplaces for
# anthropics/claude-code-action (plugin_marketplaces / plugins inputs) and, when the job's
# default Node is older than 24.15, put the Node router first on PATH so context-mode runs on
# Node 24 while the project keeps its own Node. Needs: CC_NODE24_PATH (setup-node 24 binary).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# context-mode is not in .claude/settings.json (cloud sessions get it from the claude.ai account
# sync); on GitHub it is installed from this pin only. Same version as the cloud sync (2.2.7).
CONTEXT_MODE="mksglu/context-mode 593777aeab0e5330e4ca127a29ab5fb0fd3e5347 context-mode@context-mode"
DEST="${RUNNER_TEMP:?}/cc-plugins"
mkdir -p "$DEST"
entries=$(node -e '
  const s=require(process.argv[1]); const m=s.extraKnownMarketplaces||{}; const p=s.enabledPlugins||{};
  for (const [k,v] of Object.entries(p)) { if (v!==true) continue;
    const src=(m[k.split("@")[1]]||{}).source||{};
    if (src.source==="github" && /^[0-9a-f]{40}$/.test(src.ref||"")) console.log(src.repo+" "+src.ref+" "+k);
    else { console.error("unpinned or unknown marketplace for "+k); process.exit(1); } }
' "$REPO/.claude/settings.json")
markets=""; plugins=""
while read -r repo sha plugin; do
  [ -n "$repo" ] || continue
  dir="$DEST/${repo#*/}"
  if [ ! -d "$dir/.git" ]; then
    git init -q "$dir"
    git -C "$dir" fetch -q --depth 1 "https://github.com/$repo" "$sha"
    git -C "$dir" checkout -q FETCH_HEAD
  fi
  [ "$(git -C "$dir" rev-parse HEAD)" = "$sha" ] || { echo "pin mismatch for $repo" >&2; exit 1; }
  echo "[cc-plugins] $plugin <- $repo@$sha"
  markets+="$dir"$'\n'; plugins+="$plugin"$'\n'
done <<<"$CONTEXT_MODE"$'\n'"$entries"
{ echo "marketplaces<<CC_EOF"; printf '%s' "$markets"; echo "CC_EOF"
  echo "plugins<<CC_EOF"; printf '%s' "$plugins"; echo "CC_EOF"; } >> "${GITHUB_OUTPUT:?}"

cur=$(node -p 'process.versions.node'); IFS=. read -r M m _ <<<"$cur"
if [ "$M" -gt 24 ] || { [ "$M" -eq 24 ] && [ "$m" -ge 15 ]; }; then
  echo "[cc-node-router] default node $cur is >= 24.15; no router needed"
else
  n24="${CC_NODE24_PATH:?set CC_NODE24_PATH to a Node >= 24.15 binary}"
  v24=$("$n24" -p 'process.versions.node')
  mkdir -p "$RUNNER_TEMP/cc-node"
  install -m 755 "$HERE/node-router.sh" "$RUNNER_TEMP/cc-node/node"
  n22=$(readlink -f "$(command -v node)")
  grep -q CC_NODE_ROUTER "$n22" 2>/dev/null && n22="$n22.real"   # already a router (cloud image)
  { echo "CC_NODE22=$n22"; echo "CC_NODE24=$n24"; } >> "${GITHUB_ENV:?}"
  echo "$RUNNER_TEMP/cc-node" >> "${GITHUB_PATH:?}"
  echo "[cc-node-router] router on PATH: project node $cur, context-mode node $v24"
fi
