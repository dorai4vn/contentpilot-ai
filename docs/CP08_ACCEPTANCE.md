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
| C-1..C-11 integrated races with the real hook | earlier-phase scripts (phase 0/2/3 + CP07) still pass; no new integrated C-1..C-11 script | NOT DONE — C1–C6 (approve vs supersede, competing consume, stop vs send, multi-scope quota + FQ-1, Auto→Semi/Off, kill-after-authorize) and C7–C11 remain |
| Precall, abort, late evidence, worker/orchestrator, UI | design phases 5/6 | DEFERRED |

## Resolved finding (C-12 lock order)

`set_sports_automation_mode` used to lock the destination row before the project advisory lock (route setter: advisory first). The Phase 4 migration now takes the
advisory X first in both setters; the race suite exercises all 24 queue orders. Index fixed (`(r/2)%24`): with >=48 rounds the script asserts exactly 48 distinct
(order, mode-row present/absent) pairs and prints the count. PG17 native CI result for this head is **not yet verified**.

## Test environment limits

Local verification ran on PG18 (PG17 was not installable here). On PG18 `tests/db/20_content_management.sql:395` fails only on an error code difference
(23001 vs 23503 for a RESTRICT foreign key), unrelated to CP08; it was tolerated in an uncommitted ad-hoc driver, not in the repo harness. Required CI (PG17) is the authority.
