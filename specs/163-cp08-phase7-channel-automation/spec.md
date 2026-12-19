# Spec — CP08 Phase 7: Channel Automation UI/IA (Checkpoint A)

Issue: #163 (parent #139). Design source: `docs/architecture/CP08_DESIGN.md` rev 5 §16 Phase 7, §19 (UX-01..14). Baseline `main` df2e8ea.
Authoring note: written by hand to the Spec Kit artifact set (spec → plan → tasks → analysis); the `/speckit-*` skills were not run in this bot job.

## Scope (Checkpoint A only)
UI/IA + server-side wiring to the Phase 1–3 objects already on `main`. No schema/migration/workflow, no mock data, no channel/credential/group CRUD, no send/runtime/provider/RSS/network path. CP06/CP07 OFF; E/F DENY; real send DENY.

## Requirements → UX IDs
| Req | UX | Statement |
|---|---|---|
| R1 | UX-01 | Control Center labels/descriptions: "Channel Management", "Content Profile" with the approved descriptions; routes/testIds unchanged |
| R2 | UX-02/03 | Social Automation order Newsroom / Channel Automation / Auto Post / Bài chờ duyệt; entry only with ≥1 authorized HUB; legacy (`CONTROL_CENTER_ENTRY=off`) unchanged |
| R3 | UX-04/05 | `/w/:ws/channel-automation` reads `social_channels.id`; no channel/credential/group CRUD; link to Channel Management |
| R4 | UX-06/14 | Three separate layers per row; persistent vs timed Auto distinct; configured Auto + stop ⇒ "Bị chặn"; never "running" |
| R5 | UX-07/08 | Writes only via `cp08_set_channel_automation` (manager; Owner enters Auto; version; audit). Viewer sees no controls |
| R6 | UX-09 | `?page=` stable pagination, size 50 (≤100), order `name, id`. Bulk is Checkpoint B |
| R7 | UX-10/11 | loading / empty / error / 404 / read-only / conflict / blocked; touch ≥44px; no fake counters |
| R8 | UX-12/13 | No regression of existing tests; no send path added |

## Out of scope (Checkpoint B)
Semi approval queue, Stop set/clear controls, effective-mode from project mode/quota, current-page bulk (`cp08_set_channel_automation_bulk`), cross-link summaries in Channel Management/Auto Post, e2e, mobile sheet, polish.
