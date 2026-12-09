#!/bin/bash
# CC_NODE_ROUTER v1 — installed at /opt/node22/bin/node by .claude/cloud/setup.sh (Claude Code cloud only).
# Picks the Node runtime per call without touching any project's engines/.nvmrc:
#   1. context-mode plugin scripts (*/.claude/plugins/*/context-mode/*.mjs) -> Node 24 (needs >= 24.15)
#   2. CC_NODE_MAJOR=22|24 explicit override
#   3. nearest .nvmrc from $PWD: "24" -> Node 24, anything else -> original Node 22
# Rollback: bash .claude/cloud/setup.sh rollback
REAL22=/opt/node22/bin/node.real
NODE24=/opt/node24/bin/node
for a in "$@"; do
  case "$a" in
    */.claude/plugins/*/context-mode/*.mjs) [ -x "$NODE24" ] && exec "$NODE24" "$@" ;;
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
