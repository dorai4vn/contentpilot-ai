# FN11-D5 content pilot — INERT workflow template (DOCUMENTATION ONLY)

> **Status: PREPARED, NOT RUN, NOT ACTIVATED.** Real provider calls made: **0 / cap 5**. No PASS, no publish approval is implied.
> This file is deliberately **not** under `.github/workflows/`; nothing here executes. The Claude agent cannot and did not add workflows,
> read secrets, or dispatch anything. Numeric guard is untouched (D4f: `ungrounded_number` is advisory only).

## What the harness does (`src/lib/sports-news/fn11-pilot.ts`, opt-in runner `fn11-pilot.run.test.ts`)
- Selects **up to 5 distinct real stories** from the existing production RSS collection (`collectSportsNews`): summary ≥ 160 chars,
  title ≥ 15 chars, dedup by canonical URL and by same-event token similarity (≥ 0.5), round-robin over kinds
  (match / transfer / coach statement / injury / youth / other), newest first. If fewer qualify it reports fewer — it never invents stories.
- Reuses the **audit path** (`auditStory`): real `writeSportsDraft` (prompt, normalization, quality guard, advisory numeric warning),
  production image acquisition (RSS media → OG → Twitter → JSON-LD → lead), pinned local SigLIP + binary ACCEPT/REJECT QC, Wikimedia
  fallback only through the same validation, 1080×1080 crop. Every image candidate outcome is recorded. Crop failure ⇒ REJECT.
- **Budget gate (fail closed):** at most **5 provider attempts TOTAL**, counted *before* each request (failures count), SDK `maxRetries: 0`,
  systemic auth/quota failure halts further attempts, no scoring calls, no image-AI calls. Without `FN11_D5_BUDGET_APPROVAL=APPROVE_FN11_D5_MAX_5_CAPTION_CALLS`
  or without credentials ⇒ `BLOCKED`, zero calls. Default/offline mode = synthetic SDK fixtures in unit tests only (labelled synthetic).
- **No DB / send / mode access:** imports no Supabase, Telegram, social, dispatch, worker, delivery or automation-mode module (source-scan test).
- **Report** (`fn11-d5-pilot-report.json` + `preview-N.jpg` of ACCEPTED images only): per story — source name/URL/published time, caption title+body,
  body word count, length band (50–80 / 80–110 / 110–140 / 140–170, informational), total UTF-16 length vs 1000 and 1024, emoji list/count/mid-paragraph flag,
  warnings, image ACCEPT/REJECT, method, image URL, sha256, size, preview file + sha256, all candidate outcomes, latency, usage tokens, cost = unknown.
  `humanReview.image/editorial = pending_human` always. `candidateForHumanReview` = caption generated AND image ACCEPT; **never** "publishable".
  Image-rejected posts are never candidates.
- Limitations: image rights are **not verified** (owner decision: no license module) — provenance only; Commons license text is not yet forwarded
  into the pilot report; length targets are informational, not pass/fail; semantic/factual quality needs human review.

## Proposed workflow (owner to review and add; NOT active)
```yaml
name: fn11-d5-pilot
on:
  workflow_dispatch:
    inputs:
      commit_sha: { description: "Exact 40-char reviewed SHA", required: true }
      budget_ack: { description: "Type APPROVE_FN11_D5_MAX_5_CAPTION_CALLS", required: true }
concurrency: { group: fn11-d5-pilot, cancel-in-progress: false }
permissions: { contents: read }
jobs:
  pilot:
    if: github.actor == 'dorai4vn' && inputs.budget_ack == 'APPROVE_FN11_D5_MAX_5_CAPTION_CALLS'
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@<pinned-sha>
        with: { ref: "${{ inputs.commit_sha }}", persist-credentials: false, fetch-depth: 1 }
      - run: test "$(git rev-parse HEAD)" = "${{ inputs.commit_sha }}"
      - uses: actions/setup-node@<pinned-sha>
        with: { node-version: 22, cache: npm }
      - run: npm ci
      - run: npx vitest run src/lib/sports-news/fn11-pilot.test.ts src/lib/sports-news/fn11-audit.test.ts src/lib/sports-news/fn11-audit.sdk.test.ts   # no secrets
      - name: Pilot (only step with secrets; max 5 provider calls)
        env:
          OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
          OPENAI_MODEL: ${{ secrets.OPENAI_MODEL }}
          FN11_D5_BUDGET_APPROVAL: ${{ inputs.budget_ack }}
          FN11_D5_PILOT_OUT: ${{ runner.temp }}/fn11-d5
        run: npx vitest run src/lib/sports-news/fn11-pilot.run.test.ts
      - uses: actions/upload-artifact@<pinned-sha>
        if: always()
        with: { name: fn11-d5-pilot, path: "${{ runner.temp }}/fn11-d5", retention-days: 14, if-no-files-found: warn }
```
Controls: owner-only actor, exact reviewed SHA verified, `contents: read`, `persist-credentials: false`, secrets only in the last test step
(after install and offline tests), no agent step, no `pull_request_target`, 30-min timeout, artifact = sanitized report + preview JPEGs only.
Do **not** pass Supabase/Telegram/Vercel secrets. The artifact contains news text + public images: review before sharing.

## Exact future activation (requires separate owner approval of the 5-call budget; NOT to be run now)
1. Owner reviews this commit and adds the workflow above (alone) to the default branch (dispatch only lists workflows on the default branch;
   the run itself checks out `commit_sha`, so FN11 code need not be merged).
2. `gh workflow run fn11-d5-pilot.yml -f commit_sha=<reviewed 40-char SHA> -f budget_ack=APPROVE_FN11_D5_MAX_5_CAPTION_CALLS`
3. Local equivalent in an isolated checkout (owner-supplied env, never committed):
   `FN11_D5_PILOT_OUT=/tmp/fn11-d5 FN11_D5_BUDGET_APPROVAL=APPROVE_FN11_D5_MAX_5_CAPTION_CALLS npx vitest run src/lib/sports-news/fn11-pilot.run.test.ts`
4. Expected spend ≤ 5 chat completions (`max_completion_tokens` as in `editor.ts`); tokens reported if returned, USD unknown.
5. Afterwards remove the workflow/secrets if no longer needed. Human visual + editorial review of the artifact is required before any decision.
