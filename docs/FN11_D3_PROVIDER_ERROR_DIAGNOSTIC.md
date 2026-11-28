# FN11-D3 — Provider error diagnostic (offline only)

Evidence: audit run 46195166194 — 20/20 attempts, 0 successes, every error `name` = "Error", 113–225 ms, no tokens.

## Findings (reproduced offline with the real `openai@7.62.0` SDK + injected synthetic `fetch`, dummy key, no network)
- **Detached `this` hypothesis: REJECTED.** The old wrapper called an extracted `create`; with SDK 7.62.0 this still reaches `fetch` and parses a synthetic success. The wrapper now calls through the original object path anyway (no behaviour dependence on SDK internals).
- **Real defect found: opaque diagnostics.** SDK errors never set `error.name` (always `"Error"`); the class is only on `constructor.name` (`AuthenticationError`, `RateLimitError`, ...). The old report therefore could not tell 401/403/404/429/400/network apart. 113–225 ms is consistent with a fast **HTTP error response** (not a timeout), but the exact status/code of run 46195166194 is **unknown / not provable offline**. Candidates: 401 bad key, 404/400 model name or unsupported parameter, 429 insufficient_quota.
- Local parse/guard failures after a successful provider call are now `local_error` / `guard_rejected`, never reported as provider errors.

## Changes (harness only; production caption path untouched)
- `classifyProviderError`: stage, SDK class (allowlist), HTTP status, provider code (allowlist), category, systemic flag. Never message/headers/body/key.
- Systemic failure (401/403/404/quota) halts after the first attempt; 3 identical consecutive failures also halt. Remaining stories get `halted`; image audit (no cost) still runs.
- `runAudit` status is `COMPLETE` only with >=1 article and >=1 provider success; otherwise `INCOMPLETE` + `incompleteReasons`. Partial results always returned/persisted.
- Report records `checkedOutCommit` (`git rev-parse HEAD`) and `workflowCommit` (`GITHUB_SHA`) separately.
- Tests: `fn11-audit.sdk.test.ts` (401/403/404/429 quota+rate/400/500/timeout/connection/local errors, cap=20, no retries, halt).

## Next (needs separate owner authorization)
Optional minimal **one-call** live probe (1 of a fresh budget) returning only the safe fields above, to learn the real status/code. Not run here.
