# Plan — CP08 Phase 7 (#163)

Design review tool: `taste-skill:design-taste-frontend` intent only (not unslop); reuse Design System V1.0 (`ModuleHeader`, `Badge`, `Notice`, `EmptyState`, `Card`, `buttonClass`, `segmentClass`) — no new visual system.

- Data (server-only, user client/RLS, no service role): `src/lib/channel-automation/queries.ts` (rows, `cp08_effective_stop` per visible channel, exact-version stop rows, set/clear/bulk RPC), `approvals.ts` (`cp08_approvals` list; approve/reject/bulk with bindings re-read from the row; closed refusal-message set; read-only hub summary counts).
- Routes: `channel-automation/*` (page, actions, row, stop, bulk, summary); `approvals/page.tsx` gains `?view=cp08` + `cp08-section/list/actions`.
- Types: `database.ts` gains `cp08_approvals` and the typed RPCs (types only).
- Effective mode/quota: no safe authorized source ⇒ "— / Không xác định".
- No DB test added: no schema change.
