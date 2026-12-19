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
- [x] C6 mobile bulk sheet: single `#ca-bulk` form, toggle `aria-expanded`/`aria-controls`, Esc closes + focus returns, `<sm` fixed bottom sheet, `sm+` inline bar — `bulk-bar.tsx`, `page.test.tsx`
- [x] C8 search + filters (§19.6) from RLS-visible `social_channels`/`cp08_channel_automation`: sanitized name search, platform, lifecycle status, stored health, configured mode; zod `automationFiltersSchema`; stable `name,id`; same filters bound into bulk page; preserved across pagination/HUB switch — `queries.ts channelPage`, `validation/channel-automation.ts`, `page.tsx`, tests. Group and blocked-parent filters: NOT built (no paginated authorized read source; blocked-parent needs one RPC per channel) — documented gap
- [x] C9 exact-revision review: `cv_variant_revisions` is HUB-viewer RLS (CP06 migration); Semi list reads `rendered_text` bound to workspace + HUB + `variant_id` + `revision` (never hash/prompt), shown read-only in `<details>`; unreadable ⇒ explicit "không xem được" — `approvals.ts`, `cp08-list.tsx`, `approvals.test.ts`
- [x] C10 browser suite written: `tests/e2e/channel-automation.cjs` (reuses `scripts/e2e-local.sh`, local-only guard, no dependency/workflow). **NOT RUN** in this job (shell denied)
- [ ] C7 `npm run check`, DB suite: not run in this bot job (shell blocks npm) — native CI authoritative

## Phase 2: Convergence
- [x] T018 HUB Stop set AND clear controls only for `canWrite && isOwner` (OD-3/UX-14); render regression owner/manager/viewer — `channel-automation/page.tsx`, `page.test.tsx` per UX-14 (contradicts)
- [x] T019 `approveBulk` fail-closed reconciliation: one outcome per requested id in input order; missing/duplicate ⇒ failed, unexpected ignored — `approvals.ts`, `approvals.test.ts` per UX-09 (partial)
- [x] T020 Channel Automation link targets `/approvals?view=cp08` — `page.tsx`, `page.test.tsx` per R9 (partial)
- [x] T021 CP08 approval Server Action tests (validation, authorized workspace id, 1..50 unique ids, generic errors) — `approvals/cp08-actions.test.ts` per R9 (missing)
- [x] T022 UX-10 mobile = stacked cards (no new sheet, owner-accepted); render smoke asserts list structure (no table), `min-h-11`, `dark:` — `page.test.tsx` per UX-10 (partial)
- [ ] T023 Browser e2e desktop+mobile: harness EXISTS on main (`scripts/e2e-local.sh`, `tests/e2e/*.cjs`, `test:e2e:*`; the earlier "no harness" claim was wrong and is withdrawn). Suite `tests/e2e/channel-automation.cjs` written; NOT RUN here — local Supabase/psql not runnable in the bot job. Needs a local run or native evidence per UX-10 (written, unverified)
- [ ] T024 Confirm native CI on the new pushed head (npm run check / Fast PG17) per UX-12 (pending)

## Phase 3: Convergence
Run of `/speckit-converge` (prerequisite script not executed — shell restricted; spec/plan/tasks read against code). Checked: R1–R10, UX-01..14, plan decisions, constitution (no migration/service role/network/secret: OK).
- [ ] T025 HIGH: execute `tests/e2e/channel-automation.cjs` via `npm run test:e2e:local -- channel-automation` on a runner with local Supabase and fix fixture/selector mismatches (suite never run; fixture inserts into `content_projects`/`hubs` are unverified) per UX-10/11 (partial)
- [ ] T026 HIGH: read native CI of the pushed head (Vitest incl. new filter/sheet/preview tests, typecheck of `channelPage` + `cv_variant_revisions` type) and fix fallout per UX-12 (partial)
- [ ] T027 MEDIUM: group filter and blocked-parent filter (§19.6) — needs an authorized paginated read source; Owner/coordinator decision per §19.6 (missing, documented gap)
- [ ] T028 MEDIUM: bulk patch of schedule/gap/quota and bulk-to-Auto — Owner decision; current bulk lowers participation/mode only per UX-09 (partial, documented)
- [ ] T029 LOW: effective mode/quota stays `—` until a safe read surface exists per R4 (partial, documented gap)
