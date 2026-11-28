# FN11-D — proposed isolated audit workflow (DOCUMENTATION ONLY)

> This file is **not** under `.github/workflows/`. Nothing here is executable until the owner reviews it and adds it
> themselves. The Claude agent did not (and cannot) change workflows, secrets or permissions.
> Status of FN11-D: **harness prepared; D audit NOT RUN; no PASS claimed.** 0 provider calls made so far.

## What the harness is
`src/lib/sports-news/fn11-audit.ts` + opt-in runner `fn11-audit.run.test.ts` (skipped unless `FN11_D_AUDIT_OUT` is set).
- Reuses production `writeSportsDraft` (prompt → `normalizeSportsCaption` → `validateSportsCaption` guard),
  `findSourceSportsPhoto` / `acquireSourceImage` (SSRF-safe fetch, pinned local SigLIP, binary accept/reject, 5-candidate/90 s budget),
  Wikimedia fallback via `validateFallbackPhoto`, and the 1080×1080 `squareSportsPhoto`.
- Imports no Supabase/Telegram/social/dispatch/worker code (source-scan unit test enforces it). Output = one sanitized JSON report.
- Provider cap: **20 attempts total**, counted *before* each request (failures count), SDK `maxRetries: 0`, clamped even if a larger cap is requested.
  Missing `OPENAI_API_KEY`/`OPENAI_MODEL` ⇒ `BLOCKED` report, zero calls, failing exit. Nothing is mocked in the real run.
- Per story the report holds: kind, source, URL, excerpt (≤300 chars), caption status/guard reason/exact title+body, format heuristics
  (length vs 1024, emoji count/placement, repeated openings), every image candidate outcome, accepted image URL/sha256/method/size/crop flag,
  latency, `wouldPublish` (dry-run verdict only). Image relevance and factual fidelity are marked **pending human review**; tokens are
  recorded when the API returns usage, cost is reported as **unknown**.
- Reads live public RSS/article pages (read-only HTTP GET). Needs network + a one-off SigLIP model download (cached in the runner).

## Proposed workflow (owner to review and add)
```yaml
name: fn11-d-audit
on:
  workflow_dispatch:
    inputs:
      commit_sha:
        description: "Exact 40-char SHA of the reviewed FN11 commit"
        required: true
concurrency: { group: fn11-d-audit, cancel-in-progress: false }
permissions: { contents: read }          # nothing else; no id-token, no pull-requests
jobs:
  audit:
    if: github.actor == 'dorai4vn'        # owner-only
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@<pinned-sha>
        with: { ref: ${{ inputs.commit_sha }}, persist-credentials: false, fetch-depth: 1 }
      - name: Verify exact reviewed commit
        run: test "$(git rev-parse HEAD)" = "${{ inputs.commit_sha }}"
      - uses: actions/setup-node@<pinned-sha>
        with: { node-version: 22, cache: npm }
      - run: npm ci --ignore-scripts=false          # no secrets in this step
      - run: npx vitest run src/lib/sports-news/fn11-audit.test.ts   # cap / no-write tests, no secrets
      - name: Real audit (only step with secrets)
        env:
          OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
          OPENAI_MODEL: ${{ secrets.OPENAI_MODEL }}
          FN11_D_AUDIT_OUT: ${{ runner.temp }}/fn11-d
        run: npx vitest run src/lib/sports-news/fn11-audit.run.test.ts
      - uses: actions/upload-artifact@<pinned-sha>
        if: always()
        with: { name: fn11-d-report, path: "${{ runner.temp }}/fn11-d/fn11-d-report.json", retention-days: 14, if-no-files-found: warn }
```
Controls: secrets only in the final step (after install + tests); no Claude/agent step; the code is a reviewed exact commit (not a PR head
from a fork, no `pull_request_target`); `contents: read`; `persist-credentials: false`; 30-min timeout; the artifact is only the sanitized JSON
(the report never contains keys, headers, error messages or image bytes). Use an environment with required reviewers if the owner wants a second gate.
Do **not** pass `SUPABASE_*`, Telegram or Vercel secrets — the harness neither needs nor reads them.

## Triggering without merging FN11 into production `main`
`workflow_dispatch` only lists/runs a workflow file that exists on the **default branch**, but the run may use `--ref <branch>`; the
workflow file executed is the one on that ref. Options:
1. **Owner adds the workflow file to `main` alone** (tiny, reviewed PR containing only the workflow, no FN11 code). It then dispatches with
   `commit_sha` = the FN11 SHA and checks that commit out (the `ref:` input above). `main` application code stays untouched and nothing deploys
   (the workflow isn't a Vercel path). The workflow file on main does not execute FN11 code with elevated rights beyond the single secret step.
2. Or, on a **fork/scratch branch** with the same file, `gh workflow run fn11-d-audit.yml --ref <that-branch> -f commit_sha=<sha>`
   (still requires the file on the default branch for the first registration).
Either way the SHA verification step ensures exactly the reviewed commit runs. Remove the workflow (or the secrets) afterwards.

## Cost / limits (estimates, not measurements)
≤20 chat completions with `max_completion_tokens: 1100`; per-run token use and cost are logged in the report only if the API returns usage; USD cost is not computed.
Actions minutes: npm install + SigLIP download + ≤20 stories × (≤90 s image budget) ≈ up to ~30 min worst case; typically far less (unmeasured).
