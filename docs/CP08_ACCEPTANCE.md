# CP08 acceptance matrix — Phase 4 checkpoint (private send authorization)

Source: `docs/architecture/CP08_DESIGN.md` rev. 5. Draft PR #157, closes #156. CP06/CP07 OFF, Phase E/F and CP08 real send DENY. No provider, no RSS, no real send,
no activation (`send_enabled` is only ever set on disposable fixtures and restored). Only evidence that was actually executed is marked **PASS**.

| Gate | Evidence | Status |
|---|---|---|
| Default OFF, hard/recoverable deny classes (DR-6) | `tests/db/99zf` A, B | PASS (PG18 focused) |
| Real `pq_begin_send` AT-1..5, P-1/P-2, outer insert failure, private cap read/write/missing/zero | `tests/db/99zf` | PASS (PG17 native run 50254772281 on the previous head; PG18 focused on this head) |
| Step 5 CP05 system **length** on the exact snapshot/revision (UTF-16 units) | `99zf` I | PASS |
| Step 5 CP05 system **format** | no system format rule is machine-readable in SQL (`system-rules.ts`: discord no-mass-mention is adapter-enforced; facebook length is an unverified adapter cap) | NOT AVAILABLE — traced, nothing invented |
| Non-system (hub/platform/brand/channel) profile limits | not represented in SQL | DEFERRED (documented gap) |
| Exact hash/destination approval (consume vs G2 preflight) | `99zf` I | PASS |
| Route fail-closed on BOTH hooks: dynamic route, route destination = mode destination = window destination; route channel is NOT compared to the delivery channel | `99zf` G7a-d | PASS |
| Schedule/min-gap constrains BOTH Auto sources (timed ≤ 8 h and persistent) | `99zf` G2b, G3, G5, G6 | PASS |
| G2 `pq_release_authorization` read-only preflight (no quota, consume, audit) | `99zf` I | PASS |
| C-12 / FQ-8: 5 sessions (holder X + 2 `begin_send` + mode setter + route setter), real installed hook, real shared/exclusive advisory proof via `pg_locks` (2 ShareLock + 2 ExclusiveLock waiters every round), alternating queue orders incl. absent mode row, exact ledger/approval/attempt/event accounting | `tests/db/concurrency/cp08_phase4_authorization.sh` (fast 20 rounds, full 200 via `CP07_RACE_ROUNDS`) | UNVERIFIED on PG17 (previous 12/24 limitation removed; fixed index awaits CI) |
| Phase 4 rollback: exact catalog (function bodies + ACL) and data, apply/down/apply, retained RPC data | `tests/db/rollback/cp08_phase4_rollback.sh` | PASS (PG18, scratch DB) |
| C-1 approve vs supersede | existing phase-2 race (`cp08_phase2*`, 20 Fast / 200 Full, real approve vs real pointer writer) | SATISFIED by earlier phase evidence (not rewritten); Full run pending |
| C-3 set_stop vs begin_send | `cp08_phase4_authorization.sh` C-3 section (both orders, stop-row lock proof, audit exactly +1) | Native PG17 Fast PASS (20 rounds, 10/10, 0 deadlock); Full 200 pending |
| C-2 duplicate begin_send same approval/token | same script, C-2 section (delivery-row lock proof; 1 winner, 1 `stale_lease` loser, replay refused; 1 attempt/fence/approval/4 events, 4 ledger scopes) | Native PG17 Fast PASS (run 50285942427, 20 rounds; Full 200 pending) |
| C-4 / FQ-1 concurrent quota | same script, C-4 (a) HUB cap=1, (b) FN12 cap=2 with 1 real legacy claim row (99ze fixture insert); 1 allow + 1 committed `quota_exhausted` hold, 4 ledger scopes exact | Native PG17 Fast PASS (run 50285942427, 20 rounds; Full 200 pending) |
| C-5 Auto->Semi/Off vs begin_send | same script, C-5 section (99zf G3 fixture: timed window created at run time, full-day schedule, no approval; project advisory X holder + 1 SHARED/1 EXCLUSIVE waiter proof; send-first => allowed as Auto, 1 attempt/4 events/ledger 1, no approval; setter-first => held `approval_required` (semi) / `mode_off` (off), 0 attempt/event/ledger) | Native PG17 Fast PASS (run 50287655078: Auto-first 10 / Semi-first 5 / Off-first 5, 0 leak/deadlock); Full 200 pending |
| C-6 backend kill after authorization before COMMIT | same script, C-6 section (named worker `w_k`, pid captured, `pg_terminate_backend` on that pid, polled gone; no attempt/fence/event/ledger/audit/counter leak, lease intact; retry succeeds exactly once, 2nd retry `stale_lease`; ROUNDS rounds: Fast 20, Full 200, cap removed). 99zf J4 stays the separate in-transaction atomicity evidence | Native PG17 Fast PASS (runs 50287655078 / 50299591473: 20 kill/retry rounds, exact rollback); Full 200 pending (C-6 now runs ROUNDS) |
| C-8 new group+member+stop creation vs send | same script, C-8 section: creator tx (group + membership + real `cp08_set_stop`) uncommitted while begin_send runs => allowed once (send-first); committed creator first => `stopped_group` hold, never `stop_state_missing`; trigger-seeded stop row asserted | run 50295385143 FAILED at C-8 (fixture did raw INSERT into channel_groups: permission denied, grants correct). Fixture now uses RPCs only (`create_channel_group` id via `\gset`, `change_group_members`, `cp08_set_stop`, one tx); native PG17 Fast PASS in run 50299591473 (10 send-first / 10 create-first, no `stop_state_missing`); Full 200 pending |
| C-9 membership change / group stop vs send | same script, C-9 section: stop-row FOR UPDATE holder + `wait_event_type=Lock` proof; new group+member committed or member removed while begin_send is blocked between its two membership reads => committed `membership_changed` hold (0 attempt/fence/event/consume); group `set_stop` both orders => allowed once / `stopped_group`; 0 deadlock | Fast 20 rounds (5 per case) PASS in run 50295385143; Full 200 pending |
| C-7 mixed 5-session / no deadlock | MAPPED, no new harness: C-12 is the real 5-session mixed race (holder + 2 `begin_send` + 2 setters, 48 distinct order/mode-row pairs); C-2 / C-3 / C-4 / C-9 each prove the G3 lock (project advisory SHARE, stop row, delivery row) with real `pg_locks` / `wait_event_type=Lock`; every section asserts 0 deadlock/lock timeout (+ server-log delta when `CP07_PG_LOG` is set) | Fast PG17 PASS of the components (C-12 run 50299591473); Full pending |
| C-10 persistent-Auto writers vs send | same script, C-10 section: persistent window + channel opt-in fixture (run-time, no timed window, no approval, full-day schedule); real `cp08_set_channel_automation(auto_persistent_opt_in=false)` and persistent-window end vs `begin_send`, both orders, row lock proof; send-first => allowed once as Auto (1 attempt, 4 events, ledger 1), writer-first => committed `auto_not_opted_in` / `auto_window_expired` hold. Mode writer / absent mode row = C-5 / C-12. Limit: the window ender is a fixture UPDATE of `ends_at` (the only window RPC, `set_sports_auto_publish_control`, refuses unless mode is Semi) | WRITTEN, `bash -n` only; native CI not yet run (ROUNDS: Fast 20 / Full 200) |
| C-11 hard errors roll back | same script, C-11 section: real `begin_send` raises SQLSTATE 55P03 (finite `lock_timeout` 300 ms on the project advisory lock and on the hub stop row) and 40P01 (real deadlock, `deadlock_timeout` 100 ms on the begin_send session); 0 attempt/fence/event/ledger/audit residue, approval still approved, retry allowed exactly once. 99zf E3/J4 stay the generic fault / outer-insert evidence | WRITTEN, `bash -n` only; native CI not yet run (ROUNDS: Fast 20 / Full 200) |
| Precall, abort, late evidence, worker/orchestrator, UI | design phases 5/6 | DEFERRED |

## Resolved finding (C-12 lock order)

`set_sports_automation_mode` used to lock the destination row before the project advisory lock (route setter: advisory first). The Phase 4 migration now takes the
advisory X first in both setters; the race suite exercises all 24 queue orders. Index fixed (`(r/2)%24`): with >=48 rounds the script asserts exactly 48 distinct
(order, mode-row present/absent) pairs and prints the count. Native PG17 Fast run 50272381052 confirmed 20 rounds / 20 distinct pairs, 0 false allow, 0 deadlock.

## Test environment limits

Local verification ran on PG18 (PG17 was not installable here). On PG18 `tests/db/20_content_management.sql:395` fails only on an error code difference
(23001 vs 23503 for a RESTRICT foreign key), unrelated to CP08; it was tolerated in an uncommitted ad-hoc driver, not in the repo harness. Required CI (PG17) is the authority.
