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
| C-2 duplicate begin_send same approval/token | same script, C-2 section (delivery-row lock proof; 1 winner, 1 `stale_lease` loser, replay refused; 1 attempt/fence/approval/4 events, 4 ledger scopes) | WRITTEN, `bash -n` only; native CI not yet run |
| C-4 / FQ-1 concurrent quota | same script, C-4 (a) HUB cap=1, (b) FN12 cap=2 with 1 real legacy claim row (99ze fixture insert); 1 allow + 1 committed `quota_exhausted` hold, 4 ledger scopes exact | WRITTEN, `bash -n` only; native CI not yet run |
| C-5 Auto->Semi/Off vs begin_send | same script, C-5 section (99zf G3 fixture: timed window created at run time, full-day schedule, no approval; project advisory X holder + 1 SHARED/1 EXCLUSIVE waiter proof; send-first => allowed as Auto, 1 attempt/4 events/ledger 1, no approval; setter-first => held `approval_required` (semi) / `mode_off` (off), 0 attempt/event/ledger) | IMPLEMENTED, NOT YET RUN in CI (pending native PG17 Fast); no PASS claimed |
| C-6 backend kill after authorization before COMMIT | same script, C-6 section (named worker `w_k`, pid captured, `pg_terminate_backend` on that pid, polled gone; no attempt/fence/event/ledger/audit/counter leak, lease intact; retry succeeds exactly once, 2nd retry `stale_lease`; ROUNDS rounds: Fast 20, Full 200, cap removed). 99zf J4 stays the separate in-transaction atomicity evidence | IMPLEMENTED, NOT YET RUN in CI (pending native PG17 Fast); no PASS claimed |
| C-8 new group+member+stop creation vs send | same script, C-8 section: creator tx (group + membership + real `cp08_set_stop`) uncommitted while begin_send runs => allowed once (send-first); committed creator first => `stopped_group` hold, never `stop_state_missing`; trigger-seeded stop row asserted | run 50295385143 FAILED at C-8 (fixture did raw INSERT into channel_groups: permission denied, grants correct). Fixture now uses RPCs only (`create_channel_group` id via `\gset`, `change_group_members`, `cp08_set_stop`, one tx); re-run pending on native PG17 |
| C-9 membership change / group stop vs send | same script, C-9 section: stop-row FOR UPDATE holder + `wait_event_type=Lock` proof; new group+member committed or member removed while begin_send is blocked between its two membership reads => committed `membership_changed` hold (0 attempt/fence/event/consume); group `set_stop` both orders => allowed once / `stopped_group`; 0 deadlock | Fast 20 rounds (5 per case) PASS in run 50295385143; Full 200 pending |
| C-7, C-10, C-11 | — | NOT DONE (C-11 lock_timeout 55P03 / 40P01 focused fault injection not started; C-7 maps to C-12 + C-2/3/4/9 evidence, no new harness yet; C-10 later) |
| Precall, abort, late evidence, worker/orchestrator, UI | design phases 5/6 | DEFERRED |

## Resolved finding (C-12 lock order)

`set_sports_automation_mode` used to lock the destination row before the project advisory lock (route setter: advisory first). The Phase 4 migration now takes the
advisory X first in both setters; the race suite exercises all 24 queue orders. Index fixed (`(r/2)%24`): with >=48 rounds the script asserts exactly 48 distinct
(order, mode-row present/absent) pairs and prints the count. PG17 native CI result for this head is **not yet verified**.

## Test environment limits

Local verification ran on PG18 (PG17 was not installable here). On PG18 `tests/db/20_content_management.sql:395` fails only on an error code difference
(23001 vs 23503 for a RESTRICT foreign key), unrelated to CP08; it was tolerated in an uncommitted ad-hoc driver, not in the repo harness. Required CI (PG17) is the authority.
