# CP03 — HUB registry: access model and CP04 gate

Status: owner-approved closure decisions for CP03.

## What CP03 implements (workspace-level)
- `public.hubs` is a registry/organisation unit mapped 1-1 to `content_projects`.
- Visibility: every workspace member sees every **active** HUB of the workspace; Owner/Admin also see archived HUBs.
- Writes (create / edit / archive): Owner/Admin only, via SECURITY DEFINER RPCs keyed by `(workspace_id, hub_id)`.
- Other workspaces' HUBs are neither visible nor addressable.
- A HUB is **not** a per-HUB security boundary inside a workspace. No per-HUB membership/roles/ACL exists and none must be claimed.
- Cap: 50 HUBs per workspace (bounded registry, not a security rule). Unchanged in CP03.
- Archive state: the project of any registered HUB can only be archived/restored consistently with `hubs.status`
  (`20261206100000_hub_project_archive_guard.sql`). The legacy Football HUB (non-inert) cannot be archived, and its project cannot be
  archived directly. A pre-existing archived project backfilled as an active Football HUB is left as-is (never mutated by migration);
  an Owner/Admin may restore it, and re-archiving is refused.

> **Update (CP04):** the mandatory gate below is now implemented for CP04 data only — see `CP04_CHANNELS_AND_HUB_ACCESS.md`. The workspace-level statements above still hold for the CP03 registry itself and for all legacy data.

## MANDATORY before CP04 (channels / credentials per HUB)
CP04 must NOT attach channels, credentials, RSS sources or publishing to a HUB under workspace-level visibility alone. Before any such
data is stored per HUB, CP04 must first add:
1. Explicit per-HUB authorization (membership/role per HUB) enforced in RLS and in every RPC, not only in the UI.
2. A composite scope gate: every channel/credential/source/publish row carries `(workspace_id, hub_id)` (or project) with composite FKs
   to `hubs`, and every read/write checks both the workspace role and the HUB grant.
3. Negative tests: member of workspace without HUB grant, cross-HUB mixing, cross-workspace, archived HUB.
No new membership UI or schema is part of CP03.

## Rollback
Manual only, `supabase/rollback/`. Run `20261206100000_hub_project_archive_guard_down.sql` first, then
`20261206090000_hub_registry_down.sql`. Migrations are applied in filename order (…090000 before …100000). Never run against a live DB without owner approval.
