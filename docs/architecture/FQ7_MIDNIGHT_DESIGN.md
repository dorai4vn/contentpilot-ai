# FQ-7: Dubai-midnight real lock-wait check (design rev. 3)

Issue #182. Revises Stage A (issue comment by `claude[bot]`, 2026-12-22) after the coordinator's REVISE review (5 points, same day). Owner resumed FQ-7 on 2026-12-30. Rev. 3 applies the IC review of PR #234 (BLOCKER-1, SHOULD-1..5, NIT-1..4). Line numbers are absolute file lines.

**Not changed by this work:** product SQL, migrations, function bodies, clocks. No clock seam, no `create or replace` of any product function. Live stays NO-GO; FQ-7 stays a pre-live blocker until a real crossing is recorded and reviewed.

## 1. Source facts (current `main`, re-read 2026-12-30)

| # | Fact | Source |
|---|---|---|
| S1 | `cp08_authorize` runs with function-level `SET lock_timeout = '3s'`, which also covers the nested `cp08_quota_reserve`. **Every wait that crosses midnight must stay under 3 s.** Stage A assumed about 60 s (lease); that was wrong. Error signature differs: a timeout on G3 (steps 1-8) propagates as `55P03`; a timeout inside `cp08_quota_reserve` is caught by the step-9 `exception when others` block, `cp08_authorize` returns `deny:internal`, and `pq_begin_send` raises `CP714 send_denied`. Both roll back. The harness classifies a timeout by the sampler proof and the wait log, not by error code. | `20261220090000_cp08_phase4_send_authorization.sql:14,38,146-160`; phase5 `:376` |
| S2 | `cp08_authorize` takes the G3 lock `pg_advisory_xact_lock_shared('automation:'‖ws‖proj)` first, then reads windows (`:84-93`) and the schedule clock `v_now := clock_timestamp() at time zone 'Asia/Dubai'` **after** that lock. | phase4 `:52`, `:96` |
| S3 | Schedule guard: deny `not_scheduled` when `v_min < window_start_min`, `v_min >= window_end_min` (end exclusive), the weekday bit is clear (`days_mask` bit 0 = Monday, from `isodow − 1`), or a recent delivery on the channel is inside `min_gap_minutes`. CHECK: `window_end_min` in 1..1440; `min_gap_minutes` ≥ 5. | phase4 `:96-103`; phase1 `:132-135` |
| S4 | `cp08_quota_reserve` sets `v_day := (clock_timestamp() at time zone 'Asia/Dubai')::date` in DECLARE, i.e. at function entry, **before** `pg_advisory_xact_lock('cp08_quota:'‖ws‖':'‖proj‖':'‖v_day)`. It is called from `cp08_authorize` step 8 (after G3 and the guard). A wait on the day-D quota lock that ends after midnight still writes day D. | `20261219090000_cp08_phase3_stop_config_quota.sql:216,232`; phase4 `:150` |
| S5 | The quota lock key contains the day, so an entry after midnight takes the day-D+1 key and is not blocked by a day-D holder. | phase3 `:232` |
| S6 | `pq_abort_before_call` takes G3 shared, then one quota lock per **stored** `dubai_day` of the attempt's `reserved` events, and writes `released_precall` with that stored day. It re-checks the lease after its waits. | `20261221090000_cp08_phase5_precall_check.sql:144,170,172-174,178,182` |
| S7 | `set_sports_delivery_route` reads `v_now := clock_timestamp()` in DECLARE (before its `automation` X lock) and uses it only as the `updated_at` audit time. It refuses unless the project mode is `off` (`CP409`) and while outstanding deliveries exist (`route_blocked_outstanding`). It has no day-based branch. | `20261228090000_fb3_facebook_publish_permission_gate.sql:105,110,121,123,132,160` |
| S8 | `set_sports_automation_mode` takes the `automation` X lock first and reads `v_now := clock_timestamp()` after it. For `auto → auto` with an open **persistent** window it only updates that window's `max_per_slot` / `max_per_day`; with no persistent window it closes every open window and inserts a new persistent one. | `20261226110000_mc_p2b_windows_claims.sql:58,68,83,85-100` |
| S9 | Conditions for an allow (else the listed deny): `cp08_hub_settings.send_enabled` (`cp08_off`); a stop row for hub, channel and every group (`stop_state_missing`); `dynamic` route whose destination equals the mode row's (`channel_ineligible`); a distinct story per delivery (`duplicate`); `cp08_quota_caps` rows and enough daily quota (`quota_exhausted`). The caller must be the worker (`can_run_delivery_worker`, `auth.uid()`). | phase4 `:55-56,140-143`; phase3 `:233-243`; phase5 `:357` |

**Finding, not a verdict (coordinator point 1).** The design AC (`CP08_DESIGN.md:297`) says "the day is computed under the lock". S4 computes the quota day at entry, under G3 but before the day lock. Stage B records the observed day and timestamps. Whether a day-D write after a wait that ends past midnight meets the AC is an **Owner decision**. Stage B does not change product code and does not reinterpret the AC.

## 2. Case matrix (coordinator point 2: independent fixtures per case)

Boundary B = 20:00:00 UTC of the chosen date (`FQ7_B_UTC`). D, D+1 and the weekday mask bits are computed from B at run time and printed. First live attempt: B = 2026-12-30T20:00:00Z (Dubai Wed 30 Dec → Thu 31 Dec: D mask bit 2, D+1 mask bit 3).

Fixture (reuses, then overrides through the real config setter `cp08_set_channel_automation`, the CP10 Stage D fixture SQL `tests/cp10/sql/10_ws … 25_chanauto`, one workspace per case, so lock keys and quota rows never overlap): Auto, **persistent** window + `auto_persistent_opt_in = true` (BLOCKER-1: no timed window anywhere), `send_enabled = true`, stop rows present, `dynamic` route, quota caps hub/platform/fn12 = 10 and channel `daily_quota` = 1, one distinct story and one channel per delivery (A0/A1 and C0/C1 on two channels of the same HUB, so neither dedup nor quota nor min-gap couples them), `window_start_min = 0`, `window_end_min = 1440`, `min_gap_minutes = 5`, `days_mask` per case below. Every send runs as the fixture worker (JWT claim + `authenticated`).

| Case | Holder (real function, open tx) | Waiter enters | Must cross B? | Expected (from source) | Quota rows expected |
|---|---|---|---|---|---|
| **A** quota-day lock (mask Thu+Fri) | `pq_begin_send` of delivery A0 on the same project, entered before B, transaction kept open after it returns (it holds G3 shared and the day-D quota lock until commit) | `pq_begin_send` A1 at B−1.5 s | yes: `t_start < B < t_end`, total wait < 3 s (S1) | S4: A1 reserves day **D** | A0: 4 `reserved` day D. A1: 4 `reserved` day D (finding to report), 0 rows day D+1 |
| **B** automation lock + guard | `set_sports_automation_mode(ws, proj, dest, 'auto', same quota, same cadence)` as the Owner, `auto → auto`, so it only updates the persistent window (S8); transaction kept open | `pq_begin_send` B1 at B−1.5 s; mask = Thursday only (bit 3) | yes, wait < 3 s | S2/S3: windows and clock read after G3 ⇒ persistent window still open, Friday ⇒ `not_scheduled`, which is recoverable: `pq_begin_send` returns `result = held`, `held_reason = not_scheduled` and drops the lease (phase5 `:376-382`), no exception | 0 rows any day; approval not consumed |
| **C** new-day key independence | `pq_begin_send` C0 entered before B holding day-D quota lock (same holder pattern as A) | `pq_begin_send` C1 at B+1 s; mask = Thu+Fri | no (enters after B) | S5: C1 not blocked; reserves day **D+1** | C0: 4 day D. C1: 4 day D+1 |
| **R** route setter | none | project R with mode `off`, no deliveries, a Telegram channel: `set_sports_delivery_route` to `legacy` at B−2 s, back to `dynamic` (same channel) at B+2 s (Owner JWT; Telegram, so the FB3 `publish_permission` gate does not apply) | no | S7: both succeed; each `updated_at` equals its own entry clock (one before B, one after); no day logic | none |
| **AB** old-day abort | none | delivery X reserved day D before B (≈ B−60 s, lease re-checked); `pq_abort_before_call` at B+2 s | no | S6: `released_precall` on **day D** only; day-D `used` back to its pre-reserve value (−1 per scope vs after reserve, phase5 `:192`); day D+1 delta 0 | X: 4 `reserved` + 4 `released_precall`, all day D |
| **K0** control | none | `pq_begin_send` at B−20 s, mask Thu | no, before B | allow, day D | 4 day D |
| **K1** control | none | `pq_begin_send` at B+5 s, mask Thu | no, after B | `deny:not_scheduled` | 0 |
| **K2** control | none | `pq_begin_send` at B+5 s, mask Thu+Fri | no, after B | allow, day D+1 | 4 day D+1 |

Controls must not require `t_start < B < t_end` (point 2). Only A and B do.

Lease budget: `lease_sending_s` 90 s, leased 120 s. Deliveries are claimed at most 60 s before use; the waiter's wait is < 3 s, so no stale lease is expected. A `stale_lease` in any case is FAIL.

## 3. Invariants checked after every case (point 3)

- `reserved` unique per `(delivery, attempt, scope_kind, scope_ref)`; a successful initial attempt has **exactly 4** scope events (one per scope kind), a denied attempt **0**.
- Ledger deltas per day equal the event counts above; `used >= 0` everywhere; no row for a day outside {D, D+1}.
- Approval consumed at most once and only on allow; Semi is not used (all cases Auto, so approvals stay 0).
- Delivery and attempt states match the result (`sending` after allow; `held`/denied state as the source returns it; exact strings read at harness start, not guessed).
- Function bodies unchanged: `sha256(pg_get_functiondef)` of every function above printed before and after, equal.

## 4. Proof that the same waiter was blocked (point 4)

A separate sampler session polls every 100 ms from B−3 s to B+3 s:
`pg_stat_activity` (pid, wait_event_type, wait_event, state, clock_timestamp()) for the waiter's `application_name`, `pg_blocking_pids(waiter_pid)`, and `pg_locks` (locktype `advisory`, objid, granted) for waiter and holder.

- The harness computes the expected key itself: `hashtextextended('cp08_quota:'‖ws‖':'‖proj‖':'‖D, 0)` (A) and `hashtextextended('automation:'‖ws‖proj, 0)` (B), splits the signed bigint into `classid = (k >> 32) & 4294967295` and `objid = k & 4294967295`, compared as bigint, and matches `pg_locks` on `locktype = 'advisory'`, `classid`, `objid`, `objsubid = 1`, `granted = false`.
- **PROOF-1**: a sample before B: waiter pid waiting on exactly that key, `pg_blocking_pids` contains the holder pid.
- **PROOF-2**: a sample after B: same waiter pid, same key, same holder pid.
- Timing (SHOULD-5): the holder commits on a fixed schedule at B+0.5 s, without waiting for a signal from the sampler; the waiter's timeout is at entry+3 s ≈ B+1.5 s. PROOF-2 is checked afterwards from the sample log. Missing either proof ⇒ UNRUN (harness timing), not PASS.

Every session prints `transaction_timestamp()`, `statement_timestamp()`, `clock_timestamp()` and the Dubai date/time before and after each call. The verdict uses server time only.

## 5. Run modes, verdicts, cleanup

- `CP08_FQ7_MODE=rehearsal`: B := the next Dubai minute boundary at least 90 s ahead (a fake boundary on the same Dubai day). The weekday cannot flip, so (SHOULD-4) the cases that expect a deny after B (B, K1) use `days_mask = 127` and `window_end_min =` the Dubai minute of B; the guard then denies after B through the exclusive window end (this also tests end exclusivity). Cases A, C, K2 use `window_end_min = 1440`. A B whose Dubai minute-of-day is 0 is skipped (it would be a real crossing and `window_end_min = 0` breaks the CHECK); B moves to the next minute. K1/B denies are observed as `held` / `not_scheduled`, not as exceptions. The quota day is the same on both sides (D = D+1), so day expectations become "same day" and are printed as such. Output carries `NOT-A-MIDNIGHT-CROSSING`; its verdict is `REHEARSAL-PASS` or FAIL and can never be FQ-7 PASS.
- `CP08_FQ7_MODE=live`: B is derived from the date (20:00:00 UTC), not from the runner clock. Preflight: PG 17.x, migrations applied from the approved SHA, function hashes recorded, server vs host clock skew ≤ 2 s (else UNRUN). Not READY by B−10 min ⇒ UNRUN. Waiter not queued by B−0.5 s ⇒ UNRUN. Past B+120 s ⇒ cleanup, UNRUN.
- Live setup starts at B−5 min (after a preflight that prints `server_version_num` and the product function md5s); each run needs a newly migrated `cp10_*` database (fixture ids are fixed; a reused database ⇒ UNRUN).
- Checks that depend on the waiter really crossing B (A1 allowed, A1 day, B1 held) make the run UNRUN, not FAIL, when the crossing or PROOF-1/2 is missing. The A1-day check compares with the **current** source (S4); a later product fix of S4 changes that expectation.
- Verdict PASS only if every row in §2/§3 matches **and** PROOF-1/2 hold for A and B. The S4 finding is reported with its timestamps regardless and does not by itself make the run PASS or FAIL against the AC; the Owner decides that.
- Disposable PG17 only (a fresh database, all migrations, test-only fixtures created by the harness under its own namespace). Cleanup in `trap EXIT`: terminate own sessions, drop the database. Logs carry no connection strings or secrets.

## 6. Where it runs

1. **Local disposable PG17** (the Owner's machine, real system clock, NTP): first rehearsal, then the live crossing on 31 Dec 20:00 UTC. This is real-clock evidence but not CI evidence.
2. **CI (optional, separate Owner GO):** a manually dispatched, owner-only workflow modelled on `cp10-stage-d-pg17.yml` (read-only token, no secrets, bounded wait, artifact retention). A new workflow is a workflow change and needs its own approval; not part of this design PR.

## 7. Owner decisions (closed 2027-01-01)

1. **S4 semantics: ACCEPT.** "Quota day = day at entry to `cp08_quota_reserve`" is intended. A send that waits on a lock across midnight is counted on the old day (skew ≤ `lock_timeout` 3 s, never over a quota). No product fix.
2. **Local vs CI:** both were required and both ran.

## 8. Evidence

| Run | Where | Harness SHA | Result |
|---|---|---|---|
| Rehearsal | CI run 52839246266 | `d88f078` | REHEARSAL-PASS (not a crossing) |
| **Live** (B = 2026-12-31T20:00:00Z) | CI run 53025381386, workflow at main `22ef606` | `28ee53a` (#234 head) | **RESULT PASS**: A wait 2006 ms, B 2001 ms, PROOF-1/2 |
| **Live** (same B) | Owner's machine, PG 17.12 | `28ee53a` | **RESULT PASS**: A wait 1984 ms, B 1982 ms, PROOF-1/2 |

Merged in #234 → `ba151de`; main CI run 53029773040 success. FQ-7 (#182) closed.
