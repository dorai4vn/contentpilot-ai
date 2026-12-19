# Plan — CP08 Phase 7 Checkpoint A (#163)

Design: single `ponytail` pass; one frontend design skill (`taste-skill:design-taste-frontend` intent) reusing Design System V1.0 components (`ModuleHeader`, `Badge`, `Notice`, `EmptyState`, `buttonClass`) — no new visual system.

- Nav: `workspace-nav.tsx` (labels, new item, `!legacy && channelHubs.length>0`).
- Validation: `src/lib/validation/channel-automation.ts` (zod, mirrors Phase 3 RPC contract).
- Data (server-only, user client/RLS, no service role): `src/lib/channel-automation/queries.ts` — reads `social_channels`, `cp08_channel_automation`, `cp08_stops`, `channel_group_members` (RLS viewer); writes `cp08_set_channel_automation`. `layers.ts` pure presentation of the three layers.
- Route: `src/app/w/[workspaceId]/channel-automation/{page,actions,channel-row,loading}`. Action = `loadWorkspace` (requireUser) → zod → RPC → generic message.
- Types: `src/types/database.ts` gains typed `cp08_stops`, `cp08_channel_automation`, `cp08_set_channel_automation` (types only).
- Effective mode: Checkpoint A reads no project mode/quota, so a configured, unblocked mode is labelled "chưa xác định" (never "running").
- No DB test added: no schema change; RPC/RLS behaviour is already covered by Phase 2–3 `tests/db`.
