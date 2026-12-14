#!/usr/bin/env bash
# Scratch-repo dry run: copies the kit into a throwaway dir and checks pins, guards, dedup, secret-freeness.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git init -q "$T/scratch"; cp -r "$KIT" "$T/scratch/kit"; cd "$T/scratch/kit"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# 1. pins
grep -q '^SPECKIT_VERSION="1.5.0"' spec-kit/speckit-bootstrap.sh.template || fail speckit version
grep -q '^SPECKIT_COMMIT="5e688358d1b016b4ea9ff0c06d463e0a526bdecf"' spec-kit/speckit-bootstrap.sh.template || fail speckit commit
grep -q '^UV_VERSION="0.13.15"' spec-kit/speckit-bootstrap.sh.template || fail uv version
bash -n spec-kit/speckit-bootstrap.sh.template || fail bootstrap syntax
ok "spec-kit/uv pins + syntax"
# every `uses:` is a 40-hex SHA
bad=$(grep -hE '^\s*-?\s*uses:' */*.yml.template | grep -vE '@[0-9a-f]{40}( |$)' || true); [ -z "$bad" ] || fail "unpinned action: $bad"
ok "actions SHA-pinned"
# every plugin marketplace ref is 40-hex
node -e 'const s=JSON.parse(require("fs").readFileSync("./plugins/settings.json.template","utf8"));for(const[k,v]of Object.entries(s.extraKnownMarketplaces)){if(!/^[0-9a-f]{40}$/.test(v.source.ref)){console.error("unpinned "+k);process.exit(1)}}' || fail plugin pin
ok "plugin marketplaces commit-pinned"

# 2. fail-closed owner guard + dedup + least privilege (claude.yml)
W=claude-cloud/claude.yml.template
for p in "github.repository ==" "github.event.sender.login ==" "github.event.comment.user.login ==" "author_association == 'OWNER'" "startsWith(github.event.comment.body, '@claude ')"; do
  grep -qF "$p" $W || fail "owner guard missing: $p"; done
grep -q 'cancel-in-progress: false' $W || fail concurrency
grep -q '"rocket"' $W && grep -q 'proceed=false' $W || fail dedup
grep -q 'persist-credentials: false' $W || fail checkout creds
grep -q "claude_code_oauth_token: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}" $W || fail oauth
grep -qE 'ANTHROPIC_API_KEY|api_key' $W && fail "paid API key referenced" || true
grep -qE 'Bash\(\*\)|--dangerously|gh pr merge|--auto|vercel|supabase db push' $W && fail "broad/merge/deploy permission" || true
grep -qE '^on:' $W && ! grep -qE 'pull_request_target|workflow_dispatch' $W || fail trigger
ok "owner guard, dedup, OAuth-only, no broad perms/merge/deploy"
# the `if:` must gate every run: steps use proceed output
[ "$(grep -c "steps.dispatch.outputs.proceed == 'true'" $W)" -ge 6 ] || fail "steps not gated on dispatch"
ok "post-claim steps gated"

# 3. templates are inert (no .github dir, only .template yaml) and secret-free
find . -name '*.yml' -o -name '*.yaml' | grep -q . && fail "active yaml present" || true
grep -rEn --exclude=verify.sh '(ghp_|github_pat_|sk-[A-Za-z0-9]{10,}|sk-ant-|eyJ[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN)' . && fail "secret-like string" || true
grep -rEn 'contentpilot|mandarin|dorai4vn' . | grep -v 'verify.sh\|README.md' && fail "project identifier leaked" || true
ok "inert + secret-free + sanitized"
# 4. adapter placeholders remain (not silently defaulted)
grep -q '<OWNER>' $W && grep -q '<ADAPTER' $W || fail placeholders
ok "placeholders present; adoption must replace them"
echo "ALL CHECKS PASSED"
