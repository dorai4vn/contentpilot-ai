# FN11 FINAL QC report

Baseline: `5e75b8f12f7ff642d5454a6e4d6034ae5c687c48` (D5e), fast-forward of `main` @ `bc17167`; branch `claude/issue-50-20261129-0722`. No code changes were needed.

## Executed (actual, disposable environment)
| Gate | Result |
|---|---|
| `npm run check` (lint + typecheck + vitest + build), Node v22.23.5 | exit 0; lint 0 errors / 3 warnings; **1324 passed, 3 skipped** (79 files, 76 passed + 3 skipped files) |
| DB: `scripts/test-db.sh` on **PostgreSQL 17.12** (`postgres:17.12` container, UTF8/C.UTF-8) | exit 0; all 22 migrations in order incl. `20261128210000` + `20261128220000`; 14 SQL files; **739 `ok -` assertions**, no failure; 4 concurrency suites pass. `20_content_management.sql` passes (earlier :395 issue not reproduced) |
| FN11 DB coverage (`95_rss_image_guard.sql` + `concurrency/image_guard.sh`) | evidence binding to exact bytes/hash, stale version/policy, byte swap after QC, spoofed metadata, Auto/Semi/retry blocked without quota use or stuck claim, legacy rows stay queued, worker-only RPC grants, cross-workspace, anon, non-RSS exempt, bounded skip log + 30-day purge, concurrent claim |
| 7 E2E suites vs local Supabase + `next start` (fake OpenAI base URL, no real providers/Telegram) | all pass: smoke 11, content 56, agent-ui 45, approval-ui 57, bulk-approval 44, profiles 22, automation-qa 65 (= 300 checks) |
| Local SigLIP runtime smoke (`scripts/fn11-runtime-smoke.mjs`, synthetic image, pinned revision) | first run (incl. model download) load 1.5 s, infer 0.28 s, peak RSS 801 MB; second (cache warm) load 0.8 s, infer 0.30 s, peak RSS 788 MB |
| Build tracing | `.nft.json` for `/api/cron/sports-news` includes `libonnxruntime.so.1*`; native dir 43 MB |

Playwright was installed outside the repo (`/tmp`, `NODE_PATH`) because it is not a repo dependency.

## NOT executed / residual limitations
- **Real Vercel preview runtime smoke: NOT RUN** (no deploy allowed). Local tracing + local CPU smoke only; Vercel memory/timeouts/`/tmp` cache are unverified. 
- **Image coverage 3/5 = 60% < 80% target** (D5d pilot): accepted as residual limitation by owner, not PASS.
- No live provider/Telegram/production DB/migration. Visual QC by a human not performed here.
- 3 vitest tests are skipped (live/bench opt-in suites).
- Full QC is therefore **not declared PASS**: the Vercel preview smoke and image-recall gate remain open.

## Migration order / rollback
Apply in filename order; FN11 adds `20261128210000_rss_image_evidence_guard.sql` then `20261128220000_rss_image_evidence_binding.sql` (additive; no backfill marks old images accepted, so legacy queued RSS rows stay queued but unclaimable until re-attested). Rollback: deploy the previous app first (it ignores the new tables), then drop the new guard functions/tables in reverse order; claim RPC restoration needs the prior definition from `20261128180000`. Take a DB backup before applying.

## Isolated preview smoke plan (for later, owner-run)
1. Vercel Preview from this branch with a **separate** disposable Supabase project, dummy `OPENAI_*`, no Telegram token, `CRON_SECRET` preview-only, sports mode Off.
2. Hit `/api/health`; invoke the worker route manually with the preview secret against a seeded fixture feed (no production cron).
3. Check: no `ERR_DLOPEN_FAILED`, model download to `/tmp` succeeds, cold/warm latency and memory in function logs, within `maxDuration`; image QC rejects fail closed when model is unavailable.
4. Verify no outbound send and no production env vars in the preview.

## Release checklist
- [ ] Vercel preview smoke executed and recorded
- [ ] Image coverage target decision (60% vs 80%) signed off
- [ ] PR reviewed, CI (PG17.12) green on the merge commit
- [ ] Backup, then migrations in order, then deploy
- [ ] Mode stays Off until owner enables
