# Spec — CP08 Phase 7: Channel Automation UI/IA (#163)

Issue: #163 (parent #139). Design: `docs/architecture/CP08_DESIGN.md` rev 5 §16 Phase 7, §19 (UX-01..14). Phase 1 `20261217090000_cp08_phase1_schema.sql`, Phase 2 `20261218090000_cp08_phase2_approvals_release.sql`, Phase 3 `20261219090000_cp08_phase3_stop_config_quota.sql`.

## Scope
UI/IA + server wiring to Phase 1–3 objects on `main`. No migration/workflow/service role/network/send/provider/RSS path. CP06/CP07 OFF; E/F DENY; real send DENY.

## Requirements → UX IDs
| Req | UX | Statement |
|---|---|---|
| R1 | UX-01 | Labels/descriptions "Channel Management", "Content Profile"; routes/testIds unchanged |
| R2 | UX-02/03 | Order Newsroom / Channel Automation / Auto Post / Bài chờ duyệt; legacy unchanged |
| R3 | UX-04/05 | `/w/:ws/channel-automation` on `social_channels.id`; no CRUD/credential/group |
| R4 | UX-06/14 | Three layers; persistent vs timed Auto; configured Auto + stop ⇒ Bị chặn; never "running"; stop state from `cp08_effective_stop` (error ⇒ unknown) |
| R5 | UX-07/08 | Writes only via RPCs (manager; Owner enters Auto/clears HUB stop); viewer read-only |
| R6 | UX-09 | Stable pagination 50; bulk = current page only via `cp08_set_channel_automation_bulk` (lowering) and `cp08_approve_bulk` (Semi approvals) |
| R7 | UX-10/11 | loading/empty/error/404/read-only/stopped/conflict/blocked; ≥44px; Light/Dark/System; no fake counters |
| R8 | UX-12/13 | No regression; no send path |
| R9 | §19 | Semi approvals on the existing `/approvals` page (`?view=cp08`), exact bindings re-read from the row |
| R10 | §19 | Read-only summaries + links in Channel Management and Auto Post |

## Documented gap
Effective mode/quota per channel: no Phase 1–6 read surface authorized to the viewer exposes the project mode/quota per channel; it is NOT derived from the channel schedule. UI shows `— / Không xác định`.

## Not done / honest status (head after 33de7d5)
- Built this checkpoint (unit/render tests added, **native CI on the new head pending**; `npm run check`/vitest NOT run locally — shell denied): mobile bulk sheet (UX-10/11), search + platform/status/health/mode filters (§19.6), exact-revision read-only review in the Semi list.
- Browser E2E: harness exists (`scripts/e2e-local.sh`; earlier "no harness" claim withdrawn). `tests/e2e/channel-automation.cjs` is written but **not run**; no PASS is claimed.
- Still not done (Owner/coordinator decision): group filter and blocked-parent filter (no authorized paginated read source; blocked-parent would need one `cp08_effective_stop` RPC per channel, which breaks stable pagination); bulk to Auto (Owner-only per-channel act); bulk patch of schedule/gap/quota (the bulk RPC takes the full config; the UI keeps stored schedule values and only changes participation/mode); effective mode/quota stays `— / Không xác định` (no safe read surface; not derived from channel schedule).
- Last verified native CI: head 33de7d5 run #50490234794 `Lint, typecheck, test, build` PASS; Fast PG17 was still running when reported; Full/DB fail only at the draft guard.

## Final AC → evidence
| UX | Evidence | Status |
|---|---|---|
| 01 | `channels/page.test.tsx`, `profiles/page.test.tsx`, `workspace-nav.test.tsx` | CI-verified on prior head |
| 02/03 | `workspace-nav.test.tsx`, `rollback.test.tsx` | CI-verified on prior head |
| 04/05 | `channel-automation/page.test.tsx` | CI-verified on prior head |
| 06/14 | `layers.test.ts`, `page.test.tsx`, `queries.test.ts` (new: stopped hub/group/channel, allow, RPC error) | new tests pending CI |
| 07/08 | RPC (Phase 3 DB tests), `actions.test.ts`, `page.test.tsx` | CI on prior head |
| 09 | `channel-automation.test.ts`, `page.test.tsx`, `approvals.test.ts` (bulk bindings) | new pending CI |
| 10/11 | `page.test.tsx` (sheet structure, filters, empty HUB stop), `loading.tsx`, `tests/e2e/channel-automation.cjs` (written, NOT run) | sheet + filters pending CI; browser run pending |
| 12 | native CI on the pushed head | pending |
| 13 | no network/send code added (review) | by review |

## AC status update (final QC)
Prior head a07cd00: native run #50479593453 `Lint, typecheck, test, build` PASS and Fast PG17 PASS; Full/DB fail only by the draft guard. New head (this commit): UX-06/09/10/14 tests added (`page.test.tsx` OD-3 + mobile/desktop structure, `approvals.test.ts` bulk reconciliation, `cp08-actions.test.ts`) — **pending native CI** (`npm run check` not runnable in this bot job). UX-10: stacked cards, ≥44px, dark classes by render smoke only; **no browser e2e** (no Playwright harness on main). Effective mode/quota stays `— / Không xác định`.

## Independent QC addendum (head 784e5d8 → next commit)
Fixed with tests: stale Stop/row state (remount keys), page-bound channel bulk + approvals bulk, version-preserving bulk, reconciled bulk outcomes, validated effective-stop parsing, empty-page escape, viewer `—` for pending approvals, HUB-labelled summaries, explicit N-11 allowlist. New-head native CI: **pending**; local `npm run check` not run (shell denied).
Partial / deferred (Owner or coordinator decision required): §19.5 dedicated mobile bulk sheet; §19.6 search + group/health filters; bulk to Auto; effective mode/quota (`—`, no safe read surface); browser E2E (no harness); exact-revision review link from the Semi list (no existing authorized route).
