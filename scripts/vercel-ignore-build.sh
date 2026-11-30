#!/usr/bin/env bash
# PROPOSAL (not wired anywhere). Vercel "Ignored Build Step" semantics: exit 0 = skip build, exit 1 = build.
# The owner's live dashboard command is the authoritative one; this file documents a richer variant for review.
set -u
ref="${VERCEL_GIT_COMMIT_REF:-}"
msg="${VERCEL_GIT_COMMIT_MESSAGE:-}"
if [ "${VERCEL_ENV:-}" = "production" ] || [ "$ref" = "main" ]; then exit 1; fi
case "$msg" in *"[preview]"*|*"[deploy]"*) exit 1;; esac
case "$ref" in preview/*) exit 1;; esac
exit 0
