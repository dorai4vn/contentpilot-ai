# Tasks — Phase 7 completion (#163)
- [x] T1 labels + descriptions (Channel Management, Content Profile) + tests
- [x] T2 nav item Channel Automation + order test (legacy unchanged)
- [x] T3 zod schema + tests
- [x] T4 queries/layers + tests
- [x] T5 action (requireUser, zod, context binding workspace+HUB+channel, generic errors) + tests
- [x] T6 page/row/loading + render tests (layers, viewer, non-Owner no Auto, empty/error/404)
- [x] B2 Stop set/clear (HUB + channel only; OD-3 via RPC; parent stops read-only at the row) + tests
- [x] B4 current-page bulk (≤50, lowering only, per-item outcome) + tests
- [x] B5 cross-links (Channel Management, Auto Post, approvals)
- [x] C1 effective stop via `cp08_effective_stop(channel_id)` per visible channel (≤50), error ⇒ unknown; HUB stop loaded on an empty page — `queries.ts`, `queries.test.ts`, `page.test.tsx`
- [x] C2 CP08 Semi approvals on the existing `/approvals` surface (`?view=cp08`): `cp08_approvals` list (RLS), `cp08_approve` / `cp08_reject_approval` / `cp08_approve_bulk` with bindings re-read from the row — `src/lib/channel-automation/approvals.ts`, `approvals/cp08-*.ts(x)`, `approvals.test.ts`
- [x] C3 effective mode/quota: no authorized read surface in Phase 1–6 exposes the project mode/quota per channel ⇒ `— / Không xác định` (documented gap, no migration)
- [x] C4 read-only summary (real counts, "—" when unreadable) + links in Channel Management and Auto Post — `channel-automation/summary.tsx`
- [x] C5 dark/system classes on Channel Automation rows/stop/bulk; ≥44px targets
- [ ] C6 mobile sheet (rows are stacked cards; no separate sheet built), desktop+mobile e2e smoke (not run; no CP08 e2e fixture)
- [ ] C7 `npm run check`, DB suite: not run in this bot job (shell blocks npm) — native CI authoritative

## Phase 2: Convergence
- [x] T018 HUB Stop set AND clear controls only for `canWrite && isOwner` (OD-3/UX-14); render regression owner/manager/viewer — `channel-automation/page.tsx`, `page.test.tsx` per UX-14 (contradicts)
- [x] T019 `approveBulk` fail-closed reconciliation: one outcome per requested id in input order; missing/duplicate ⇒ failed, unexpected ignored — `approvals.ts`, `approvals.test.ts` per UX-09 (partial)
- [x] T020 Channel Automation link targets `/approvals?view=cp08` — `page.tsx`, `page.test.tsx` per R9 (partial)
- [x] T021 CP08 approval Server Action tests (validation, authorized workspace id, 1..50 unique ids, generic errors) — `approvals/cp08-actions.test.ts` per R9 (missing)
- [x] T022 UX-10 mobile = stacked cards (no new sheet, owner-accepted); render smoke asserts list structure (no table), `min-h-11`, `dark:` — `page.test.tsx` per UX-10 (partial)
- [ ] T023 Browser e2e desktop+mobile: NOT BUILT — no Playwright/e2e harness on main; no infra added (documented limitation) per UX-10 (missing)
- [ ] T024 Confirm native CI on the new pushed head (npm run check / Fast PG17) per UX-12 (pending)
