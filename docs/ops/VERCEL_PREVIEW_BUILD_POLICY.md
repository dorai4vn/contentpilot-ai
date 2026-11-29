# Vercel preview build policy and Functions Storage notes (issue #59)

Status: proposal / reference. Nothing here changes Vercel settings.

## Current setting (owner-verified in the dashboard)

```
if [ "$VERCEL_ENV" = "production" ] || [ "$VERCEL_GIT_COMMIT_REF" = "main" ]; then exit 1; fi; case "$VERCEL_GIT_COMMIT_REF" in preview/*) exit 1;; *) exit 0;; esac
```

Exit 1 = build, exit 0 = skip. So: `main`/production always build; only `preview/*` branches get a preview; every other
branch (for example `claude/*`, `maintenance/*`) is skipped. GitHub CI (`npm run check`, DB tests) still runs for PR QC.
To get a real preview for a PR, push/rename it to a `preview/*` branch deliberately (on-demand, owner approved).

## Retention options (nothing is deleted by this repo)
Keep the newest N previews plus 3 production deployments; delete previews of closed PRs; delete previews older than 7 days.
Execute manually in the dashboard or with an owner-approved script.

## Measuring bundle size offline
```
npm run build
node scripts/trace-report.mjs                      # logical vs unique (realpath) bytes per route
node scripts/trace-isolate.mjs .next/server/app/api/cron/sports-news/route.js.nft.json /tmp/bundle
(cd /tmp/bundle && node "$OLDPWD/scripts/trace-smoke.mjs")   # ONNX session + sharp + transformers import from the bundle only
```
Logical totals, unique bytes and the Vercel-reported Functions Storage are three different quantities; never equate them.
`scripts/vercel-ignore-build.sh` is a documented alternative, not wired into `vercel.json`.
