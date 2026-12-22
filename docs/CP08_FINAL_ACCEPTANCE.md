# CP08 — Final offline acceptance audit, Phase 0–7.1 (issue #179, no activation)

Audit-only, docs-only. No code, schema, workflow, issue or other doc was changed; no test was re-run; no live request, publish, migration or deploy.
Audited base: `main` = `5006e308e829899c5fe58a4bc6474f49dc4af98c` (PR #178). This session's branch contains it (ancestry checked with `git merge-base --is-ancestor`).

## 1. Evidence used and its limits

| Item | Evidence | Status |
|---|---|---|
| Full CI on audited main | Run 51077713396 (CI #540), head = `5006e308…`. Read with `gh run view`: Classify, Lint/typecheck/test/build, Migrations + RLS tests, DB shard A `cp08p4`, B `cp07q`, C `rest` (all PG17 FULL), Full gate = success; the two Fast jobs are advisory and skipped. | VERIFIED (job-level) |
| "33 units / 4,144 assertion markers / 200 race rounds" | Issue #179 figures. 200-round lines were seen in shard B's log (`C-1/C-9`, `C-4`, `C-6`, `C-2` at 200 rounds). The 33 and 4,144 figures were **not** recounted. | UNVERIFIED (count) |
| Per-phase PR CI | Merged PRs #146 #150 #152 #155 #157 #160 #162 #164 #170 #172 #173 (all MERGED, `gh pr view`). Only #173 head `88ffb5f98` was inspected: Full-gate, Lint, Migrations+RLS and Firefox e2e = pass (`gh pr checks 173`). | #173 VERIFIED; the other PRs' exact-head runs UNVERIFIED here |
| Source/test trace | Static grep of design AC IDs against `tests/db`, `tests/db/concurrency`, `src`, `e2e`, `supabase/migrations`. | A grep hit means the ID is named in a test. It does not prove the assertion is meaningful. |

Merged ≠ specific assertion coverage. A green job proves the files ran, not that each AC is asserted.

## 2. Phase matrix (design `CP08_DESIGN.md` rev. 5 §16)

Types: DB = SQL tests on PG17, RACE = multi-session shell, UNIT = vitest, E2E = browser, MOCK = mock-only harness (no real worker).

| Phase | PR | Implementation | Test files (AC IDs found by grep) | Type | Status | Residual gap |
|---|---|---|---|---|---|---|
| 0 DR-5 | #146 | `20261216090000_cp08_phase0_dr5_begin_send.sql` | `99zb_cp08_phase0_dr5.sql`, `cp08_phase0_dr5.sh`, `cp08_phase0_rollback.sh`; DR-1..DR-6 | DB, RACE | PASS (offline) | issue #145 still OPEN (stale) |
| 1 Schema/RLS | #150 | `20261217090000_cp08_phase1_schema.sql` | `99zc_cp08_phase1_schema.sql`; C-12, FQ-1/2/3, FQ-8, UX-05(schema) | DB | PASS (offline) | UX-05 is not named in a test (see §3) |
| 2 Approvals/release | #152 | `20261218090000_cp08_phase2_approvals_release.sql` | `99zd_…`, `cp08_phase2_approvals.sh`; P-3, P-4, P-7, N-3, AB-3, C-1 | DB, RACE | PASS (offline) | issue #151 stale OPEN |
| 3 Stop/config/quota | #155 | `20261219090000_cp08_phase3_stop_config_quota.sql` | `99ze_…`, `cp08_phase3_stop_quota.sh`; C-4/7/8, FQ-1/2/4, N-4/7/12/13/16/17, P-6/8, UX-06/14 | DB, RACE | PASS (offline) | FQ-5 and N-15 are not tied to a CP08 test (§3) |
| 4 Send authorization | #157 | `20261220090000_cp08_phase4_send_authorization.sql` | `99zf_…`, `cp08_phase4_authorization.sh`, `cp08_phase4_rollback.sh`; C-2..C-12, N-1/2/5/7/10, P-1/2/5/6/8, FQ-1/4/8 | DB, RACE | PASS (offline) | `send_enabled` stays closed by default |
| 5 Precall/abort/late | #160 | `20261221090000_cp08_phase5_precall_check.sql` | `99zg_…`, `cp08_phase5_abort_late.sh`; AO-1,3..7, AB-1..AB-10, C-13/14, FQ-6/7 | DB, RACE | PASS (offline) | AO-2 is not named in a CP08 test (§3). AO-8/AB-12 are range references in §16, not table rows. |
| 6 Mock integration | #162 | `99zh_cp08_phase6_mock_integration.sql`, `cp08_phase6_boundary_race.sh` (test-only; no migration) | P-5, N-1, N-9, N-13, N-14, DR-1, AO-1, AB-4/5/10, S-1 | **MOCK** | PASS as mock-only | Not a TS worker. Real worker, hosting and adapter are not proven. |
| 7 UI/IA | #164 | `src/app/w/[workspaceId]/channel-automation/*`, `…/approvals/*`, `src/lib/channel-automation/*` | `page.test.tsx`, `actions.test.ts`, `cp08-actions.test.ts`, `layers.test.ts`, `queries.test.ts`, `approvals.test.ts`, `workspace-nav.test.tsx`, `rollback.test.tsx`; `e2e/channel-automation.cjs` | UNIT, E2E | PARTIAL | See UX rows in §3. The Phase 7 Firefox e2e was not traced to its exact head here. |
| 7.1-A effective state | #170 | `20261222090000_cp08_read_effective_state.sql` | `99zi_cp08_read_effective_state.sql`, `queries.test.ts` | DB, UNIT | PASS (offline) | Exact-head run UNVERIFIED |
| 7.1-B advanced bulk | #172 | touched-key patch in `actions.ts`, `bulk-bar.tsx`; `validation/channel-automation.ts` | `actions.test.ts`, `channel-automation.test.ts` | UNIT | PARTIAL | UX-09 has no explicit ID. Per-channel permission is in Phase 3 DB tests. |
| 7.1-C filters | #173 | `20261223090000_cp08_list_channel_page.sql` | `99zj_cp08_list_channel_page.sql`, `page.test.tsx`; exact head `88ffb5f98`: Full + Firefox e2e pass | DB, UNIT, E2E | PASS (exact-head) | e2e job id differs from the DB job id (different run); it was not read |

Not traced to any test by ID: UX-01, 02, 04, 08, 10, 12, 13; FQ-5; N-15. Grep found other-file hits for N-2, UX-03, UX-07, UX-09, UX-11 but not necessarily CP08 assertions. Treat all of these as **PARTIAL / UNVERIFIED by ID** until the coordinator maps them by reading the test bodies. I did not do that. I do not mark any of them PASS.

## 3. Safety properties

| Property | Evidence | Verdict |
|---|---|---|
| Auth/RLS, least privilege | New tables and RPCs per phase; Phase 3 per-channel permission; Phase 7 pages use the real RPCs | PASS offline (DB files above) |
| Approval exact revision, consumed once | Phase 2, P-3/P-4/P-7, Phase 6 P-5 | PASS offline |
| Quota/stop | Phase 3/4/5 DB + race; Phase 6 quota = min(project, channel) | PASS offline |
| Concurrency/rollback | 200-round races seen in shard B log; `cp08_phase*_rollback.sh` | PASS offline |
| Fail-closed (mode/quota/filters/pagination/bulk) | Phase 4 default-closed `send_enabled`, 7.1 SELECT-only RPCs, bulk limits | PASS offline for server paths; UX-09 ID untraced |
| CP04–07 legacy regression | CP07 queue and C2b files run in shards B/C of #540 | PASS (job-level) |
| Mock worker boundary, no live calls | Phase 6 is `pg_temp` mock only. A grep for `fetch(`, `http`, `dblink` in the CP08 migrations returned nothing. N-14 asserts 0 network. | PASS offline |

## 4. Known limitations (stated, not hidden)

- **FQ-7 (Dubai midnight):** covered by a DB/race row in Phase 5; fake-clock assertions at exact 23:59:59 and 00:00:01 were not independently re-read. PARTIAL.
- **S-1 (irreversible call boundary):** a stop after precall allow does not recall the call. This is by design. Phase 6 documents 1 call, not zero. It is a boundary, not a defect.
- **Profile format / non-system limits:** CP05 profile limits are not enforced as a CP08 safety guarantee. DEFERRED.
- **Mock harness ≠ real TS worker/hosting:** per `CP08_ACCEPTANCE.md`, Phase 6 "NOT proven": real multi-session Phase 6 chain interleavings, canary absence in the PG server log and via HTTP DLQ, and the real adapter.
- **PG18 note:** older local acceptance notes were PG18. Authority is PG17 CI (#540).
- **`docs/CP08_ACCEPTANCE.md` is stale:** its header still says "Phase 4 checkpoint".

## 5. Stale items (no mutation done)

- Issues #145, #151, #161, #168 are OPEN (confirmed with `gh issue view`), but their PRs #146, #152, #162, #170/#172/#173 are MERGED. **Recommend closing**, with a link to the merge PR and run #540. Phase 5/7 implementation issues were not checked. Owner/coordinator to close.
- `docs/agents/HANDOFF.md` (lines 6–12) still says "DESIGN ONLY", baseline `38efd8b`, Phase 5/7 "INCOMPLETE — do not mark Ready". It is stale against main `5006e30`. Update in a separate reviewed PR.
- Open PRs #158, #153, #88, #40 are docs only and unrelated to CP08. #118 (CP06 activation) is OPEN.

## 6. Gaps by blocker class and proposed follow-ups (dependency order)

| # | Class | Gap | Smallest follow-up |
|---|---|---|---|
| 1 | Blocks offline acceptance | AC IDs with no traced test (UX-01/02/04/08/10/12/13, FQ-5, N-15, AO-2) | Coordinator reads those test bodies and maps each ID, or adds the ID to the test name. Docs/test-name only. |
| 2 | Blocks offline acceptance | #540 counts (33 units, 4,144 markers) unrecounted | Coordinator spot-checks logs. No re-run needed. |
| 3 | Blocks offline acceptance (housekeeping) | Stale HANDOFF, `CP08_ACCEPTANCE.md` header, issues #145/#151/#161/#168 | One docs PR plus Owner-approved issue closures |
| 4 | Blocks live activation | #118 CP06 activation blockers (D-8, D-13, reuse rights, Humanizer bound, human review, TLS peer, PG partial call-cap) | Separate CP06 task |
| 5 | Blocks live activation | CP07 runtime and a real worker: identity provisioning, hosting, real `PublisherAdapter`, TS orchestrator | New design plus issue after Owner GO |
| 6 | Blocks live activation | E/F provider evidence, official platform rate limits, credentials and credential-read path, real-infra benchmark | Owner/provider task |
| 7 | Blocks live activation | Owner rollout gates: CP06 → CP07 → `send_enabled` → per HUB/channel, each an Owner GO | Owner |
| 8 | Deferred, non-blocking | FQ-7 fake-clock re-read, profile non-system limits, canary-in-PG-log scan | Backlog |

## 7. Decision

- **Offline acceptance: CONDITIONAL GO.** Migrations, RLS, approval exact-revision, quota/stop, races (200 rounds), rollback and legacy regression are backed by green PG17 CI on exact main #540, with source and test files present for every phase. The condition is item 1–3 in §6: map or confirm the untraced AC IDs and refresh the stale docs and issues. No FAIL was found.
- **Live activation: NO-GO**, pending the Owner and the evidence in §6 items 4–7. This audit does not enable CP06/07/08, change E/F, or authorize any publish.
- Verification not done: test bodies were not read, CI was not re-run, and the Phase 7 and other PR exact-head runs were not opened. These are marked UNVERIFIED above.
