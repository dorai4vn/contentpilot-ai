# CP07 Publishing Queue & Delivery Workers — acceptance checklist (DRAFT)

Status: **draft for independent coordinator QC. No acceptance is claimed.** CP06 and CP07 stay OFF (no hub is enabled in any real
environment); no merge, deploy, activation, live provider call, credential or service-role use. CP08 (`pq_send_authorization`) and
provider evidence E/F are fail-closed DENY stubs, so no real send is possible.

Evidence rule: "CI" means the PG17.12 job with `CP06_REQUIRE_PG=1` on the exact PR head. Local PG is not available in the cloud
session that edits this file; read the exact-head CI log, not this table, as proof. This table maps design
`docs/architecture/CP07_PUBLISHING_QUEUE_AND_DELIVERY_WORKERS.md` §8 IDs to tests; it records no pass/fail.

Legend: **COVERED** = a named test asserts it; **PARTIAL** = part asserted, gap stated; **OPEN** = no automated test yet;
**DEFERRED** = intentionally outside this PR (design §10 activation gates / CP08).

Test names: `99u`/`99v`/`99w` = `tests/db/99{u,v,w}_cp07_*.sql` (section letter + number is the assertion label);
`conc N` = `tests/db/concurrency/cp07_queue.sh` step N; `rb` = `tests/db/rollback/cp0{4,5,6,7}_rollback.sh`.

## Positive (P)
| AC | Status | Evidence |
|---|---|---|
| P-1 enqueue -> 1 `held`, idempotent | COVERED | 99v B11, B12, B13; conc 2 (4 parallel enqueues) |
| P-2 allow hook -> queued/leased/sending/sent, fence up, 1 attempt, `external_post_id` only on sent | COVERED | 99v D; 99u E (external_post_id guard) |
| P-3 generation and delivery independent, separate pools | PARTIAL | 99v M (separate principal/envelope); no explicit "delivery claim unaffected while generation queue is full" assertion |
| P-4 429 retry (flag), jitter bounds, >=1000 samples, retry-after, exhaustion -> dead + DLQ | COVERED (this batch, unrun until CI) | 99v N3 (flag off => unknown), N4/N5 (retry-after), **P4a-P4g (1000 samples x attempt 1 and 4, bounds + spread)**, G9 (exhaustion -> dead + DLQ), N6/N7 |
| P-5 expired `leased` -> `queued`, no attempt, other worker claims | COVERED | 99v E |
| P-6 late success on `outcome_unknown` -> `reconciled_sent`, 0 extra calls | COVERED | 99v E15, F4 |
| P-7 fairness 1000-job HUB vs 10-job HUB, small HUB served within K claims | MET (local PG18; exact-head CI pending) | conc 4g: 1000 older HUB A rows vs 10 HUB C rows, p_limit=1, K=2 (first HUB C lease at claim 2, all 10 served in 20 claims). conc 4j (B.1): **520 eligible channels** in HUB E (one due row each, all older) vs HUB C: HUB C first served at claim 2 (K=2), all 3 rows within 12 claims, HUB E 9 served. R5, R6, R7, 4f remain. Two real starvation defects found+fixed: (1) global-oldest shortlist vs 1000-row channel (capped per channel, 3x batch); (2) B.1: with >500 eligible channels in ONE HUB the global-oldest 500 cut dropped HUB C entirely (reproduced: HUB C never served in 12 claims before the fix; it only entered once HUB E fell below 500 rows). Fix: the 500-row cut is taken in per-HUB age rank (`hr`), so each HUB's oldest rows enter first |
| P-8 empty bucket -> delayed, no attempt, 0 over-bucket calls | COVERED | 99v R1-R4; conc 4c, 4e |

## Negative (N)
| AC | Status | Evidence |
|---|---|---|
| N-1 `sending` lease expiry -> `outcome_unknown`, no requeue, even after +24h | PARTIAL | 99v E (expiry -> unknown, no requeue); 99w A5/A5b-d (24h from `unknown_since` -> `needs_manual`, still no requeue); "mock counts 0 sends" is structural (no send path exists), no explicit mock counter |
| N-2 reconcile needs `E AND (S OR F)`; each combination; member refused | COVERED | 99v R (fail closed), E/F combination block (stubs replaced in disposable DB), S1-S6 |
| N-3 revision change after sending refused (`pq_supersede_revision`), unique epoch key | **MET locally; exact-head CI pending** | migration `20261213120000_cp07_queue_supersede.sql`; 99y Y2-Y5 (queued/leased -> held on the new revision, idempotent, sending/outcome_unknown/sent refused with every fact and open attempt untouched, 0 new job, fail-closed without handoff); 99u E (unique epoch key) |
| N-4 enqueue refusals one by one | COVERED | 99v B2-B9, B14 (inactive variant, non-qc_pass, disabled channel, no active credential, no valid image, unknown revision, other-HUB variant); I2 stale `credential_version` at claim |
| N-5 stale token/fence | COVERED | 99v D, K; conc 4 |
| N-6 CP08 stub denies `begin_send` | COVERED | 99v D (deny), J3 (stub restored); 99u B |
| N-7 Off -> `feature_disabled`, class S still settles | COVERED | 99u A; 99v H; conc 3a, 3b |
| N-8 grants, RLS, no credential/body strings | PARTIAL | 99u A-C, F (RLS, viewer), 99v A0/A (grants), DLQ `final_state` has no lease material (G2); no dedicated string-scan of credentials/body across attempts/DLQ/log |
| N-9 401 -> dead, 4xx no retry, one channel does not change another | PARTIAL | 99v G1, N8 (dead + DLQ, no retry); cross-channel isolation chaos (AC10) **OPEN** |
| N-10 queue full, hard-cap parameters | COVERED | 99v B1; 99u D (config hard caps); conc 1, 1c |
| N-11 static boundary (no imports, FN12 untouched, `package.json` unchanged) | PARTIAL | enforced by `npm run check` / review of the diff (no `src/` or `package.json` change in this PR); no dedicated static test **OPEN** |
| N-12 zombie / requeue-then-late-success | COVERED | 99v E, F, S (both settlement orders); conc 4 |
| N-13 principal boundary, column grants | COVERED | 99u C1-C14 (principals, `pq_leases`, `pq_delivery_workers`, tombstones); 99v A, M0a/M0b |
| N-14 FK restrict, composite FK, supersede keeps old revision | PARTIAL | 99u E, G, H, I (composite FKs, mismatched scope refused); revision RESTRICT on `cv_variant_revisions` delete not asserted by name |
| N-15 retention then enqueue -> `already_sent`; nobody deletes tombstones | COVERED | 99v B10; 99w C (C7, C11); 99u I2-I4; conc 5b |
| N-16 cancel vs begin_send both orders | COVERED | 99v L; conc 4b (6 rounds, both orders) |
| N-17 classifier (TLS/reset/timeout -> unknown, connect-fail retry, 429 flag), wrong token -> `stale_lease` | COVERED | 99v N1-N8, K, E |
| N-18 generation `running` expiry -> `outcome_unknown`; DLQ XOR; retention order | PARTIAL | 99v M (generation lifecycle, CP06 owns settlement); 99u H (DLQ XOR + composite FK); retention ordering via 99w C |

## Concurrency (C) — design asks N parallel sessions, >=200 rounds per case
| AC | Status | Evidence / gap |
|---|---|---|
| C-1 2..16 workers claim, 0 duplicate | MET for 16 workers incl. default platform ceiling 4 (local PG18; exact-head CI pending) but the >=200-round sweep is C-8 | conc 4h: 16 sessions released at once from one holder; (a) one claim each, (b) 60 jobs over 3 channels/2 HUBs claimed+cancelled exactly once, 0 duplicate, total = jobs, no deadlock; also 4d, 4f, 5. The >=200 rounds sweep is C-8 (**OPEN**) |
| C-2 `begin_send` vs Off | COVERED (few rounds) | conc 3a, 3b; not 200 rounds |
| C-3 supersede vs begin_send | **MET locally; exact-head CI pending** | conc 4s: 6 rounds, both queue orders behind one delivery row lock, the pointer already moved: the old revision is never sent (begin_send first => its own H1 holds it `h1_stale`, then supersede moves it; supersede first => begin_send `CP710`); 0 attempts, 0 second job; plus "begin_send committed first" => supersede answers `refused`, sending/revision/attempt untouched; 99y Y3c old token cannot begin_send |
| C-3b CP06 activate vs begin_send/claim | PARTIAL | 99v I (sequential H1 re-read, `held(h1_stale)`); no concurrent race |
| C-4 parallel enqueue same key -> 1 row | COVERED | conc 2 |
| C-5 expire vs finish at lease edge | PARTIAL | conc 4 (live finish vs stale finish), 99v E; edge-of-lease race with deterministic outcome **OPEN** as a named multi-session test |
| C-6 bucket under load, no overdraw | COVERED | conc 4c, 4e, 5 |
| C-7 kill worker at each stage | **MET locally (exact-head CI pending)** | conc 5d: real sessions killed with `pg_terminate_backend` while inside their statement at 5 stages: (1) leased after committed claim -> expiry requeues, 0 attempts, re-claim with newer fence; (2) inside an uncommitted `pq_begin_send` -> rolled back, leased/0 attempts; (3) after committed `begin_send` -> `outcome_unknown`, not claimable, exactly 1 attempt; (4) inside an uncommitted `pq_finish_delivery` -> rolled back to `sending`, then `outcome_unknown`; (5) late success after the kill -> `reconciled_sent`, still 1 attempt. Mock only: no send path exists, so "duplicate external effect" = attempts/external ids, asserted 0 extra |
| C-8 lock order, >=200 rounds, 0 deadlock | **MET locally for the 8 RPCs named by the design; exact-head CI pending** | conc 5e: 200 rounds x 7 sessions (3 workers claim+begin_send+finish+expire, canceller, `set_pq_hub_enabled` toggler, enqueue+heartbeat+`pq_supersede_revision` session, pointer-flipper session) on 240 queued rows, 0 deadlock; invariants: external ids = settled sends, no cancelled row with an external id, no double send, channel in-flight ceiling, no sender changed revision. The static lock-order check (N-11) stays OPEN. |
| C-9 in-flight ceilings under 16 workers | MET (local PG18; exact-head CI pending) | conc 4h: 16 simultaneous workers, 3 channels: exactly 3 leases (channel<=1, HUB<=2); with `inflight_platform`=2 exactly 2. conc 4i (B.1): DEFAULT platform ceiling (asserted: no `inflight_*` override), 5 eligible channels in 3 HUBs (HUB 2, HUB D 2, HUB C 1), 16 simultaneous workers => exactly 4 distinct leases, 4 leased rows on 4 channels, HUB<=2; the 5th row stays queued, undelayed, attempt_count 0, its channel/HUB have nothing in flight and its channel/bot/platform buckets hold tokens (blocked by the platform ceiling alone); capacity recovery: one lease cancelled => next claim leases exactly the 5th, in flight back at 4 |
| C-10 retention vs enqueue | COVERED | conc 5b (4 rounds, alternating start order) |

## Rollback (R)
| AC | Status | Evidence |
|---|---|---|
| R-1 down removes `pq_*`, CP04/05/06 + FN12 stay green, reapply green | COVERED | `cp07_rollback.sh`, `cp04/05/06_rollback.sh` (CI) |
| R-2 CP07 down before CP06; CP06 down blocked while rows exist | COVERED | `cp07_rollback.sh` |
| R-3 data loss documented, disposable only | COVERED (docs) | down scripts header + HANDOFF |
| R-4 FN12 legacy unchanged | PARTIAL | legacy allowlist assertion in `20_content_management.sql` and the existing `tests/db/9x`/`worker-*.test.ts` run in `npm run check` / CI; no FN12 file touched |

## Design §7 mock benchmark
| Item | Status |
|---|---|
| Mock-only run, no network | PARTIAL: conc step 7 (120 deliveries, 2 channels, CP08 hook = test allow), asserts invariants, rate informational |
| Scenarios 1/10/90 channels, 1-8 workers, 429/5xx/timeout/crash mix | **OPEN** |
| Metrics: p50/p95/p99 claim latency, Jain fairness, recovery time after kill, table sizes | **OPEN** |
| Report under `docs/benchmarks/cp07/` | **OPEN** (directory does not exist) |
| Pass = invariants, not throughput; no throughput SLO | by design |

## Known gaps / not claimed (DEFERRED)
- CP08 send authorization, real provider adapters, provider rate numbers (channel 2 burst/1 per 3 s, bot 5/5 s, platform 8/4 s are
  provisional [U]) and E/F verification do not exist: reconcile `requeue` is always refused today. Activation gates (design §10, #118)
  are not addressed here.
- `connect_failed` is a worker observation (trust boundary = the dedicated worker principal); the DB cannot verify it.
- Shortlist bound of 500 rows (assessment, B.1): the design (§6 claim step 1, N-H1) gives NO numeric bound; 500 is an implementation choice. Now: per channel at most 3x batch oldest due rows, ineligible rows (ceiling reached / bucket missing) filtered out, then the cut to 500 in per-HUB age rank. Verified by conc 4g (1000 vs 10 rows) and 4j (520 eligible channels vs 1). Residual limitation (not waived): INSIDE one HUB with >500 leasable channels a due row beyond the cut waits for older rows of that HUB (FIFO within the HUB, bounded by that HUB's backlog, not starved across HUBs); a per-channel round-robin inside a HUB was not added (no design requirement found). OPEN for coordinator judgement
- C-1/C-9: default platform ceiling 4 now exercised (conc 4i). The >=200-round C-8 sweep is tracked separately.
- Independent coordinator QC and Owner GO are still required before any merge; activation is a separate decision.
