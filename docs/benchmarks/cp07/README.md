# CP07 mock benchmark (design §7)

Mock only: disposable PostgreSQL, publisher = a fixed 20 ms sleep inside the worker loop. No network, no model, no provider, no Production, no service-role. CP06/CP07 stay Off by default; the CP08 hook is the test `allow` stub inside the disposable database and is restored to DENY afterwards.
**No throughput SLO.** The only pass criteria are the invariants below; every number is measured by the harness from its raw logs (kept next to this file). Nothing here is extrapolated.

## Reproduce
```
bash scripts/test-db.sh                      # runs the benchmark after the CP07 concurrency suite (invariants asserted; each run prints one BENCH_RESULT {json} line)
CP07_BENCH_OUT=docs/benchmarks/cp07/raw-x TEST_DATABASE_URL=<disposable db after the SQL suites> bash tests/db/benchmark/cp07_bench.sh   # keeps raw TSV + environment.json
```
Knobs (defaults = the full matrix below): `CP07_BENCH_N` (100 jobs/run), `CP07_BENCH_CHANNELS` ("1 10 90"), `CP07_BENCH_WORKERS` ("1 2 4 8").
Files: `tests/db/benchmark/cp07_bench.sh` (workload + workers), `cp07_bench_stats.py` (metrics + invariants, stdlib only).

## Workload (design §7 mapping)
| Design §7 | Implemented |
|---|---|
| 1 / 10 / 90 channels (250/500 reserved for CP10) | 1 channel (HUB 1), 10 channels (5 in HUB 1 + 5 in HUB 2), 90 channels (3 HUBs x 30). Every channel has its own real CP06-pipeline story + active variant (no FK/trigger bypass). |
| 1–8 workers | 1, 2, 4, 8 workers = separate OS processes, one `psql` per RPC call, one lease per claim (`p_limit=1`). |
| queue of N jobs | N = 100 queued deliveries per run, spread round-robin over the channels (`repost_epoch` = round), oldest-first. |
| mock publisher with fixed latency | 20 ms `sleep` between `pq_begin_send` and `pq_finish_delivery`. |
| configured error distribution (429, 5xx, timeout, crash mid-`sending`) | by job number `i` (r = i·7919 mod 100): r<84 ok · <88 HTTP 429 · <92 HTTP 5xx · <96 timeout · else worker crash. Exactly 84/4/4/4/4 per 100 jobs. Faults hit the **first lease** of a job only; a later attempt succeeds. |
| 429 | `provider_429_rejects_telegram=1` in the disposable `pq_config` so a 429 is a retry (design default is OFF ⇒ `unknown`). Retry delay is the design's full jitter, floor 5 s, so a retried job may or may not be re-leased before the run ends (reported as `retry pending`). |
| 5xx, timeout | reported as `unknown` ⇒ `outcome_unknown` (design §4.5). |
| crash inside `sending` | the worker calls `pq_begin_send` and then never `finish`; `lease_sending_s=5` so the claim-side sweep settles it. The real `pg_terminate_backend` kill at every stage is C-7 (`cp07_queue.sh` 5d/5h), not repeated here. |
| defaults | in-flight ceilings left at design defaults (channel 1 / HUB 2 / platform 4), claim batch default, lease_leased 30 s. Token buckets are **benchmark-scaled** (channel 5 @10/s, bot 10 @20/s, platform 10 @12/s, full at start) so the 100-job runs finish; they are not the design defaults and not provider facts. |

Recovery run (1, `mix=recovery`): 10 channels, 4 workers, 20 jobs, leases 2 s; every 5th job is abandoned while `leased` (worker vanishes before `begin_send`), every 5th+1 crashes inside `sending`.

## Metrics (all computed by `cp07_bench_stats.py` from `jobs.tsv`, `claims.tsv`, `final.tsv`)
- **job/s**: jobs that went through `begin_send` (and, unless crashed, `finish`) ÷ wall time of the whole run. Includes one `psql` process spawn per RPC and the 5 s crash-sweep tail, so it is a harness-bound lower figure, not a database ceiling.
- **claim RPC ms** p50/p95/p99 (nearest rank): server-side `clock_timestamp()` difference around `pq_claim_deliveries`, only calls that leased a row (all-calls figures are in each `result.json`).
- **claim→finish ms**: worker wall time from claim return to finish return (includes spawn + 20 ms mock).
- **Jain fairness** (channels, HUBs): over the first min(C, N) first-time leases by claim end time; every channel/HUB has equal demand, so ideal round-robin gives each channel exactly one lease in that window (J = 1).
- **duplicate claims** = identical (delivery, fence) leased twice. **bucket violations** = leases that break `n ≤ capacity + refill·Δt` even under the most favourable placement of each debit inside its claim call (platform, channel, bot).
- **outcome_unknown vs injected**: deliveries ending `outcome_unknown` must equal the injected 5xx + timeout + crash count; **resend after outcome_unknown** = such a delivery with more than 1 mock call or attempt (must be 0). **mock calls** (begin_send successes) must equal `pq_delivery_attempts` rows.
- **recovery**: crash → `outcome_unknown` (updated_at − begin time); abandoned lease → next lease of the same job.
- **queue/table sizes**: row count, total and index bytes of every `pq_*` table at the end of each run (`sizes.json`).

## Results — PostgreSQL 18.7 on the Claude cloud runner (local run, NOT the PG17 CI run)
Environment (`raw-pg18-local/environment.json`): PostgreSQL 18.7, 4 vCPU, 16 GB RAM, Linux 7.0.0-1020-azure, bash 5.3, max_connections 100, shared_buffers 128MB, repo head `b028b8f` + this change set, 100 jobs/run, 2026-12-15. Single runs, no repetition, no confidence interval: treat differences between rows as noise-level unless large.

| channels | workers | wall s | job/s (begin→finish) | claim RPC p50/p95/p99 ms (leasing calls) | claim→finish p50/p95/p99 ms | Jain channels | Jain HUBs | sent | outcome_unknown (injected) | retry pending | crash→outcome_unknown p50 s |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 1 | 33.498 | 2.896 | 14.862 / 16.133 / 18.124 | 91.081 / 97.888 / 111.517 | 1.0 | 1.0 | 85 | 12 (12) | 3 | 5.003 |
| 1 | 2 | 32.784 | 2.989 | 14.358 / 17.224 / 21.083 | 91.427 / 100.82 / 115.143 | 1.0 | 1.0 | 86 | 12 (12) | 2 | 5.029 |
| 1 | 4 | 34.854 | 2.783 | 18.652 / 22.104 / 22.622 | 109.175 / 117.495 / 125.404 | 1.0 | 1.0 | 85 | 12 (12) | 3 | 5.008 |
| 1 | 8 | 41.788 | 2.345 | 24.407 / 42.789 / 52.634 | 179.046 / 204.632 / 213.245 | 1.0 | 1.0 | 86 | 12 (12) | 2 | 4.987 |
| 10 | 1 | 17.326 | 5.541 | 14.895 / 17.14 / 18.008 | 92.76 / 94.484 / 105.057 | 1.0 | 1.0 | 84 | 12 (12) | 4 | 5.011 |
| 10 | 2 | 14.346 | 6.761 | 15.566 / 22.232 / 28.121 | 94.031 / 101.469 / 102.566 | 1.0 | 1.0 | 85 | 12 (12) | 3 | 5.052 |
| 10 | 4 | 14.566 | 6.591 | 19.208 / 36.561 / 46.258 | 113.219 / 125.539 / 129.223 | 1.0 | 1.0 | 84 | 12 (12) | 4 | 5.014 |
| 10 | 8 | 16.054 | 6.042 | 34.211 / 63.903 / 71.195 | 177.865 / 212.191 / 238.796 | 1.0 | 1.0 | 85 | 12 (12) | 3 | 5.003 |
| 90 | 1 | 15.552 | 6.237 | 15.294 / 17.345 / 17.777 | 90.817 / 93.661 / 109.682 | 0.9783 | 0.9993 | 85 | 12 (12) | 3 | 5.009 |
| 90 | 2 | 11.363 | 8.448 | 16.089 / 21.365 / 26.192 | 94.488 / 101.176 / 107.486 | 0.9375 | 0.9934 | 84 | 12 (12) | 4 | 5.026 |
| 90 | 4 | 13.249 | 7.246 | 20.434 / 33.419 / 54.058 | 114.285 / 122.315 / 137.373 | 0.9375 | 0.9948 | 84 | 12 (12) | 4 | 5.01 |
| 90 | 8 | 13.23 | 7.256 | 31.064 / 72.598 / 87.432 | 172.875 / 222.439 / 256.578 | 1.0 | 1.0 | 84 | 12 (12) | 4 | 4.994 |

Recovery run: crash → `outcome_unknown` p50 2.002 s / max 2.059 s (n=4, lease_sending_s=2); abandoned `leased` job → re-leased p50 2.031 s / max 2.276 s (n=4, lease_leased_s=2); 16 sent + 4 outcome_unknown of 20, 0 duplicate claims, 0 resends.

Invariants in all 13 runs: 0 duplicate claims; 0 bucket violations (platform/channel/bot); outcome_unknown == injected (12 per run); 0 resends after outcome_unknown; mock calls == attempt rows; every job either settled or waiting for a ≥5 s retry. Table sizes after a run (90 channels, 8 workers): pq_deliveries 100 rows / 3.8 MB (3.6 MB index; mostly empty-page overhead), pq_delivery_attempts 100 / 254 KB, pq_leases 114 / 778 KB, pq_rate_buckets 186 / 721 KB, pq_audit_log 598 / 188 KB (cumulative across the suite).

### Reading the numbers honestly
- Throughput barely scales with workers because the design-default ceilings (platform 4, HUB 2, channel 1) and the per-RPC `psql` spawn dominate; 1 channel is serial by construction (channel in-flight 1). This is a property of this harness + defaults, not a capacity claim.
- Jain < 1 for 90 channels (0.94–0.98 at 1–4 workers) comes from the first-window sampling with concurrent leases and the injected faults, not from a starved channel (every run settled every job).
- The 5 s crash-sweep dominates `wall s` in small runs.
- Rate-bucket shortage deferral is covered exactly by P-8/4c–4e; in these runs the scaled buckets rarely bind, so the benchmark shows 0 violations, not a stress of the limiter.

## Not measured / limitations (no silent waiver)
- **PG17 CI numbers**: the exact-head CI job (PG17.12, mandatory `CP06_REQUIRE_PG=1`) prints the same `BENCH_RESULT` lines; they are recorded separately once that run exists. Until then PG17 benchmark figures are *not measured*.
- 250/500 channels (design: for CP10), network, real providers, real LLM, multi-node PG, long soak: not run. No production-like data volume.
- Fairness is measured with equal demand; asymmetric 1000-vs-10 HUB fairness (P-7) is asserted in `cp07_queue.sh` 4f/4j/4k/4l, not here.
- One run per cell; no warm-up discarding; the runner is shared cloud hardware.

## R-4 (FN12 legacy unchanged) — before/after
- DB: `tests/db/99za_cp07_r4_legacy_unchanged.sql` pins the fingerprints of `claim_social_deliveries(uuid,uuid[])`, `finish_social_delivery(uuid,uuid,text,text)`, `guard_delivery_claim()`, the `publish_deliveries` columns and triggers, taken on a scratch database built from **only the migrations older than CP07** (before) and asserted against the live catalog with CP07 applied (after). The two catalogs were also diffed directly on PG18 before pinning: identical. A mutated pin makes the test fail (checked).
- Code: `git diff origin/main...HEAD` touches no file under `src/` except the new `src/lib/queue-static-boundary.test.ts`; no `worker-*.test.ts`, no `tests/db/[1-8]*`/`9[0-9]*.sql` legacy test, no `package.json`, no workflow is modified. The only legacy test edit is the exact-allowlist update in `tests/db/20_content_management.sql` (adds the CP07 RPC names; equality kept).
- Legacy suites (`worker-*.test.ts` via `npm run check`, `tests/db/9x`) run green in the same CI job before the CP07 tests, see CI.
