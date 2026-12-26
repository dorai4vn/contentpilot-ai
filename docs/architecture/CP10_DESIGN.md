# CP10 — Scale Testing & Production Hardening: design (Stage A) + Stage B harness/preflight

Status: Stage B DEV checkpoint (harness + preflight only). Base: green `main` `33154257f124b8b65d953808b29058f0f93628c1` (Full CI #567 PASS).
No activation. FQ-7 (#182) remains a mandatory pre-live PARTIAL/UNRUN blocker (owner deferred). CP06/07 OFF, CP08 live send DENY. **Live = NO-GO.**
This file records no throughput/latency/capacity numbers: none were measured. Every ETA is an estimate pending a pilot.

## 1. Governance (permanent for CP10 checkpoints)

```mermaid
flowchart TD
  O[Owner - final approval] --> A[Chief architect - coordinator]
  A --> S[Survey - read-only]
  A --> D[Dev - scoped code]
  A --> Q[QA - independent tests]
  A --> B[Security - isolated pentest]
  A --> I[IC - independent control]
  S --> A
  D --> Q
  D --> B
  Q --> I
  B --> I
  I --> A
  A --> O
```

Handoffs: Survey -> architect -> Owner design GO -> Dev -> QA + Security -> IC -> architect recommendation -> Owner final merge GO.
Each role runs in a separate session; its identity/evidence is recorded in the PR; a role that did not run is labelled UNRUN, never implied.
Dev (this checkpoint) does not merge, activate, run CI manually, or certify its own work. QA/Security/IC must not modify product code without architect re-dispatch.

## 2. Accepted topology and caps (positive case, both Auto and Semi)

| Channels | HUBs x channels | Projects |
|---|---|---|
| 1 | 1x1 | 1 |
| 10 | 1x10 | 1 |
| 90 | 3x30 | 3 |
| 250 | 8x30 + 1x10 | 9 |
| 500 | 16x30 + 1x20 | 17 |

- One distinct project per HUB (UNIQUE(workspace, project), `20261206090000_hub_registry.sql`); one tenant for the baseline, separate two-workspace negative controls. 30/HUB is a fixture convention, not a product cap (product: 1000 channels/HUB, 50 HUB/workspace).
- Telegram mock-only single platform; 1 unique eligible delivery per channel; fresh project/Dubai-day per mode and run; no faults in the positive run.
- Caps per HUB: channel `daily_quota`=1; HUB cap = Telegram platform cap = FN12 project daily = channel count (1..30); legacy claims 0. Read every cap back (`compareReadback`); product maximum FN12 = 120/day (`phase1_schema.sql:136`, `set_sports_automation_mode` 1..120) is **never lifted**.
- Hot-HUB 500 is a *future quota stress* (<=120/day authorized, rest held/refused); it is not "500 allowed" and not part of Stage B.
- Planned by `tests/cp10/lib.mjs` (`topology`, `capPlan`); no fixtures are created in Stage B.

## 3. Verified installed RPC signatures (source: migrations on main 33154257)

| Function | Role / gate | Source |
|---|---|---|
| `cp08_request_approval(p_variant_id uuid, p_revision integer) -> jsonb` | HUB manager (42501 otherwise); refuses `revision_not_active`, `revision_not_found`, `already_consumed`, `concurrent_change` | `20261218090000_cp08_phase2...:32` |
| `cp08_approve(p_approval_id, p_revision, p_channel_id, p_snapshot_id, p_content_sha256) -> jsonb` | manager; refuses `not_pending`, `binding_mismatch`, `revision_not_active`, `qc_required`, `revision_author_unresolved` | same `:63` |
| `cp08_approve_bulk(p_items jsonb) -> {result:'done', items:[...]}` | 1..50 items else 22023; per-item `approved`/`refused` (`invalid_item`, `not_allowed`, `deadlock_detected`, `lock_unavailable`, `error`); top-level `done` proves nothing | same `:125` |
| `pq_release(p_delivery_id uuid) -> jsonb` | manager; held -> queued, or `refused` with deny code; never consumes approval, no attempt | same `:155` |
| `pq_claim_deliveries(p_workspace_id uuid, p_limit integer) -> jsonb` | delivery worker; lease + fence | `20261213130000_cp07_channel_fair_state.sql:16` |
| `pq_begin_send(p_delivery_id, p_lease_token uuid, p_fence bigint) -> jsonb` | worker | `20261221090000_cp08_phase5...:352` |
| `cp08_precall_check(p_delivery_id, p_lease_token, p_fence) -> text` | committed pre-call gate; must run before any mock call | same `:98` |
| `pq_finish_delivery(p_delivery_id, p_lease_token, p_fence, p_outcome text, p_external_id text=null, p_error_code text=null, p_retry_after_s integer=null) -> jsonb` | worker | same `:216` |
| `set_sports_automation_mode(p_workspace_id, p_project_id, p_destination_id, p_mode text, p_daily_quota integer, p_scan_interval_hours=null, p_posts_per_scan=null) -> integer` | Owner/Admin; advisory lock first | `20261220090000_cp08_phase4...:179` |
| `contentpilot_private.cp08_quota_reserve(p_delivery_id uuid, p_attempt_no integer)` | private; needs HUB + platform cap rows; serialises per project/Dubai day | `20261219090000_cp08_phase3...:214` |

`tests/cp10/lib.mjs` `RPCS` holds the same table; `preflight.mjs` compares it with `pg_get_function_identity_arguments` on the target DB. The identity-argument string format is **not yet proven against a live PG17** (UNRUN): a mismatch FAILs loudly rather than passing.

## 4. Flow and ordering

Semi: manager `cp08_request_approval` -> exact returned id/revision/channel/snapshot/hash -> manager `cp08_approve` or `cp08_approve_bulk` (chunks 1..50) -> inspect every item (`accountBulk`: zero refused in positive) -> manager `pq_release` (held -> queued; no attempt) -> worker `pq_claim_deliveries` (lease, fence) -> `pq_begin_send` -> committed `cp08_precall_check` -> mock publisher -> `pq_finish_delivery`.
Auto: same release/claim/gate with real `configured_mode` route and fixture `auto_persistent_opt_in` (fixture only, not activation); no approval row inserted.
Invariants: installed CP08 authorization (no stub); no mock call without a committed pre-call check plus current stop/route/approval; no duplicate send, never resend `unknown`; no direct DML on approval/attempt/lease/ledger in the measured path; fake credentials only; no network.

```mermaid
flowchart LR
  M[manager] -->|request/approve/release| DB[(PG17 disposable)]
  W[worker] -->|claim/begin_send/precall/finish| DB
  W -->|only after committed precall| P[mock publisher - no network]
  H[harness preflight - read only] --> DB
```

## 5. Setup guard (Stage B scope)

- Target: `CP10_ACK=I-ACK-CP10-DISPOSABLE-PG17`, `CP10_DB_HOST` loopback or unix socket path, `CP10_DB_NAME` matching `^cp10_[a-z0-9_]{1,40}$`, optional port/user. Any `DATABASE_URL`, `TEST_DATABASE_URL`, `PG*`, `SUPABASE_*`, `POSTGRES_*` variable is **rejected, never forwarded**. Auth: trust/peer on the disposable cluster (no password handling).
- DB identity: PG17, database comment exactly `cp10-disposable-fixture` (set by the operator), loopback server address, no `cp10-%` workspaces yet (fresh scope).
- psql session is read-only (`default_transaction_read_only=on`), statement/lock/idle timeouts, connect timeout 5 s, 20 s process timeout.
- Fingerprint: md5 of function definition + ACL for every function in section 3 and `social_channels_enabled_guard` `tgenabled`; `--write-baseline` then `--baseline` compares before/after setup and measurement.
- `social_channels_enabled_guard` exception (only if real enablement is impossible without live verification): disposable setup transaction only, disable then re-enable in the same transaction, query `tgenabled` after COMMIT, fail if it differs from `O`. **Not implemented in Stage B** (no fixtures yet). No RLS disable, no hook stub.
- Clock: Dubai server time; refuse within 60 min after midnight and when remaining time <= 45 min hard timeout + 15 min margin (`clockWindow`; effectively remaining must be > 60 min); exit UNRUN. No clock change; no production clock seam.

## 6. Matrix (Stage B coverage vs future)

| Case | Type | Stage B | Expected / future |
|---|---|---|---|
| topology 1/10/90/250/500 exact | positive | self-test | exact HUB split |
| caps readback mismatch | negative | self-test (`readback_mismatch`) | FAIL |
| non-loopback / non-`cp10_` DB / no ACK / forbidden env | negative | self-test + CLI exit 2 | refused, secret not echoed |
| clock inside guard | boundary | self-test | UNRUN |
| bulk per-item accounting, chunk>50 | negative | self-test (client side) | exact reasons, not generic `error` |
| signature/ACL/guard fingerprint on real PG17 | positive | **UNRUN** (QA) | PASS on migrated DB |
| missing platform cap, invalid schedule, duplicate approval, DB `chunk>50` 22023 on the real RPC | negative | **UNRUN** (needs fixtures, QA) | exact errors |
| Auto/Semi scale runs, fault matrix (crash/lease, 429, uncertain, stop, stale approval, cross-tenant, DB saturation), pentest | scale/security | out of scope (Stage C-E) | separate approvals |

## 7. Acceptance criteria and evidence

AC-B1 harness imports no network/DB-driver module and contains no write SQL (static self-test). AC-B2 target guard refuses every non-disposable shape listed above. AC-B3 preflight is read-only and exits 0 PASS / 1 FAIL / 2 UNRUN; UNRUN is never PASS. AC-B4 no change to CP07 benchmark, `test-db-manifest`, required CI, workflows, runtime, migrations or caps. AC-B5 bulk responses are accounted per item. AC-B6 no performance claim.

Evidence (Dev remediation of QA HOLD, Node 24, no PG17 `initdb` in the Dev session; Dev session ran `psql` only as a STUB):
- `node --test tests/cp10/lib.test.mjs` -> 13/13 pass; `npx eslint tests/cp10` -> clean. These are **static/synthetic self-tests**: catalog rows, bulk responses and a stub `psql` are test doubles, not PG17 execution.
- `node tests/cp10/preflight.mjs --static` -> exit 0.
- **Focused run #2** (Actions run 51552522823, trusted workflow main `76c0805`, head `d570b5d`): provisioning/migrations, static 14/14, static preflight, identity/fresh scope and all 10 RPC checks PASSED on real PG17; next query failed `operator is not unique: "char" || unknown` (`pg_trigger.tgenabled`, internal `"char"`). Fix: explicit `::pg_catalog.text` on every `||` operand of the trigger query; regression in `lib.test.mjs` (synthetic text check, not PG17). Audit of remaining SQL against trusted migrations (cp08 quota `between 0 and 120`, `hubs_workspace_project_key`, RLS tables `cp08_*`/`pq_deliveries`/`social_channels`, trigger `contentpilot_private.guard_channel_enabled`, Dubai `date_part`): no further defect demonstrated statically; dynamic proof still requires a new PG17 run (UNRUN until then).
- **UNRUN**: preflight against a real PG17 (QA, isolated runner); fixtures; any scale run; `npm run check`/CI results are reported in the PR, not here.

## 8. Stage B runbook (QA, isolated PG17 only; UNRUN until performed)

All steps use ONE database, `cp10_pf1`, in ONE throwaway PG17 cluster listening on a unix socket only (`listen_addresses=''`), as `scripts/test-db.sh` does. Use a private temp dir `D` and trap cleanup (`pg_ctl stop`, `rm -rf "$D"`).

1. `initdb -D "$D/data" -U postgres --auth=trust`; `pg_ctl -D "$D/data" -o "-k $D -c listen_addresses=''" -w start`.
2. `createdb -h "$D" -U postgres cp10_pf1`.
3. Apply the Supabase role/auth bootstrap and every `supabase/migrations/*.sql` (sorted) to **that same** `cp10_pf1` (`psql -h "$D" -U postgres -d cp10_pf1 -X -v ON_ERROR_STOP=1 -f <file>`), reusing the bootstrap and loop from `scripts/test-db.sh`; do not let that script create its own cluster/database.
4. `psql -h "$D" -U postgres -d cp10_pf1 -c "comment on database cp10_pf1 is 'cp10-disposable-fixture'"`.
5. Before any fixture setup (Stage B has none): `CP10_ACK=I-ACK-CP10-DISPOSABLE-PG17 CP10_DB_HOST="$D" CP10_DB_NAME=cp10_pf1 node tests/cp10/preflight.mjs --write-baseline "$D/fp.json"` (socket transport; for TCP use `CP10_DB_HOST=127.0.0.1 CP10_DB_PORT=<port>` on a loopback-only listener).
6. After later setup/measurement stages (C+), re-run with `--baseline "$D/fp.json"` (not both flags). The baseline is the BEFORE state; the `--baseline` run is the AFTER comparison.
7. Record exact SHA, commands, exit codes. Exit 0 PASS; 1 FAIL (product check, baseline invalid/mismatch, or baseline not written); 2 UNRUN (refused target/usage, **identity gate failed** (not PG17, comment missing, server address not matching the transport), no `psql`, clock window).
8. Identity gate = PG17 + database comment + transport/server address. On any identity failure the preflight stops before product catalog queries and writes nothing. The baseline is written only after every check passed, with `wx` (never overwrites; the file embeds the pinned base SHA and exact key set, verified on read).
9. Safe failure: preflight is read-only; nothing to clean up besides step-1 trap. The default Fast QC mode skips the CP07 benchmark and is **not** CP10 preflight. Do not reuse CP07 1/10/90 channel knobs as a CP10 fallback.

## 9. Later stages (not authorized)

C smoke (small Auto+Semi, real hooks; section 10) -> D stress (split <=45 min per job, dedicated manually-dispatched PG17 workflow, separate Owner approval, QA + Security sessions) -> E IC evidence review + Owner decision. ETAs are estimates pending pilot; no SLO or capacity is claimed; no provider/hosting cost claim; no paid API.

## 10. Stage C1 (Dev checkpoint): smoke harness contract + RPC map

Base `main` `1542575cf239e47dabf5182bed8ffc03c198868f`. Status (C1 snapshot, superseded by 10.5): harness contract only; PG17 smoke UNRUN; fixture provisioning NOT implemented. Live = NO-GO.

### 10.1 RPC map (first deliverable; verified by reading migrations on this base) - no product change needed

| Need | Path | Gate | Source |
|---|---|---|---|
| Delivery creation | `pq_enqueue_delivery(ws, hub, variant, rev)` -> `held` | `can_run_delivery_worker` (worker) | `20261213100000_cp07_queue_rpcs.sql:79` |
| Channel automation / window | `cp08_set_channel_automation(channel, expected_version, config jsonb)`; keys `participates, configured_mode(off/semi/auto), auto_persistent_opt_in, window_start_min, window_end_min, days_mask, min_gap_minutes, daily_quota` | HUB manager | `20261219090000_cp08_phase3...:71,142` |
| Project mode + FN12 daily quota | `set_sports_automation_mode(ws, project, dest, mode, daily_quota,...)` | Owner/Admin | `20261220090000_cp08_phase4...:179` |
| Stop state | `cp08_set_stop` / `cp08_clear_stop` / `cp08_effective_stop` | manager | `20261219090000_cp08_phase3...:46-52` |
| HUB / platform caps | **no RPC by design** ("no API grant and no RPC; an Owner-approved operator sets it"): table `contentpilot_private.cp08_quota_caps`, checks `daily_cap 0..1000`, typed `(scope_kind='hub') = (platform is null)` | operator setup DML only | `20261219090000_cp08_phase3...:171-188` |
| Variant chain (story, selection, generation result, image/binding, snapshot) | CP06 RPCs `create_variant_selection`, `record_generation_result`, `record_story_image`, `record_image_derivative` (engine role `contentpilot_cp06_engine`) | engine / manager | `20261211*_cp06_*.sql` |

Conclusion: no migration/RPC/RLS/hook change is required for the measured path. The only setup-only DML class is the **cap rows** (`cp08_quota_caps`, no RPC exists) and the HUB-enable rows if no RPC covers them (`set_pq_hub_enabled`, `set_cp06_hub_enabled` do exist). Each setup statement must be listed in the PR; zero DML on approval/attempt/lease/ledger rows.

### 10.2 Implemented in this checkpoint (`tests/cp10/smoke.mjs`, `smoke.test.mjs`)

- `MEASURED_PATH`: exact ordered RPC steps and role per mode. Semi: `pq_enqueue_delivery` -> `cp08_request_approval` -> `cp08_approve` -> `pq_release` -> `pq_claim_deliveries` -> `pq_begin_send` -> `cp08_precall_check` -> MOCK -> `pq_finish_delivery`. Auto: same without the two approval steps.
- `traceProblems(mode, trace)`: fails on wrong order/role, any non-RPC step (DML), MOCK without a **committed** precall that precedes it, duplicate MOCK, unknown mode.
- Static self-tests: no network/DB-driver import, no write SQL; CLI refuses without ACK/loopback/`cp10_` DB and exits 2 UNRUN. These are synthetic tests, **not PG17 evidence**.
- "No network" must additionally be shown independently of harness counters in the real run: loopback/socket-only cluster, `env -i`, static import scan (above).

### 10.3 NOT implemented / UNRUN (blockers for C2 acceptance)

1. Fixture provisioning (workspace, owner/manager/worker identities, HUB, channel, CP06 variant chain, caps, automation config). The CP06 variant chain through real RPCs is long and cannot be validated without PG17; existing `tests/db/99zh_*` builds it on committed CP07 data and uses DML on approval/ledger rows, so it is **not** reusable as the measured path.
2. Real PG17 execution of both modes, caps/baseline readback before/after, `preflight --baseline` AFTER comparison.
3. `social_channels_enabled_guard` handling (section 5 exception) is needed only if channel enablement is impossible without live verification: untested.
4. Write-capable PG17 workflow: proposed only as `docs/ops/cp10-stage-c-pg17-workflow.proposed.yml`; applying needs a separate Owner GO.

### 10.4 Acceptance (C1)

AC-C1 Auto and Semi each reach `pq_finish_delivery` with exactly one MOCK call after a committed `cp08_precall_check`. AC-C2 negative: stale revision, stop set, missing cap, wrong role, cross-tenant -> refused before MOCK (zero MOCK calls). AC-C3 caps and baseline fingerprint equal before/after. AC-C4 zero direct DML on approval/attempt/lease/ledger. Tier T2; any fixture needing a migration/RPC/RLS/hook change is T3 -> STOP.

### 10.5 Stage C2 status (head `3f420b7`, required CI run 51755553781 Full gate PASS)

Implemented as `tests/db/99zl_cp10_stage_c_smoke.sql` + `tests/db/lib/cp10_chain.sql`, run by the existing required PG17 CI (no workflow change); 75 ok / 0 not ok in each of the three PG17 FULL shards. Items 1-2 of 10.3 are done through the DB suite; item 4 (write-capable workflow) is no longer needed for C2 and stays a proposal.

| AC | Status |
|---|---|
| AC-C1 Auto and Semi reach `pq_finish_delivery` with exactly one MOCK call after a committed `cp08_precall_check` | **PASS** (A1-A9, S-1..S-10, A15/S-15) |
| AC-C2 negatives: stale revision, wrong role | **PASS** (N1, N3-N6, N11, N14-N16) |
| AC-C2 negatives: **stop set**, **missing cap**, real **cross-tenant** (second workspace with own HUB) | **UNRUN** - deferred to Stage D (N2 only proves a non-member is refused) |
| AC-C3 caps readback and ledger | **PASS** (R1-R4, A10-A13, S-11..S-14) |
| AC-C3 baseline fingerprint equal before/after (`preflight --baseline`) | **UNRUN** - node harness not run against this cluster; deferred to Stage D |
| Idempotent repeat finish; stale fence/lease refused | **PASS** (A16-A19, `CP710`) |
| `unknown` outcome never resent; stale approval after a revision change | **UNRUN** - deferred to Stage D |

Setup-only DML and its basis: PR #197 body. Live = NO-GO; FQ-7 (#182) remains a pre-live blocker.

## 11. Stage D design (survey/design only; NOTHING implemented or run)

Base `main` `7bbe9ec`. Issue #199; architect review conditions 1-6 accepted. This section adds no code, migration, RPC, workflow or CI change. Everything below is a **plan**: every result is **UNRUN** until a separate Dev PR plus an Owner-approved run. Live = NO-GO; CP06/CP07 OFF, CP08 live send DENY, FQ-7 (#182) pre-live blocker. Telegram mock only, no network/provider/paid API/production DB/service-role key/RLS disable.

### 11.1 Stress ladder (topology and caps exactly as section 2)

Each rung runs Auto and Semi, fresh `c10` namespace, fresh project/Dubai-day per mode, one eligible delivery per channel, Telegram only, all caps read back before and after (`compareReadback`). FN12 daily is never above 120.

| Rung | Topology | Positive-run exact expectation (per mode) | Notes |
|---|---|---|---|
| R1 | 1 HUB x 1 | sent=1, held=0, refused=0, ledger=1, attempts=1, MOCK=1 | cheap rung + timing probe; reruns C2 under the Stage D runner |
| R10 | 1x10 | sent=10, held=0, refused=0, ledger=10, attempts=10, MOCK=10 | |
| R90 | 3x30 | sent=90, held=0, refused=0, ledger=90, attempts=90, MOCK=90 | 3 projects |
| R250 | 8x30 + 1x10 | sent=250, held=0, refused=0, ledger=250, attempts=250, MOCK=250 | 9 projects |
| R500 | 16x30 + 1x20 | sent=500, held=0, refused=0, ledger=500, attempts=500, MOCK=500 | 17 projects; per-HUB caps = channel count (<=30), so each project stays <=120 |
| R500-HOT | 1 HUB x 500 channels, one project | **quota stress, not "500 allowed"**: sent <= 120; sent + held + refused = 500; MOCK = sent; ledger = sent; attempts = sent (+ one per recorded retry, none expected) | FN12 stays 120 (`set_sports_automation_mode` 1..120); HUB cap and Telegram platform cap set to 500 (`cp08_quota_caps` 0..1000) so that FN12 alone is the binding limit. Expected sent = 120; PASS bound is `<= 120`, a value above 120 = FAIL (cap bypass) |

Per-item accounting is mandatory (no generic `error`): every item ends in exactly one of sent / held / refused with its reason code. Fixture size is dominated by the CP06 variant chain per channel (long real-RPC chain, `tests/db/lib/cp10_chain.sql`); the chain is built by real RPCs only. Fixture build is the main cost and is shared by Auto and Semi only if the project/day is fresh per mode (it must be), so build time doubles.

### 11.2 Fault matrix: exact real path (no product change needed for any item; if one proves otherwise: STOP, HOLD)

All faults run at R10 (1x10) and R90 (3x30); only items marked "R500-HOT" also run on the hot HUB. Fault runs are separate from the positive run (section 2: no faults in the positive run). Zero DML on approval/attempt/lease/ledger rows; setup DML limited to `pq_config` and `cp08_quota_caps` rows in the fresh `c10` workspace (precedent 99u/99v/99zf/99zg/99zh/99zl and `concurrency/cp07_queue.sh`).

| # | Fault | Real RPC / path | Pass criteria (exact) |
|---|---|---|---|
| F1 | Crash / lease expiry | Setup: `pq_config` `lease_leased_s=1` for the c10 workspace **before** claim (read by `pq_cfg(ws,'lease_leased_s',30)`, `20261213100000_cp07_queue_rpcs.sql:134`; capped by `pq_config_cap`). Then `pq_claim_deliveries` -> `pg_sleep(2)` (simulated crash, no heartbeat) -> `pq_expire_leases(ws)` -> `pq_claim_deliveries` again | fence strictly greater on reclaim; old token refused by `pq_begin_send` and `pq_finish_delivery` (`CP710` stale_lease, no write); MOCK count for that delivery <= 1; ledger = at most 1 per delivery |
| F2a | 429, flag absent | `pq_finish_delivery(..., 'rate_limited', retry_after_s)` with **no** `provider_429_rejects_telegram` row | outcome rewritten to `unknown` (line 318-321); state `outcome_unknown`; **never resent**: a following `pq_claim_deliveries` returns 0 rows for it; MOCK stays at 1 |
| F2b | 429, flag on | Setup: `pq_config` `provider_429_rejects_telegram=1` (key exists, `20261213090000_cp07_queue_schema.sql:41`), then the same finish | outcome stays `rate_limited`; requeued with delay; not claimable before `retry_after` (claim returns 0 before, 1 after); exactly one extra attempt row; no duplicate send |
| F3 | Uncertain / `unknown` never resent | `pq_finish_delivery(..., 'unknown')`; then `pq_claim_deliveries`, `pq_release`, `pq_expire_leases`; reconciliation only through `pq_reconcile_delivery` (`confirm_sent` / `needs_manual` / `requeue`) | zero second MOCK across all re-entry attempts; only `requeue` (explicit manager/Owner action) re-enters the queue; `sent` count unchanged |
| F4 | Stop set | `cp08_set_stop` for each scope (project, HUB, channel, workspace) before `cp08_precall_check`; `cp08_clear_stop` afterwards | `cp08_precall_check` denies; zero MOCK in the stopped scope; items unaffected by the scope still follow section 2; after `cp08_clear_stop` the next item proceeds; stop is effective within the same transaction order (`cp08_effective_stop`) |
| F5 | Stale approval after revision change (Semi) | `cp08_request_approval` -> `cp08_approve` -> `pq_supersede_revision(variant)` (`20261213120000_cp07_queue_supersede.sql:5`) -> `pq_release`/claim/`cp08_precall_check` | approval bound to the old exact version is refused; zero MOCK; a new `cp08_request_approval` + `cp08_approve` on the new revision is required and then succeeds |
| F6 | Missing cap | Fresh c10 HUB with the `cp08_quota_caps` HUB or platform row absent (setup omits the row; no deletion DML on measured rows) | `cp08_precall_check` denies before MOCK; zero MOCK. **Deny code: record from the first real run, do not guess here** |
| F7 | Real cross-tenant | Second workspace W2 with its own HUB, own channels, own identities; W1 actor calls `pq_*`/`cp08_*` on W2 ids and vice versa; W2 also runs its own positive item | every cross-call is refused (`42501`/not-found style, never data); W2 own item succeeds with its own caps; W1/W2 counts and caps independent; no W2 row in W1 reads |
| F8 | DB saturation | Concurrent claim/begin_send/finish from N parallel sessions on one HUB (psql/`pg_sleep` barrier as in `concurrency/cp07_queue.sh`) up to the connection ceiling of the disposable cluster; `lock_timeout='3s'` in `cp08_precall_check` stays | no duplicate MOCK, no double-claim, no lost ledger row; refusals are typed (lock timeout / `Not allowed` / capacity), never silent; after load, counts reconcile (sent+held+refused = N); **throughput is not a PASS criterion** |

### 11.3 C2 carry-over (section 10.5 UNRUN items) -> Stage D owner

| Item | Covered by | Pass |
|---|---|---|
| stop set | F4 | as F4 |
| missing cap | F6 | as F6 |
| real cross-tenant | F7 | as F7 |
| baseline fingerprint equal before/after | `node tests/cp10/preflight.mjs --write-baseline` before setup and `--baseline` after, on the same cluster (read-only preflight, exit 0/1/2) | exit 0 and fingerprint identical; caps/signature/ACL/guard unchanged; exit 2 = UNRUN |
| `unknown` not resent | F3 | as F3 |
| stale approval after revision change | F5 | as F5 |

### 11.4 Runner shape (`docs/ops/cp10-stage-d-pg17.proposed.yml`, inert)

Dedicated workflow, `workflow_dispatch` only; owner-only twice (job `if: github.actor == github.repository_owner` **and** a protected environment with a required reviewer); `permissions: contents: read`; `persist-credentials: false`; actions pinned to the SHAs already in `ci.yml`; PGDG apt block copied from `ci.yml`; PG17 on a unix socket (`listen_addresses=''`), `env -i` for the harness, no secrets, no network publisher; disposable cluster per job (destroyed with the runner). One job per rung (own cluster, `timeout-minutes: 45`, `needs:` chain so a failed rung stops the ladder). A Dubai clock guard refuses 20:00-21:00 UTC (Dubai 00:00-01:00, matches `clockWindow`). Concurrency group prevents two ladders at once. The old `cp10-stage-c-pg17-workflow.proposed.yml` is **superseded**: it used unpinned `@v4` tags and a TODO provisioning step, and C2 no longer needs it. Putting any file in `.github/workflows/` needs its own Owner GO. The harness entrypoint `tests/cp10/stage_d.mjs` does not exist: it is a Dev deliverable (separate PR), so the proposal cannot run today.

### 11.5 Evidence and pass criteria

PASS = all exact counts of 11.1/11.2 equal, readback caps equal before/after, baseline fingerprint equal, job within budget. FAIL = any duplicate send (MOCK > sent or > 1 per delivery), any cap exceeded (sent > FN12/HUB/platform cap), any write on approval/attempt/lease/ledger outside RPCs, any cross-tenant read/write, any job > 45 min. UNRUN = anything not executed on real PG17, and any guard refusal (exit 2). UNRUN is never PASS. Evidence per rung/fault: Actions run id, head SHA, per-item reason table, the six counts, wall time.

### 11.6 ETA, runner minutes and stop conditions (estimates, UNMEASURED; no SLO/capacity claim)

Per job: ~4 min provisioning + migrations. Fixture build dominates and scales with channels x 2 modes. Estimate per rung (job minutes): R1 ~6, R10 ~9, R90 ~15, R250 ~25, R500 ~38 (tightest vs 45; split Auto/Semi into two jobs if the R250 measurement extrapolates above ~40), R500-HOT ~35, faults at R10+R90 ~15, F8 ~10. Total ~150 runner-minutes, ~3 h wall if serial. Refine from R1/R10 timings before dispatching larger rungs.

Stop conditions (abort the ladder, report HOLD): any duplicate send; any cap exceeded; any job >45 min or measured extrapolation >45 min; any item needing a product change (T3); baseline fingerprint drift; cross-tenant leak; Dubai clock guard; runner/quota limit reached.

### 11.7 Sequence

Design GO (this PR) -> Dev PR: `tests/cp10/stage_d.mjs` + fixtures (no workflow) -> QA/Security review -> separate Owner GO to add the workflow file -> cheap R1 with timing -> ladder -> IC evidence review (Stage E).

### 11.8 Dev checkpoint (harness only; issue #199, base `main` `563b5b8`)

Delivered, no `.github/`, migration, RPC, `src/` or `tests/db/[0-9]*` change: `tests/cp10/stage_d.mjs` (CLI, `RUNG` in r1|r10|r90|r250|r500|r500_hot|faults|f8, exit 0/1/2), `tests/cp10/sql/*` (not under `tests/db`, so the CI DB suite never runs it), `tests/cp10/stage_d.test.mjs` (pure contract tests). The harness runs `preflight.mjs --write-baseline` first (identity gate + Dubai clock) and `--baseline` last; the cp06 test-only wrappers (`tests/db/99h0_...`) are `\i`-included only when schema `cp06_test` is absent.

| Item | Status |
|---|---|
| `node --test tests/cp10/*.test.mjs` (28 tests, no DB) | **PASS** (local) |
| `npm run check` (lint + typecheck + unit + build) | **PASS** (local, this runner) |
| R1, R10, R90, R250, R500, R500-HOT positive runs (Auto + Semi) | **UNRUN** (needs the Owner-dispatched PG17 workflow; no Postgres server on this runner) |
| F1-F7 (`RUNG=faults`, `FAULT_SCALE=10` default, `90` optional), F8 (`RUNG=f8`) | **UNRUN** |
| Baseline fingerprint before/after, caps readback before/after | **UNRUN** |

Known gaps to confirm on the first real run (not hidden, none is a product change yet): (1) the multi-channel HUB fixture calls `set_sports_delivery_route` once per channel on one project; if the route RPC keeps a single destination per project this is a **product constraint -> HOLD** for R10+; R1 is unaffected. (2) F4 covers `hub` and `channel` stop scopes (the only scopes `cp08_set_stop` accepts: `hub|group|channel`); `group` and a workspace-wide stop do not exist as RPC scopes. (3) F5 asserts the revoked/stale approval yields zero MOCK; the "new revision then approves" half needs a second active revision (fixture not built) and is not claimed. (4) F6/F5/F4 print the DB-returned codes (`INFO`/`PASS` lines); the missing-cap deny code is recorded from the first run, not guessed. (5) F2a/F2b/F3 use `pq_finish_delivery` after a real MOCK; F2b stops at `pq_begin_send` of the retry (attempt row 2, MOCK stays 1). (6) Per-wave sizes (`claim_batch` 10) and rate buckets may leave deliveries unclaimed: the count check then FAILs honestly (never rounded).
