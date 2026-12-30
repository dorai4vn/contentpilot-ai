# FQ-7: Dubai-midnight real lock-wait check (design rev. 2)

Issue #182. Revises Stage A (issue comment by `claude[bot]`, 2026-12-22) after the coordinator's REVISE review (5 points, same day). Owner resumed FQ-7 on 2026-12-30.

**Not changed by this work:** product SQL, migrations, function bodies, clocks. No clock seam, no `create or replace` of any product function. Live stays NO-GO; FQ-7 stays a pre-live blocker until a real crossing is recorded and reviewed.

## 1. Source facts (current `main`, re-read 2026-12-30)

| # | Fact | Source |
|---|---|---|
| S1 | `cp08_authorize` runs with function-level `SET lock_timeout = '3s'`. Any wait inside it, including the nested `cp08_quota_reserve` call, longer than 3 s raises `55P03` and the outer transaction rolls back. **Every wait that crosses midnight must stay under 3 s.** Stage A assumed about 60 s (lease); that was wrong. | `20261220090000_cp08_phase4_send_authorization.sql:14,38` |
| S2 | `cp08_authorize` takes the G3 lock `pg_advisory_xact_lock_shared('automation:'‖ws‖proj)` first, then reads the schedule clock `v_now := clock_timestamp() at time zone 'Asia/Dubai'` **after** that lock. | same file, `:17`, `:61` |
| S3 | Schedule guard: deny `not_scheduled` when `v_min < window_start_min`, `v_min >= window_end_min` (end exclusive), the weekday bit is clear (`days_mask` bit 0 = Monday, from `isodow − 1`), or a recent delivery on the channel is inside `min_gap_minutes`. | same file, `:61-68` |
| S4 | `cp08_quota_reserve` sets `v_day := (clock_timestamp() at time zone 'Asia/Dubai')::date` in DECLARE, i.e. at function entry, **before** `pg_advisory_xact_lock('cp08_quota:'‖ws‖':'‖proj‖':'‖v_day)`. It is called from `cp08_authorize` step 8 (after G3 and the guard). A wait on the day-D quota lock that ends after midnight still writes day D. | `20261219090000_cp08_phase3_stop_config_quota.sql:216,232`; phase4 `:150` |
| S5 | The quota lock key contains the day, so an entry after midnight takes the day-D+1 key and is not blocked by a day-D holder. | phase3 `:232` |
| S6 | `pq_abort_before_call` takes G3 shared, then one quota lock per **stored** `dubai_day` of the attempt's `reserved` events, and writes `released_precall` with that stored day. It re-checks the lease after its waits. | `20261221090000_cp08_phase5_precall_check.sql`, abort body `:27-49` |
| S7 | `set_sports_delivery_route` reads `v_now := clock_timestamp()` in DECLARE (before its `automation` X lock) and uses it only as `set_at` audit time. It refuses unless the project mode is `off` (`CP409`) and while outstanding deliveries exist (`route_blocked_outstanding`). It has no day-based branch. | `20261228090000_fb3_facebook_publish_permission_gate.sql`, route setter `:6,17,19,28,56,61,68` |
| S8 | `set_sports_automation_mode` takes the `automation` X lock first and reads `v_now := clock_timestamp()` after it. | `20261226110000_mc_p2b_windows_claims.sql`, mode setter `:11,26` |

**Finding, not a verdict (coordinator point 1).** The design AC (`CP08_DESIGN.md:297`) says "the day is computed under the lock". S4 computes the quota day at entry, under G3 but before the day lock. Stage B records the observed day and timestamps. Whether a day-D write after a wait that ends past midnight meets the AC is an **Owner decision**. Stage B does not change product code and does not reinterpret the AC.

## 2. Case matrix (coordinator point 2: independent fixtures per case)

Target boundary B = 20:00:00 UTC on 2026-12-31 (Dubai: Thu 31 Dec → Fri 1 Jan). D = 2026-12-31 (isodow 4, mask bit 3), D+1 = 2027-01-01 (isodow 5, mask bit 4).

Each case uses its own workspace + project + HUB + channel (own lock keys, own quota rows; `pq_begin_send` also locks per-workspace queue settings first, so a shared workspace could block on the wrong lock). PROOF-1/2 (§4) check the waiter is blocked on the expected advisory objid, not on a row lock, all Auto with a timed window covering B, `min_gap_minutes` small enough to be clear, and its own `days_mask` as below. The harness reads the CHECK limits for `window_start_min` / `window_end_min` from the catalog at start and uses the widest allowed window; it never assumes a value.

| Case | Holder (real function, open tx) | Waiter enters | Must cross B? | Expected (from source) | Quota rows expected |
|---|---|---|---|---|---|
| **A** quota-day lock | `pq_begin_send` of delivery A0 on the same project, entered before B, transaction kept open after it returns (it holds G3 shared and the day-D quota lock until commit) | `pq_begin_send` A1 at B−1.5 s | yes: `t_start < B < t_end`, total wait < 3 s (S1) | S4: A1 reserves day **D** | A0: 4 `reserved` day D. A1: 4 `reserved` day D (finding to report), 0 rows day D+1 |
| **B** automation lock + guard | `set_sports_automation_mode` on project B (X lock), held open | `pq_begin_send` B1 at B−1.5 s; mask = Thursday only | yes, wait < 3 s | S2/S3: guard reads the clock after G3 ⇒ Friday ⇒ `deny:not_scheduled` | 0 rows any day; approval not consumed |
| **C** new-day key independence | `pq_begin_send` C0 entered before B holding day-D quota lock (same holder pattern as A) | `pq_begin_send` C1 at B+1 s; mask = Thu+Fri | no (enters after B) | S5: C1 not blocked; reserves day **D+1** | C0: 4 day D. C1: 4 day D+1 |
| **R** route setter | none | `set_sports_delivery_route` at B−2 s and B+2 s on project R (mode off, no outstanding deliveries) | no | S7: both succeed; `set_at` is the entry clock; no day logic | none |
| **AB** old-day abort | none | delivery X reserved day D before B (≈ B−60 s, lease re-checked); `pq_abort_before_call` at B+2 s | no | S6: `released_precall` on **day D** only; ledger day D −1 per scope; day D+1 delta 0 | X: 4 `reserved` + 4 `released_precall`, all day D |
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

- **PROOF-1**: a sample before B where the waiter pid is waiting on an advisory lock and `pg_blocking_pids` contains the holder pid.
- **PROOF-2**: a sample after B with the **same** waiter pid, same lock (same objid), same holder pid.
- The holder commits only after PROOF-2 is recorded (and before the waiter's 3 s timeout). Missing either proof ⇒ UNRUN (harness timing), not PASS.

Every session prints `transaction_timestamp()`, `statement_timestamp()`, `clock_timestamp()` and the Dubai date/time before and after each call. The verdict uses server time only.

## 5. Run modes, verdicts, cleanup

- `CP08_FQ7_MODE=rehearsal`: B := server now + 90 s (a fake boundary on the same Dubai day). It checks the mechanics (holder/waiter, proofs, timing under 3 s, dumps, cleanup). Output carries `NOT-A-MIDNIGHT-CROSSING`; its verdict is `REHEARSAL-PASS` or FAIL and can never be FQ-7 PASS. Day-dependent expectations are adjusted (D = D+1) and printed as such.
- `CP08_FQ7_MODE=live`: B is derived from the date (20:00:00 UTC), not from the runner clock. Preflight: PG 17.x, migrations applied from the approved SHA, function hashes recorded, server vs host clock skew ≤ 2 s (else UNRUN). Not READY by B−10 min ⇒ UNRUN. Waiter not queued by B−0.5 s ⇒ UNRUN. Past B+120 s ⇒ cleanup, UNRUN.
- Verdict PASS only if every row in §2/§3 matches **and** PROOF-1/2 hold for A and B. The S4 finding is reported with its timestamps regardless and does not by itself make the run PASS or FAIL against the AC; the Owner decides that.
- Disposable PG17 only (a fresh database, all migrations, test-only fixtures created by the harness under its own namespace). Cleanup in `trap EXIT`: terminate own sessions, drop the database. Logs carry no connection strings or secrets.

## 6. Where it runs

1. **Local disposable PG17** (the Owner's machine, real system clock, NTP): first rehearsal, then the live crossing on 31 Dec 20:00 UTC. This is real-clock evidence but not CI evidence.
2. **CI (optional, separate Owner GO):** a manually dispatched, owner-only workflow modelled on `cp10-stage-d-pg17.yml` (read-only token, no secrets, bounded wait, artifact retention). A new workflow is a workflow change and needs its own approval; not part of this design PR.

## 7. Open decisions for the Owner

1. S4 semantics: is "quota day = day at entry to `cp08_quota_reserve`" correct, or is a day-D write after a cross-midnight wait a bug to fix separately?
2. Is a local real-clock run (with the full log attached to #182) enough to close FQ-7, or is a CI run also required?
