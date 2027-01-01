# CP08 — Final offline acceptance audit, Phase 0–7.1 (issue #179, no activation)

Docs-only audit (PR #180). No code, schema, test, workflow or issue was changed; no test or CI was run or dispatched; no live request, publish, migration or deploy.
Audited base: `main` = `5006e308e829899c5fe58a4bc6474f49dc4af98c` (PR #178); this branch contains it. Design: `docs/architecture/CP08_DESIGN.md` rev. 5 (§15 AC table, §16 phases, §19.7 UX AC).
Labels: **[C]** = evidence checked by the coordinator (not re-checked by me). **[A]** = checked by me in this session by reading source/tests or `gh run view --log`.

## 1. Evidence and its limits

| Item | Evidence | Status |
|---|---|---|
| Full CI on main | Run 51077713396 (CI #540), head `5006e308…`: Classify, Lint/typecheck/test/build, Migrations+RLS, DB shards A `cp08p4` / B `cp07q` / C `rest` (PG17 FULL), Full gate = success [A, job level]. | VERIFIED |
| #540 counts | [C] per shard: shim + 82 migrations + 5 hooks + 56 numbered SQL; 33 unique unit IDs (A=1, B=1, C=31); raw `ok -` A=3088 / B=3918 / C=3284; shared prefix 3073 each (two duplicated prefixes removed) → effective **4144**; aggregator `gate ok: 33 units`; all three records `rounds=200`, head/checkout `5006e308…`. #539 vs #534: normalized per-unit multiset match (only UUID/durations/valid race result differ) — PR #178 comment 7953679235. Main acceptance: issue #176 comment 7957689675. I did not recount. | VERIFIED [C] |
| Phase 6 boundary race + PG log scan | [A] `gh run view 51077713396 --log`, job "DB shard C rest (PG17, FULL)" completion line: `phase 6 boundary race OK: 200 rounds (BEFORE=100: M never invoked, calls=1; AFTER=100: calls=2, distinct ids, 2 evidence rows); S-1 gap documented, no second precall used; server log scanned (746 lines, canary absent, control present)`. Source: `tests/db/concurrency/cp08_phase6_boundary_race.sh:202-211` (control marker, canary absent, no `deadlock detected`). | VERIFIED [A]. It is a mock shell worker, not a TS worker. |
| Per-phase exact-head CI | [C] job-level, merged heads: #146 `9ed9e5a6e` CI #405 · #150 `904c279f0` #419 · #152 `548aa8f99` #440 · #155 `dd93f97ac` #447 · #157 `749a6b18c` #466 · #160 `6ea4b7a02` #475 · #162 `898799849` #479 · #164 `40397f98e` CI #500 + E2E on-demand #31 · #170 `340fbaa58` CI #513 + Focused Rollback QC (PG17) #2 · #172 `c036b109c` CI #521 + E2E #41, #40 · #173 `88ffb5f98` CI #526 + E2E #45. Run URLs are in the PR #180 trigger comment. | VERIFIED [C] |
| #170 E2E | [C] the E2E for #170 ran on an earlier SHA, not the final head. It needs a separate trace and scope diff; it is **not** claimed as exact-head. | OPEN (trace) |
| What runs where [A] | DB, RACE and UNIT tests run in required CI (`npm run check`, `test:db`). `tests/e2e/channel-automation.cjs` is **not** in `ci.yml`; it runs only via `.github/workflows/e2e-on-demand.yml` (suite `channel-automation`, Firefox). So E2E rows below are on-demand evidence, not required-gate evidence. | — |

Merged ≠ AC asserted. A green job proves the files ran, not that each AC is asserted. The AC table in §3 is based on reading test bodies/source, not on `grep` of IDs.

## 2. Phase matrix (corrected paths)

Types: DB = SQL on PG17 (CI), RACE = multi-session shell (CI), UNIT = vitest (CI), E2E = browser (on-demand only), MOCK = mock-only (no real worker), STATIC = read by me, no test.

| Phase | PR | Implementation | Tests | Type | Status |
|---|---|---|---|---|---|
| 0 DR-5 | #146 | `20261216090000_cp08_phase0_dr5_begin_send.sql` | `tests/db/99zb_cp08_phase0_dr5.sql`, `tests/db/concurrency/cp08_phase0_dr5.sh` (`cp08_phase0_rollback.sh` not re-located) | DB, RACE | PASS offline |
| 1 Schema/RLS | #150 | `20261217090000_cp08_phase1_schema.sql` | `99zc_cp08_phase1_schema.sql` | DB | PASS offline; UX-05 test gap (§3) |
| 2 Approvals | #152 | `20261218090000_cp08_phase2_approvals_release.sql` | `99zd_…`, `concurrency/cp08_phase2_approvals.sh` | DB, RACE | PASS offline |
| 3 Stop/config/quota | #155 | `20261219090000_cp08_phase3_stop_config_quota.sql` | `99ze_…`, `concurrency/cp08_phase3_stop_quota.sh` (Q1–Q3) | DB, RACE | PASS offline |
| 4 Authorization | #157 | `20261220090000_cp08_phase4_send_authorization.sql` | `99zf_…`, `concurrency/cp08_phase4_authorization.sh` (C-2..C-12) | DB, RACE | PASS offline |
| 5 Precall/abort/late | #160 | `20261221090000_cp08_phase5_precall_check.sql` | `99zg_…`, `concurrency/cp08_phase5_abort_late.sh`, `tests/db/rollback/cp08_phase5_rollback.sh` (named in 99zg header) | DB, RACE | PASS offline; FQ-7 PARTIAL |
| 6 Mock integration | #162 | no migration | `99zh_cp08_phase6_mock_integration.sql`, `concurrency/cp08_phase6_boundary_race.sh` | **MOCK** | PASS as mock-only. Not a TS worker/hosting/adapter. |
| 7 UI/IA | #164 | `src/app/w/[workspaceId]/channel-automation/*`, `…/approvals/*`, `src/lib/channel-automation/*` | `…/channel-automation/page.test.tsx`, `actions.test.ts`; `…/approvals/cp08-actions.test.ts`; `src/lib/channel-automation/{layers,queries,approvals}.test.ts`; `src/app/w/_components/workspace-nav.test.tsx`; `src/app/w/rollback.test.tsx`; `tests/e2e/channel-automation.cjs` (on-demand) | UNIT, E2E | **PARTIAL** (UX-03/04/05/10, §3) |
| 7.1-A state | #170 | `20261222090000_cp08_read_effective_state.sql` | `99zi_…`, `queries.test.ts`, `layers.test.ts` | DB, UNIT | PASS offline (E2E exact-head OPEN) |
| 7.1-B bulk | #172 | `actions.ts`, `bulk-bar.tsx`, `src/lib/validation/channel-automation.ts` | `actions.test.ts`, `src/lib/validation/channel-automation.test.ts` | UNIT | PASS (UX-09 limit/page-bound) |
| 7.1-C filters | #173 | `20261223090000_cp08_list_channel_page.sql` | `99zj_…`, `page.test.tsx`, `queries.test.ts` | DB, UNIT, E2E | PASS (exact head [C]) |

## 3. AC-level matrix (semantic; read from test bodies)

Verdict key: PASS = an assertion checks the requirement. PASS-sem = checked, but the test does not carry the ID. PARTIAL = part asserted. GAP = no assertion.

| AC | Where asserted (path:line, test) | Verdict |
|---|---|---|
| UX-01 labels | `workspace-nav.test.tsx:105,111,123` (Channel Management / Content Profile link labels, HUB context; no "Sắp có") | PASS for labels. Owner's verbatim *descriptions* not asserted → PARTIAL |
| UX-02 permissions | `workspace-nav.test.tsx:105` (authorized HUBs only); `page.test.tsx:101` (404 without HUB access / bad `?hub=`); on-demand e2e `tests/e2e/channel-automation.cjs:268-293` (manager/viewer/outsider 404) | PASS (unit) + on-demand e2e |
| UX-03 nav order/legacy | `workspace-nav.test.tsx:132` asserts `nav-news` < `nav-automation` < `nav-approvals` (3 items); `src/app/w/rollback.test.tsx:39` legacy shell restored. The 4th item "Channel Automation" (`workspace-nav.tsx:82`) position is not asserted. | PARTIAL |
| UX-04 no CRUD/dup route | `page.test.tsx:89` no channel CRUD/credential controls rendered; `actions.test.ts:34` refuses a channel outside workspace+HUB. "No duplicate write route" is review-only (STATIC: channel-automation dir has only RPC actions). | PARTIAL (no route test) |
| UX-05 same `social_channels.id` | STATIC [A]: `cp08_channel_automation.channel_id` PK, no name/platform/status columns; `cp08_stops` FK → `social_channels(workspace_id,hub_id,id)` (`20261217090000…:123-140,76`). No DB test asserts the absence of copied columns. | **GAP (test)**; static review OK |
| UX-06 three layers | `page.test.tsx:33` (config/effective/blocks, "Bị chặn", no "đang chạy"); `layers.test.ts:25` | PASS |
| UX-14 timed vs persistent, stop scope | `layers.test.ts:21`; `page.test.tsx:127` (OD-3 HUB stop Owner-only); `99ze:91` (B20 inherited HUB stop still denies) | PASS |
| UX-07 no escape of ceiling | `99ze:135-142` (C20 manager cannot opt in persistent Auto; C21/C22 opt-in needs Auto; C23 timed Auto without opt-in; C24 Owner explicit opt-in); `actions.test.ts:104`. ≤8h window is the legacy FN12 constraint, not re-asserted by CP08 tests. | PASS (opt-in); ≤8h inherited |
| UX-08 viewer read-only | `99ze:61-64` (B1 viewer, B2 stranger → 42501, B3 no existence oracle); `page.test.tsx:82,153` | PASS |
| UX-09 pagination/bulk | `99ze:155-158` (C30–C32 bulk 1..50, 51 refused); `actions.test.ts:65`; `queries.test.ts:109,117,126` (out-of-page ids skipped, lookahead never sent). Per-channel permission and audit of bulk: not re-read by me. | PASS (limit/page-bound); permission/audit part UNVERIFIED by me |
| UX-10 states + theme | `page.test.tsx:101` (empty/error/404), `:189` (unknown), `:172`, `:179` (mobile sheet, ≥44px), `:145` (`dark:` classes); conflict → `actions.test.ts:22`; `loading.tsx` exists, untested; Light/Dark in on-demand e2e only. "System" theme not asserted. | PARTIAL |
| UX-11 no fake numbers | `queries.test.ts:191` (quota remaining null stays null, never a number); `layers.test.ts:69` (unknown/partial/exhausted explicit, never synthesized). Shows "Không xác định", not "—". | PASS-sem |
| UX-12 regression | #540 CP04/05/07/legacy files run in shards B/C [A job level] | PASS |
| UX-13 send stays off | `99zc:22,56` (no HUB `send_enabled`; deny `cp08_not_installed`), `99zf:54` (`send_enabled=false` ⇒ `deny:cp08_off`); schema default false | PASS |
| N-2 Auto→Semi after claim ⇒ held `approval_required` | `concurrency/cp08_phase4_authorization.sh:353-413` (C-5: setter-first ⇒ committed hold `approval_required`, send-first allowed as Auto; no stale mode used) | PASS-sem (race) |
| AO-2 only owning worker/fence/lease aborts | `99zg:155-165`: wrong token ⇒ CP710, wrong/old fence ⇒ CP710, wrong principal ⇒ 42501, expired lease ⇒ CP710, then "0 writes, still sending, quota untouched" | PASS-sem (ID not in test name) |
| N-15 new HUB/channel disabled, no inherited Auto/credential | `99zc:262-264` (new HUB/channel get one *inactive stop*); `99zf:59` (no mode row/channel config ⇒ `mode_off`); schema defaults `participates=false`, `configured_mode='off'`, `send_enabled=false`. No assertion on a newly created channel's `cp08_channel_automation` defaults or credential non-inheritance. | PARTIAL |
| FQ-5 legacy in-flight claim vs route setter, ≥200 rounds | None in CP08 tests (no `FQ-5`, no legacy-claim-vs-setter race). Nearest: `concurrency/route_claim.sh` (CP04.1, claim vs route switch, no 200-round loop) and `cp08_phase4_authorization.sh:159` (SHARED begin_send vs EXCLUSIVE setters; FQ-1 uses a legacy claim row only for quota). | **GAP** |
| FQ-7 Dubai midnight | `99zg:468-470`: only the expression `(ts at time zone 'Asia/Dubai')::date` on fixed UTC literals 19:59:59 / 20:00:00 ⇒ 18th / 19th; the file states "no test clock … exact in-process clock pinning is NOT available". Not asserted: setter/`begin_send` at 00:00:01 vs event at 23:59:59 under lock, guard on both sides. Related: FQ-6 (`99zg:452-467`) aborts after shifting `dubai_day − 1` and checks the old day. | **PARTIAL (documented limit; no clock-driven crossing)** |
| AO-8 | §15 table row (design line 323, type *review*): no "chặn/chắc chắn không gửi" wording; S-1 boundary documented. No automated test claims absolute zero (Phase 6: calls=1 in BEFORE-abort rounds is the documented boundary). | STATIC (review) — my earlier "range reference" was wrong; it is a real row |
| AB-12 | Not a row. §15 lists AB-1..AB-10, and AB-5/AB-6 appear twice with different meanings (design lines 309-316). `AB-1..AB-12` in the design Phase 5 text (line 180) is a stale range. Design doc defect, not a test gap. | n/a — design correction needed |

Previously stated "UX-01/02/04/08/10/12/13, N-15, AO-2 untraced" is superseded by the table above.

## 4. Safety properties

| Property | Evidence | Verdict |
|---|---|---|
| Auth/RLS, least privilege | `99zc:42-47` (no grants to API roles, RLS on all `cp08_*`), `99ze` B1–B3 | PASS offline |
| Approval exact revision, consumed once | `99zf` C2/F3/I4, `99zh:249` P-5 | PASS offline |
| Quota/stop | Q1–Q3 races, C-4/FQ-1, `99ze` B20 | PASS offline |
| Concurrency (200 rounds) | #540 records `rounds=200` [C]; Phase 6 line above [A] | PASS offline |
| CP04–07 legacy regression | #540 shards B/C | PASS (job level) |
| Mock boundary / no live calls | Phase 6 is a shell fake provider; canary absent from PG log [A]. No TS worker, hosting, real adapter, HTTP DLQ proof. | PASS as mock-only |
| S-1 | A stop after precall allow does not recall the call (by design; 1 call, not 0). | Boundary, not defect |

## 5. Verdict

- **Offline acceptance: CONDITIONAL GO — not a phase-wide PASS.** The migrations/RLS/approvals/quota/stop/race core is green on exact CI (#540 [A]+[C]; per-PR heads [C]). Individual gaps remain:
  - **GAP**: FQ-5, UX-05 — *superseded: closed locally, see §9*.
  - **PARTIAL**: FQ-7 (no clock-driven midnight crossing), N-15, UX-03 (4th nav item order), UX-04 (route), UX-10 (System theme, `loading.tsx`), UX-01 (descriptions), UX-09 (bulk per-channel permission/audit not re-read).
  - Phase 7 stays PARTIAL until these are closed or the Owner explicitly accepts them as documented residuals.
- **Live activation: NO-GO.** Unchanged: #118 CP06 blockers; CP07 runtime/real worker/hosting/`PublisherAdapter`; E/F provider evidence, rate limits, credentials; Owner gates CP06 → CP07 → `send_enabled` → per HUB/channel. This audit enables nothing.
- Docs-only housekeeping (§7) is not a product blocker.

## 6. Proposed narrow follow-ups (NOT done here; this PR does not edit tests)

1. **FQ-5**: one race section in a CP08 race script (reuse `route_claim.sh` / `cp08_phase4_authorization.sh` lock proof): real `claim_sports_auto_publish` (SHARED) vs `set_sports_delivery_route`/`set_sports_automation_mode`, both orders, `ROUNDS` ≥200, one outcome, no deadlock.
2. **FQ-7**: a test that pins the instant (e.g. a fixture-only event timestamp on both sides of 20:00:00 UTC, setter vs `begin_send`) without adding a production clock bypass; otherwise record as an Owner-accepted limit.
3. **UX-05**: in `99zc`, assert `information_schema.columns` of `cp08_channel_automation`/`cp08_stops` have no name/platform/status/credential column and `channel_id` references `social_channels`.
4. **N-15**: in `99zc`/`99ze`, create a channel/HUB and assert default `participates=false`, `configured_mode='off'`, `send_enabled=false`, no credential reference.
5. **UX-03/UX-10**: extend `workspace-nav.test.tsx` to the 4th item order; assert `loading.tsx` and System theme class handling.
6. Design doc: fix `AB-1..AB-12` range and duplicate AB-5/AB-6 IDs (docs).

## 7. Housekeeping (docs only, links to this audit)

- `docs/agents/HANDOFF.md` current-state intro/next action and `docs/CP08_ACCEPTANCE.md` header status now point here; historical evidence in both files was left unchanged.
- **Issue closure recommendations (not closed by me):** #145 (PR #146), #151 (PR #152), #161 (PR #162), #168 (PRs #170/#172/#173) — confirmed OPEN with merged PRs. Phase 5/7 implementation issues (#159, #163) were not checked here. Keep #179 open until the Owner decides on §5.
- Open PRs #158, #153, #88, #40 are docs-only and unrelated; #118 (CP06 activation) stays open.

## 8. Not done

Tests and CI were not re-run or dispatched. Test bodies were read only for the ACs in §3. `cp08_phase0_rollback.sh`/`cp08_phase4_rollback.sh` locations and Phase 7 e2e exact-head SHA (beyond [C] runs) were not re-traced. No claim about live, TS worker, hosting or provider behaviour.

## 9. Final QC update (Owner-approved test + docs scope, same PR #180)

Rows in §3/§5/§6 above are the pre-QC audit; where they conflict, **this section wins**. Distinction: **PRESENT** = in the diff; **PASS-local** = I ran it on a disposable PG17 (docker `postgres:17`, shim + all migrations, own cluster) — NOT exact-head CI; exact-head Fast QC / full sharded CI = **UNRUN** until the coordinator runs it.

### 9.1 Design-first matrix (EQG T2)
| Item | Fixture / constraint | Lock order / boundary | Contenders |
|---|---|---|---|
| FQ-5 | own project P2 + own legacy destination (CP04.1 `route_claim.sh` ws `cc…`); mode Semi, no route row; one approved+queued `publish_deliveries` row/round; `guard_delivery_queue` forbids a deactivated destination, so P2 does not reuse the destination switched away in §4 | claim: row locks → `pg_advisory_xact_lock_shared('automation:'‖ws‖project)`; setters: `pg_advisory_xact_lock('automation:'…)` (`20261209210000…`, `…090000…:196`, `set_sports_automation_mode`) | C=`claim_social_deliveries` (SHARED), M=`set_sports_automation_mode(off)` (EXCL), R=`set_sports_delivery_route(dynamic)` (EXCL) |
| N-15/UX-05 | real `create_hub`/`create_channel` in `99zc` §6g; catalog only | no lock | — |

### 9.2 Tests added (no assertion modified/removed; no product/schema/workflow change)
| AC | File | What it asserts | Status |
|---|---|---|---|
| FQ-5 | `tests/db/concurrency/route_claim.sh` §6 (existing REST unit; no new manifest unit) | A holder keeps the project EXCLUSIVE lock; C, M, R start one at a time in a rotating permutation of all 6 queue orders, each seen BLOCKED in `pg_locks` (waiter modes must be exactly `ShareLock`×1 + `ExclusiveLock`×2) before release. FIFO ⇒ claim allowed **iff** queued before M (`claim=1`, one `sending`) else `route_revalidation_failed:automation_off`, 0 sending, row stays `queued`; R never succeeds (`Automation must be Off` if before M, `route_blocked_outstanding` after); mode=off, route stays legacy, 1 delivery/round, no deadlock/lock-timeout text, server-log `deadlock detected` scan when `CP07_PG_LOG` is set; trap reaps holder/contenders. `ROUNDS=${CP07_RACE_ROUNDS:-200}` | PRESENT; PASS-local 20 rounds (allowed 11/denied 9, 22 s) and **200 rounds** (allowed 101/denied 99, 105 s, exit 0, server log 0 deadlocks, 0 leftover sessions); exact-head CI UNRUN |
| UX-05 | `tests/db/99zc_cp08_phase1_schema.sql` §5 (3 asserts) | No name/title/platform/kind/status/target_ref/credential/token/secret column on `cp08_channel_automation`, `cp08_hub_settings`, `cp08_stops`; no second `cp08_*channel/credential/platform` table; real composite FK `cp08_channel_automation_channel_fkey → social_channels` | PRESENT; PASS-local (99zc, ON_ERROR_STOP) |
| N-15 | `99zc` §6g (3 asserts) | A newly created HUB/channel has **no** `cp08_channel_automation` row and **no** `cp08_hub_settings` row (absent ⇒ Off/send denied; effective-state side already `99zf:59`), channel `credential_status='none'`, `credential_version=0`, no `channel_credentials` row; a defaulted `cp08_hub_settings` row has `send_enabled=false`. Existing assertion at the next line already covers channel config defaults (`participates=false`, `configured_mode='off'`) | PRESENT; PASS-local |
| UX-03 | `src/app/w/_components/workspace-nav.test.tsx` | 4 items in design order `nav-news` < `nav-channel-automation` < `nav-automation` < `nav-approvals`; no entry without an authorized HUB or in legacy | PRESENT; PASS-local (vitest 17/17) |
| UX-01 | same file, static source check | Owner's verbatim descriptions present in the Channel Management and Content Profile `page.tsx` (STATIC, not a render of the async page) | PRESENT; PASS-local |

### 9.3 Remaining AC status after QC
| AC | Status | Evidence / residual |
|---|---|---|
| FQ-5 | **PASS-local** (was GAP); exact-head CI UNRUN | §9.2 |
| UX-05 | **PASS-local** (was GAP) | §9.2 |
| N-15 | **PASS-local** (was PARTIAL) | §9.2 |
| UX-03 | **PASS-local** (was PARTIAL) | §9.2 |
| UX-01 | **PASS-local** labels + descriptions (static for descriptions) | §9.2 |
| UX-09 | **PASS-local** (was PARTIAL); exact-head CI UNRUN | `99ze` C36a/C36c (new, existing assertions untouched): DB-owner audit baseline before each valid bulk (`reset role`, then same `mgr` restored), exact delta on `pq_audit_log` `cp08_channel_config_set` — first bulk: chx +1, ch1 +0, hub total +1 (actor=mgr, version 1, no token/secret/http/content); second bulk: ch1 +1 (version 8, mode `off`), chx +0, total +1. Duplicate/conflict/unknown/invalid/refused items add no audit. No new grant. Run on disposable PG18 local cluster (PG17 unavailable here): shim + all migrations + `99*` files up to `99ze`, `ON_ERROR_STOP`, exit 0, C36a/C36c printed ok. |
| UX-04 | **PASS-local** (was PARTIAL) | New `src/app/w/[workspaceId]/channel-automation/route-tree.test.tsx`: the route dir has no sub-directory and only `page.tsx` + `loading.tsx` as route files (no `route.ts`/layout); `actions.ts` exports exactly `saveChannelAutomationAction`, `setStopAction`, `bulkApplyAction` (config/stop/bulk-approval only; no channel CRUD/credential/group action). Not a ban on server actions elsewhere. Rendered-controls check stays `page.test.tsx:89`. |
| UX-10 | **PARTIAL (narrowed)** | Loading render test added (`route-tree.test.tsx`: `channel-automation-loading`, `aria-busy="true"`) — PASS-local. System: `theme-control.test.tsx:6-10` already proves 3 modes with `system` default; no duplicate added. Light/Dark/mobile **browser** proof stays on-demand E2E only: the retained #173 focused Firefox run (head `88ffb5f98`) — I added no browser test and claim no new browser pass. |
| FQ-7 | **PARTIAL (unchanged, Owner decision)** | The setters/`begin_send` read `clock_timestamp()`/`now()` directly; no fixture-only clock exists, so a real 23:59:59→00:00:01 crossing cannot be driven without a production clock hook (forbidden here). Retained proof: Dubai-day expression on fixed UTC literals (`99zg:468-470`) + FQ-6 old-day abort (`99zg:452-467`). Exact untestable boundary: a lock wait that spans 20:00:00 UTC. Owner must accept as residual or approve a separately reviewed clock seam | Unchanged this pass: a fixed-date test does not prove a real lock-wait crossing; no production clock, no overnight wait.
| AB-5/AB-6 duplicate, AB-12 range | FIXED (editorial) | Design lines 315/316 renamed AB-11/AB-12 so the Phase-5 text `AB-1..AB-12` is accurate; no meaning changed; tests that cite AB-5/AB-6 refer to the first rows |
| Phase 6 checkpoint B PG-log marker, #540 job logs | NOT re-verified in this pass | Previous coordinator evidence (§header) stands; I did not re-read CI logs |

### 9.4 QC commands actually run (this session)
| Command | Result |
|---|---|
| `bash -n tests/db/concurrency/route_claim.sh` | exit 0 |
| `route_claim.sh` before my change (baseline, 13 s) | exit 0, 5 existing scenarios ok |
| `CP07_RACE_ROUNDS=20 … route_claim.sh` / default 200 | exit 0 / exit 0 (§9.2) |
| `tests/db/[1-9]*.sql` up to and including `99zc` on a fresh shim+migrations DB | exit 0, new N-15/UX-05 notices printed. **99zd–99zj not re-run locally** (unchanged files; CI) |
| `node scripts/test-db-manifest.mjs list rest` | exit 0 (no new unit, nothing unassigned) |
| `npx vitest run workspace-nav.test.tsx` | 17 passed |
| `npm run check` (after the UX-09/UX-04/UX-10 changes) | exit 0 (build ok) |
| `npx vitest run …/channel-automation/route-tree.test.tsx` | 3 passed |
| `TEST_DB_MODE=fast bash scripts/test-db.sh` on local PG18 | exit 3 at `20_content_management.sql:395` — PG18 returns SQLSTATE 23001 instead of 23503 (pre-existing PG version difference, file not touched); not a regression of this change. Hence the targeted run of `99*` through `99ze` (see UX-09). PG17 CI = authority. |
| `npm run check` | exit 0 (lint 0 errors/3 warnings, 138 files / 2095 tests passed, 6 skipped, build ok) |
| Full 200-round suite, other shards, E2E, `test:db` whole | **UNRUN** (not dispatched per scope) |

### 9.5 Verdict after QC
- **Offline: still CONDITIONAL GO, not a phase-wide PASS.** FQ-5, UX-05, N-15, UX-03, UX-01 are closed locally pending exact-head CI. Residuals: **FQ-7** (needs Owner decision), **UX-10** browser proof (on-demand E2E #173 only); UX-09/UX-04 now closed locally, pending exact-head CI. No offline GO until the coordinator's exact-SHA Fast QC + single full sharded CI are green and these residuals are accepted/closed.
- **Live: NO-GO** unchanged (CP06/07 OFF; E/F and CP08 real send DENY). Nothing enabled, no provider call, no workflow/migration/product change.
- Issue closure recommendations (not executed) stay as in §7; keep #179 open.

### 9.6 Coordinator review and Owner decision (2026-12-22)

- **Owner-approved FQ-7 residual, offline only:** accept the documented PARTIAL evidence for offline acceptance; the actual lock-wait crossing Dubai midnight remains UNRUN and is a mandatory blocker before any live activation. No production clock seam, test weakening, or provider call is authorized. FQ-7 is not marked PASS. A separate reviewed test plan and evidence are required before live enablement.
- **Fast QC on test-bearing head `471b5d9631cae4622048e322256a7558da7c5eba`:** [CI #544](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51131196869) — application lint/typecheck/unit/build, trusted classifier, Fast PG17 and EQG L2 all success. Fast PG17 log confirms FQ-5 (20 rounds, 11 allowed/9 denied, no duplicate/deadlock/timeout), three UX-05 catalog assertions, three N-15 assertions, C36a/C36c UX-09 audit assertions, and Phase 6 mock boundary race. Required Full checks were intentionally pending in Draft. This documentation-only follow-up carries forward evidence at that exact test-bearing SHA; Full CI must pass on the final PR SHA before merge.
- UX-10 browser evidence remains historical on-demand Firefox #45 at PR #173 head `88ffb5f98`; no new browser run claimed. The new changes are tests/docs only, not product UI. Offline acceptance is pending exact-head Full CI and final coordinator review; live NO-GO remains.

### 9.7 FQ-7 real-clock crossing (2026-12-31 / 2027-01-01)

- **FQ-7: PASS (real clock, disposable PG17, MOCK only).** Design rev. 3 and harness `tests/fq7/fq7_midnight.mjs` merged in #234 → `ba151de` (main CI run 53029773040 success). The harness waits for the real Dubai midnight (2026-12-31T20:00:00Z); it adds no production clock seam.
- CI live run [53025381386](https://github.com/dorai4vn/contentpilot-ai/actions/runs/53025381386) (workflow `cp08-fq7-pg17.yml` at main `22ef606`, harness at exact PR head `28ee53a`): `RESULT PASS`. Case A waited 2006 ms and case B 2001 ms across the boundary, with PROOF-1/2 (same waiter pid blocked on the expected advisory key before and after B). Case C after B was not blocked and reserved on 2027-01-01. Ledger, lease and product-function md5 checks clean.
- Local live run on the Owner's machine (PG 17.12, same harness): `RESULT PASS`. Waits: A 1984 ms, B 1982 ms, with PROOF-1/2.
- **S4 (Owner ACCEPT 2027-01-01):** `cp08_quota_reserve` computes the quota day at function entry. A send that starts before midnight and waits on a lock past midnight is counted on the old day. Both live runs show this. Accepted as intended semantics: the skew is bounded by `lock_timeout` (3 s) and never exceeds a quota. No product change.
- FQ-7 no longer blocks live activation. Live stays **NO-GO** until a separate Owner GO.
