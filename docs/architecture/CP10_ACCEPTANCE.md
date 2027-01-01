# CP10 Stage E: IC evidence review (Stage D stress ladder + fault matrix)

Stage E of `CP10_DESIGN.md` §9 and §11.7: an independent review of the Stage D evidence, followed by the Owner's decision. This document adds no code, migration, workflow or CI change. **Live = NO-GO.** FQ-7 (#182) is still a pre-live blocker.

## 1. What was tested

- **Harness under test:** PR #201 at exact head `f18077f09ddb7eec3f66055649df650b09c32857`, squash-merged as `f5488aa`.
- **Workflow:** `cp10-stage-d-pg17.yml`, dispatched by the Owner from `main` at `6084523` (rung list includes `r50_hot`, #227).
- **Database:** a disposable PG17 cluster per run, built with the Supabase shim and every migration. The workflow requires the PR's migrations to be identical to `main`'s.
- **Provider:** Telegram only, MOCK sender. No live provider, Discord, Facebook or UI.
- **Code identity for the local runs:** `git diff f18077f 4e0f50e -- tests/cp10 tests/db/00_supabase_shim.sql supabase/migrations` is empty. The supplementary local runs in §4 therefore exercised the same harness and schema.

## 2. CI evidence (re-read from the run logs for this review, not copied from HANDOFF)

Every log names `f18077f`, prints `RESULT PASS rung=<rung>`, has 0 `FAIL`/`UNRUN` output lines (the only matches are the workflow script's own source echo), and shows the static self-tests at 29 pass / 0 fail. Every log also shows `PASS baseline fingerprint equal before/after`.

| Rung | Run | Wall | Auto (sent/held/refused/ledger/attempts/mock of n) | Semi |
|---|---|---|---|---|
| r1 | 52472566986 | 38 s | 1/0/0/1/1/1 of 1 | same |
| r10 | 52472714639 | 42 s | 10/0/0/10/10/10 of 10 | same |
| r90 | 52472866401 | 84 s | 90/0/0/90/90/90 of 90 | same |
| r250 | 52473113795 | 191 s | 250/0/0/250/250/250 of 250 | same |
| r500 | 52473625773 | 328 s | 500/0/0/500/500/500 of 500 | same |
| r50_hot | 52474467567 | 66 s | 50/0/0/50/50/50 of 50 (1 HUB × 50) | same |
| faults (scale 10) | 52474669557 | 97 s | F1 6, F2a 1, F2b 2, F3 2, F4 6, F5 4, F6 1, F7 8 assertions PASS | n/a |
| f8 (20 sessions) | 52474942871 | 39 s | mocked 9, distinct 9, session failures 0; n=10 sent=9 ledger=9 attempts=9 | n/a |

"Wall" is the whole job: provisioning, migrations and the rung. The largest job (r500) used 5.5 min of the 45-min budget.

## 3. §11.5 pass criteria

| Criterion | Result |
|---|---|
| Exact counts per rung (11.1) | Met for r1–r500 and r50_hot, in both modes |
| No duplicate send (MOCK > sent, or more than 1 per delivery) | Met in every rung; f8 `distinct = mocked` |
| No cap exceeded | Met, but trivially for the ladder: every rung stays within its caps. Only F6 reaches a cap (see E1). FN12 cap 120 is asserted by the preflight |
| No write on approval/attempt/lease/ledger rows outside the real RPCs | Met; the harness only calls RPCs |
| Readback caps equal before and after | Met for the ladder rungs (before + after). The faults rung reads caps back **before** the faults only. There is no separate PASS line: the evidence is the absence of `FAIL` plus exit 0 |
| Baseline fingerprint equal | Met, all 8 runs |
| Job within budget | Met; max 5.5 / 45 min |

## 4. Fault matrix (11.2) and C2 carry-over (11.3)

| # | CI (scale 10) | Local supplement (scale 90, `FAULT_SCALE=90`) |
|---|---|---|
| F1 lease expiry / fence | PASS (old token CP710 on begin and finish; fence 1→3; MOCK ≤ 1) | PASS |
| F2a 429 without flag → `unknown`, never resent | PASS | PASS |
| F2b 429 with flag → requeued after `retry_after`, 1 extra attempt, MOCK 1 | PASS | PASS |
| F3 `unknown` never re-enters; `needs_manual`; Owner requeue refused | PASS | PASS |
| F4 stop by channel and HUB: zero MOCK; sibling unaffected; cleared | PASS | PASS |
| F5 stale approval after a revision change: release refused, zero MOCK | PASS | PASS |
| F6 missing cap: denied before MOCK; recorded deny code `held:quota_exhausted` at `pq_begin_send` | PASS | PASS |
| F7 real cross-tenant (W1↔W2: claim, release, stop and read refused; W2 own item sent, own ledger) | PASS | PASS |
| F8 parallel sessions on one HUB | PASS, 20 sessions | PASS, 90 sessions: 10/10 sent, 10 attempts, ledger 10 |

The local scale-90 faults run passed 495 assertions with `RESULT PASS`, fingerprint equal and exit 0. It ran on a local disposable PG17 at `main` `4e0f50e`. **It is supplementary evidence and not CI evidence; no log is attached, so the IC has not verified it** (IC review on #229, S3).

All §11.3 carry-overs (stop set, missing cap, cross-tenant, baseline fingerprint, `unknown` not resent, stale approval) are closed by F4, F6, F7, the baseline check, F3 and F5.

## 5. Findings and deviations from the design

| ID | Finding | Severity | Disposition |
|---|---|---|---|
| E1 | `R500-HOT` (1 HUB × 500, quota overflow above FN12 120) was replaced by `r50_hot` (1 HUB × 50, exact counts). D2 caps a HUB at 50 enabled channels. | Accepted deviation | Owner GO 2026-12-29 (#227). **Stage D does not exercise a HUB that overflows FN12.** Quota enforcement under Stage D is shown only by F6 and the cap readback. |
| E2 | The workflow cannot pass `FAULT_SCALE` or `F8_SESSIONS`, so CI ran faults at scale 10 only and f8 with 20 sessions. The design asked for R10 + R90 and "up to the connection ceiling". | Gap, mitigated | Covered by the §4 local supplement (scale 90; 90 sessions). Follow-up (Owner GO 2026-12-30): the workflow now has `fault_scale` (10\|90) and `f8_sessions` (20\|90) inputs, #232 → `f9f1700` (main CI run 52644097208 success). CI runs at scale 90 / 90 sessions are UNRUN until the Owner dispatches them. |
| E3 | The f8 `refused` count is `n − sent − held`, which includes rows still `queued`. On CI, 1 of 10 was reported as "refused" with 0 typed refusals. Locally (3 of 3 runs, 20 sessions) the 2 such rows were `queued`, `attempt_count = 0`, `next_attempt_at` about 1.3 s ahead. The cause is the N-RL platform token bucket deferring the claim without consuming an attempt (`20261213130000_cp07_channel_fair_state.sql` L84-88). The 6 waves ended before the rows were due. | SHOULD (harness gap, follow-up) | Product behaviour is correct: nothing lost, nothing resent, no attempt consumed. On CI this is an inference; the cause was reproduced locally. **Gap (IC S2):** because `refused` is computed as a remainder, f8 cannot FAIL on a stuck or lost-lease row. Follow-up done after acceptance (#231 → `846d386`): `73_f8_count.sql` now reports `deferred` (queued, no attempt), `stuck` (queued after an attempt, or leased/sending) and `refused` separately; f8 FAILs on `stuck > 0` or on a refusal without a typed error (`f8Problems`, unit-tested). With 90 sessions, all 10 were sent. |
| E4 | The SHOULD fixes from the #201 review (`f2c5474`) were verified by CI and the ladder but were not re-reviewed by `@claude`. | Process | This Stage E review PR asks for that review. |
| E5 | Open #201 review NITs: unquoted `\i` paths; `localhost` treated as loopback; `statement_timeout` equal to the budget; `fixtureHubOnly` string replace; `pg_sleep(31)` in faults. | NIT | Test-harness only, and none affects a verdict above. Fixed after acceptance (Owner GO 2026-12-30, #233 → `a7108d9`, main CI run 52751579454 success): repo path with spaces/quotes refused as UNRUN; `localhost` no longer accepted; `statement_timeout` = budget + 120 s; HUB name/slug from `h.name`; F2b sleeps until the stored `next_attempt_at` (local faults@10 PASS 2/2; CI rung UNRUN until Owner dispatch). |

## 6. Out of scope (not claimed)

- Live Telegram, Discord or Facebook sends.
- Supabase-hosted or production database behaviour.
- UI or e2e.
- Throughput or latency SLO, capacity, and hosting or provider cost. The design §9 says no such claim is made.
- Concurrency above 90 sessions.
- FN12 overflow on one HUB (E1).

## 7. IC verdict and Owner decision

**IC recommendation: ACCEPT** (independent `@claude` IC review on #229: ACCEPT, 0 BLOCKER; S1 fixed here; S2 and S3 tracked above as follow-ups). It recommends accepting CP10 Stage D as PASS on a disposable PG17 with a MOCK Telegram sender, with the limits E1–E5 and §6 stated. Nothing found requires a product change. **Live stays NO-GO**; activation needs its own Owner GO after FQ-7 (#182).

**Owner decision: ACCEPT** (2026-12-29). This document was merged in #229 → `a3d696d`; main CI on `a3d696d` passed (run 52522214633). The acceptance covers Stage D on a disposable PG17 with a MOCK Telegram sender, within limits E1–E5 and §6. It does not authorize live sending: **Live stays NO-GO**, and activation needs its own Owner GO after FQ-7 (#182). The follow-ups (S2 f8 label/gap, E2 workflow inputs, E5 NITs) each need their own GO.
