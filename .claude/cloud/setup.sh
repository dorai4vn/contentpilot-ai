#!/bin/bash
# Claude Code cloud runtime setup for plugins (context-mode needs Node >= 24.15).
# Also installs the project plugins declared in .claude/settings.json.
# Idempotent; never fails the session. Usage: setup.sh [install|plugins|status|rollback]
B=/opt/node22/bin
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/node-router.sh"
REPO="$(cd "$HERE/../.." && pwd)"
MARK=CC_NODE_ROUTER
log() { echo "[cc-node-router] $*"; }
plugins() {
  # Project plugins from .claude/settings.json (cloud sessions do not auto-install them).
  command -v claude >/dev/null || { log "claude CLI not found; plugins skipped"; return 0; }
  local list before
  before=$(sha256sum "$REPO/.claude/settings.json" 2>/dev/null)
  list=$(cd / && node -e '
    const s=require(process.argv[1]);
    for (const m of Object.values(s.extraKnownMarketplaces||{})) if (m.source&&m.source.source==="github") console.log("M "+m.source.repo+(m.source.ref?"#"+m.source.ref:""));
    for (const [k,v] of Object.entries(s.enabledPlugins||{})) if (v===true) console.log("P "+k);
  ' "$REPO/.claude/settings.json" 2>/dev/null) || { log "cannot read settings.json; plugins skipped"; return 0; }
  while read -r kind ref; do
    [ "$kind" = M ] && (cd "$REPO" && timeout 180 claude plugin marketplace add "$ref" --scope project >/dev/null 2>&1) && log "marketplace ok: $ref"
  done <<<"$list"
  while read -r kind ref; do
    [ "$kind" = P ] || continue
    if (cd "$REPO" && timeout 180 claude plugin install "$ref" --scope project >/dev/null 2>&1); then log "plugin ok: $ref"; else log "plugin FAILED: $ref"; fi
  done <<<"$list"
  [ "$(sha256sum "$REPO/.claude/settings.json" 2>/dev/null)" = "$before" ] || log "warning: settings.json changed by plugin CLI"
}
router() {
    if [ "${CLAUDE_CODE_REMOTE:-}" != true ] && [ ! -d /opt/node22 ]; then log "not a Claude Code cloud container; skip"; return 0; fi
    if [ ! -x /opt/node24/bin/node ] || [ ! -e "$B/node" ]; then log "node22/node24 not found; skip"; return 0; fi
    v=$(/opt/node24/bin/node -p 'process.versions.node' 2>/dev/null)
    IFS=. read -r M m _ <<<"$v"
    if [ "${M:-0}" -lt 24 ] || { [ "$M" -eq 24 ] && [ "${m:-0}" -lt 15 ]; }; then log "node24 is $v (< 24.15); skip"; return 0; fi
    tmp="$B/.node.cc-tmp.$$"
    if grep -q "$MARK" "$B/node" 2>/dev/null; then
      cmp -s "$SRC" "$B/node" && { log "router up to date"; return 0; }
      install -m 755 "$SRC" "$tmp" && mv -f "$tmp" "$B/node" && log "router refreshed"
    elif [ -e "$B/node.real" ]; then
      log "unexpected: $B/node.real exists but node is not the router; leaving untouched"; return 0
    else
      # Atomic swap: hard-link the original first, then rename the router over it,
      # so there is never a moment without a working node binary.
      ln "$B/node" "$B/node.real" && install -m 755 "$SRC" "$tmp" && mv -f "$tmp" "$B/node" \
        && log "router installed (node24=$v)"
    fi
    rm -f "$tmp"
    # Health check; undo on failure.
    if ! (cd / && "$B/node" -e 'process.exit(0)') || ! (cd / && CC_NODE_MAJOR=24 "$B/node" -e 'process.exit(0)'); then
      log "router health check FAILED; rolling back"; mv -f "$B/node.real" "$B/node"
    fi
}
status() {
  if grep -q "$MARK" "$B/node" 2>/dev/null; then log "router: installed"; else log "router: NOT installed"; fi
  log "default node (cwd=/): $(cd / && node -v 2>&1)"
  log "CC_NODE_MAJOR=24: $(cd / && CC_NODE_MAJOR=24 node -v 2>&1)"
  for p in /home/user/mandarin-ai /home/user/contentpilot-ai; do
    [ -d "$p" ] && log "$(basename "$p") (.nvmrc=$(cat "$p/.nvmrc" 2>/dev/null)): $(cd "$p" && node -v 2>&1)"
  done
}
case "${1:-install}" in
  install)
    router
    plugins
    status ;;
  plugins) plugins ;;
  status) status ;;
  rollback)
    if [ -e "$B/node.real" ]; then mv -f "$B/node.real" "$B/node" && log "rolled back to original node"; else log "nothing to roll back"; fi
    status ;;
esac
exit 0
