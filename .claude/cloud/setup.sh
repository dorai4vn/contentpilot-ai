#!/bin/bash
# Claude Code cloud runtime setup for plugins (context-mode needs Node >= 24.15).
# Idempotent; never fails the session. Usage: setup.sh [install|status|rollback]
B=/opt/node22/bin
SRC="$(cd "$(dirname "$0")" && pwd)/node-router.sh"
MARK=CC_NODE_ROUTER
log() { echo "[cc-node-router] $*"; }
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
    if [ "${CLAUDE_CODE_REMOTE:-}" != true ] && [ ! -d /opt/node22 ]; then log "not a Claude Code cloud container; skip"; exit 0; fi
    if [ ! -x /opt/node24/bin/node ] || [ ! -e "$B/node" ]; then log "node22/node24 not found; skip"; exit 0; fi
    v=$(/opt/node24/bin/node -p 'process.versions.node' 2>/dev/null)
    IFS=. read -r M m _ <<<"$v"
    if [ "${M:-0}" -lt 24 ] || { [ "$M" -eq 24 ] && [ "${m:-0}" -lt 15 ]; }; then log "node24 is $v (< 24.15); skip"; exit 0; fi
    if grep -q "$MARK" "$B/node" 2>/dev/null; then
      install -m 755 "$SRC" "$B/node" && log "router refreshed"
    elif [ -e "$B/node.real" ]; then
      log "unexpected: $B/node.real exists but node is not the router; leaving untouched"; exit 0
    else
      mv "$B/node" "$B/node.real" && install -m 755 "$SRC" "$B/node" && log "router installed (node24=$v)"
    fi
    status ;;
  status) status ;;
  rollback)
    if [ -e "$B/node.real" ]; then mv -f "$B/node.real" "$B/node" && log "rolled back to original node"; else log "nothing to roll back"; fi
    status ;;
esac
exit 0
