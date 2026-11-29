# FN11 FINAL QC-C — Vercel runtime smoke (preparation only)

**Status: Vercel runtime NOT RUN. Nothing here was deployed. Do not claim Vercel runtime PASS until the requests below are executed on a real deployment.**

## What was added (smoke branch only — never merge to `main`)
- `GET /api/smoke/siglip` (`src/app/api/smoke/siglip/route.ts`, `maxDuration = 180`, Node runtime) → `src/lib/sports-news/runtime-smoke.ts`.
- It calls the **production** `localSigLipScorer` (pinned `Xenova/siglip-base-patch16-224@4649052`, q8, cache `SPORTS_IMAGE_MODEL_CACHE` or `/tmp/contentpilot-siglip`) twice on one fixed deterministic synthetic JPEG, then the production `validateImageRelevance` (crop + provenance + decision rule). No DB/worker/Telegram/OpenAI imports; no request inputs are read.
- `next.config.ts`: the same `onnxruntime-node/bin/napi-v3/linux/x64/**` tracing include for the smoke route as for `/api/cron/sports-news` (shared constant). `runtime-config.test.ts` now expects exactly these two keys.
- Gate (`smokeGate`): default-disabled (404) unless `FN11_SMOKE_ENABLE=1`; `VERCEL_ENV` must be `preview` (403 otherwise, including production); refuses (403 `env_not_isolated`) if any env **name** matching Supabase/Postgres/DATABASE_URL/OPENAI/TELEGRAM/CRON_SECRET/SPORTS_NEWS_ is present (values are never read or printed); requires `FN11_SMOKE_TOKEN` (>=16 chars, constant-time Bearer compare).

## Response fields
`status` (`RUNTIME_OK`|`RUNTIME_FAILED`), `instance` (`id`, `requestNumber`, `warmInstance`, `modelLoadedBeforeRequest`, `uptimeS` — a new instance has a new `id` and `requestNumber:1`), `timings` (`firstCallMs` = load [+download if cache empty] + infer, `secondCallMs` = pure infer, `estLoadMs`), `cache.before/after` (exists/files/MB), `memory` (RSS before/after, peak RSS), `runtime` (node/platform/arch/region), `scores.finite`, `qc` (binary `accept`/`reject` + reason), `error` (allowlisted `name`/`code`/truncated message, e.g. `ERR_DLOPEN_FAILED`).
The synthetic image is not football: a `reject` (`low_football_score`) is the **expected** result. Failure = `model_unavailable|model_error|model_timeout` or `error != null`.

## Deploy settings (separate Vercel project — NO production env, NO linked DB)
1. New Vercel project from this smoke branch (not the production project; Root Directory `.`; Node 22; Framework Next.js; default `next build`).
2. Environment variables, **Preview scope only**: `FN11_SMOKE_ENABLE=1`, `FN11_SMOKE_TOKEN=<random 32+ chars, smoke-only>`. Nothing else. Do not link Supabase or other integrations; do not copy production vars; leave `CRON_SECRET` unset. The repo has no `vercel.json`/crons.
3. Keep Deployment Protection (Vercel Authentication) ON; use a protection-bypass header/share link for the requests. Record the plan's function memory limit (local peak was ~850 MB RSS; a lower limit is the failure to look for).
4. Deploy a Preview of the exact SHA reported in the PR.

## HTTP smoke requests (against the Preview URL)
```
# 0) gate: expect 401 (token missing); on a deployment without FN11_SMOKE_ENABLE expect 404
curl -s -o /dev/null -w "%{http_code}\n" "$URL/api/smoke/siglip"
# 1) NEW instance, empty /tmp: model download + load
curl -s -H "Authorization: Bearer $FN11_SMOKE_TOKEN" "$URL/api/smoke/siglip"
# 2) immediately again: expect same instance.id, warmInstance:true, estLoadMs ~0
curl -s -H "Authorization: Bearer $FN11_SMOKE_TOKEN" "$URL/api/smoke/siglip"
# 3) after >15 min idle (or a redeploy): expect a NEW instance.id; record whether cache.before.exists is true (/tmp reused) or false (re-download)
```
Record from each: `status`, `instance`, `timings`, `memory`, `cache`, `error`, HTTP latency, and Vercel function logs for OOM/timeouts. Optional: 3 parallel requests → note instance ids and any `model_busy`.

## Cleanup
Delete the smoke Vercel project (or at least the Preview deployment and the two env vars), revoke the bypass link, delete the smoke branch. Never promote it; never merge it.

## Local evidence (not Vercel)
- `next build` trace for **both** `/api/smoke/siglip` and `/api/cron/sports-news` includes `libonnxruntime.so.1`, `libonnxruntime.so.1.21.0`, `libonnxruntime_providers_shared.so`, `onnxruntime_binding.node` (linux/x64).
- `next start` with a scrubbed env (only the 3 smoke vars, no Supabase): unauthenticated → 401. Authenticated request 1 (empty cache, real model download): `RUNTIME_OK`, firstCall 1746 ms, secondCall 424 ms, est. load 1322 ms, RSS 166→854 MB (peak 834), cache 5 files / 213 MB. Request 2: same instance, `warmInstance:true`, 393/406 ms, peak 846 MB. QC `reject low_football_score` (expected for a synthetic image).
- This ran on a GitHub Actions runner (x64, Node 22.23.5), **not Vercel**: Vercel memory, `/tmp` persistence, cold start and timeout behaviour are unverified.
