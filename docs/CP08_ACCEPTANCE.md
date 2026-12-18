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
| C-12 / FQ-8: 5 sessions (holder X + 2 `begin_send` + mode setter + route setter), real installed hook, real shared/exclusive advisory proof via `pg_locks` (2 ShareLock + 2 ExclusiveLock waiters every round), alternating queue orders incl. absent mode row, exact ledger/approval/attempt/event accounting | `tests/db/concurrency/cp08_phase4_authorization.sh` (fast 20 rounds, full 200 via `CP07_RACE_ROUNDS`) | see PR comment for the run result |
| Phase 4 rollback: exact catalog (function bodies + ACL) and data, apply/down/apply, retained RPC data | `tests/db/rollback/cp08_phase4_rollback.sh` | PASS (PG18, scratch DB) |
| C-1..C-11 integrated races with the real hook | earlier-phase scripts (phase 0/2/3 + CP07) still pass; no new integrated C-1..C-11 script | NOT DONE — separate continuation |
| Precall, abort, late evidence, worker/orchestrator, UI | design phases 5/6 | DEFERRED |

## Finding (pre-existing, outside Phase 4, not fixed)

`set_sports_automation_mode` locks the destination row (`FOR UPDATE`) **before** the project advisory lock; `set_sports_delivery_route` takes the advisory lock **first**.
Two concurrent setters can therefore deadlock (40P01) whenever the route setter is granted the advisory lock first. `begin_send` and the hook are not involved.
The race suite excludes those queue orders (12 of 24 kept, M before R) and says so in its header. A fix needs a new migration on the CP04.1 setters: owner decision.

## Test environment limits

Local verification ran on PG18 (PG17 was not installable here). On PG18 `tests/db/20_content_management.sql:395` fails only on an error code difference
(23001 vs 23503 for a RESTRICT foreign key), unrelated to CP08; it was tolerated in an uncommitted ad-hoc driver, not in the repo harness. Required CI (PG17) is the authority.
