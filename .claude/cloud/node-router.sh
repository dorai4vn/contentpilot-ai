#!/bin/bash
# CC_NODE_ROUTER v2 — cloud: installed at /opt/node22/bin/node by .claude/cloud/setup.sh;
# GitHub Actions: put first on PATH by claude.yml with CC_NODE22/CC_NODE24 set to setup-node paths.
# Picks the Node runtime per call without touching any project's engines/.nvmrc:
#   1. context-mode plugin scripts (*/plugins/*/context-mode/*.mjs, or a local marketplace checkout */context-mode/plugins/claude-code/*.mjs) -> Node 24 (needs >= 24.15)
#   2. CC_NODE_MAJOR=22|24 explicit override
#   3. nearest .nvmrc from $PWD: "24" -> Node 24, anything else -> original Node 22
# Rollback: bash .claude/cloud/setup.sh rollback
REAL22=${CC_NODE22:-/opt/node22/bin/node.real}
NODE24=${CC_NODE24:-/opt/node24/bin/node}
# Never exec ourselves (would loop): fall back to the cloud image's original binary.
[ "$REAL22" -ef "$0" ] && REAL22=/opt/node22/bin/node.real
for a in "$@"; do
  case "$a" in
    */plugins/*/context-mode/*.mjs|*/context-mode/plugins/claude-code/*.mjs) [ -x "$NODE24" ] && exec "$NODE24" "$@" ;;
  esac
done
case "${CC_NODE_MAJOR:-}" in
  24) [ -x "$NODE24" ] && exec "$NODE24" "$@" ;;
  22) exec "$REAL22" "$@" ;;
esac
d=$PWD
while :; do
  if [ -f "$d/.nvmrc" ]; then
    v=; read -r v < "$d/.nvmrc"; v=${v#v}; v=${v%%.*}
    [ "$v" = 24 ] && [ -x "$NODE24" ] && exec "$NODE24" "$@"
    break
  fi
  [ -z "$d" ] && break
  d=${d%/*}
done
exec "$REAL22" "$@"
