# CP04.1 — Dynamic Channel Integration: audit, design and blockers (checkpoint 1)

Issue #97, base `main` cc36908 (CP04, #95). Status: **design checkpoint only. No runtime/schema change is in this commit.**
Rule applied: no safe design may be claimed that has not been built and tested; where an exact safe design needs work that was not done, it is listed as a blocker/open item below instead of being weakened.

## 1. Audit of the current code (read, not executed)
| Area | Finding (file) |
|---|---|
| Destinations | Delivery is keyed by `publishing_destinations.id` (`publish_deliveries.destination_id`). Tokens come from ENV `SPORTS_NEWS_SOCIAL_TOKENS` (≤12) or the review-bot token for `SPORTS_NEWS_TELEGRAM_DESTINATION_ID` (`delivery-worker.ts: readSportsNewsConfig, resolveTokens`). `control-target.ts` resolves the single legacy target from ENV. |
| Mode | Auto/Semi/Off lives in `contentpilot_private.sports_automation_modes` **per `(workspace, destination_id)`**; no row = Off. `claim_social_deliveries` only claims rows whose destination has mode semi/auto, image-gate OK, `attempt_count<4`, `FOR UPDATE SKIP LOCKED`, limit 6. |
| Entrypoints | scan run (`worker.ts`), delivery-only cron, post-approval dispatch (`dispatch.ts`, `DISPATCH_TIME_BUDGET_MS`), temporary/persistent Auto (`claim_sports_auto_publish`). All reach the adapter through `sendApproved` / `sendTemporarySportsPost`; Off is re-checked via `assertAutomationNotOff`. |
| Approvals | A Semi request/delivery row stores `destination_id` + `post_version` at approval time (immutable per version). Retargeting would require changing existing rows — forbidden. |
| Worker identity | Single login (`SPORTS_NEWS_WORKER_EMAIL`) registered in `sports_news_workers` and a plain workspace **member** (`can_run_news`). It is **not** Owner/Admin, therefore **not** an implicit HUB manager. |
| CP04 ACL | `assert_hub_access(...,'manager')` guards every channel RPC. `read_channel_credential_ciphertext` therefore **denies the worker** (42501). `social_channels.enabled` is forced `false` by CHECK `social_channels_not_enabled`. Credentials: AES-256-GCM envelope, key `CHANNEL_CREDENTIAL_KEY`, no DB decrypt. |
| Rollback harness | `tests/db/rollback/cp04_rollback.sh` hard-fails when any migration newer than the first CP04 one is not in `CP04_MIGRATIONS` — so **any** CP04.1 migration breaks CI. Adapted in this commit (see §4). |

## 2. Required design (to be built; not built yet)
1. **Route table** `contentpilot_private.sports_delivery_routes(workspace_id, project_id, route 'legacy'|'dynamic', channel_id null, version)`; no row = `legacy` (default unchanged). Single selected `social_channels` row (Telegram, active, not archived), CHECK `route='dynamic' ⇔ channel_id not null`.
2. **Mutual exclusion + switching only while Off**: `set_sports_delivery_route(...)` is Owner-only, requires mode Off (checked in the same transaction under row lock), audited; rollback = set `legacy` while Off. Never fall back automatically on missing/invalid/revoked/archived/disabled credential, failure or ambiguous send.
3. **Enabling a channel** needs a new additive migration relaxing `social_channels_not_enabled` to "enabled only for Telegram and only via the route RPC", with scoped enable/disable.
4. **Worker credential path**: new `SECURITY DEFINER` RPC `read_route_channel_credential(...)` that checks `can_run_news` **and** that the channel is the currently selected route target and enabled, returns ciphertext for that one channel only; decryption server-side with the existing CP04 key. No service-role key, no change to the worker's role, no escalation.
5. **Queue binding**: a dynamic delivery needs a destination identity. Options: (a) mint a `publishing_destinations` row per selected channel (kind telegram) — reuses `publish_deliveries`, claim, dedup, idempotency, but ties token resolution to the route; (b) new delivery table — duplicates the FN11/FN12 queue (rejected: "no new automation engine"). Preferred: (a) with the destination row created by the route RPC, tagged with `channel_id`.
6. **Revalidation before every external call** (scan, delivery-only, manual dispatch, Auto): re-read route + channel (enabled/active/version) + mode + stop inside the claim and again immediately before `adapter.publish`; mismatch → skip with a fixed code, no send. No retry after unknown result (`delivery_unconfirmed` path stays).
7. **Outstanding legacy approvals at cutover**: cutover is **blocked** while any approved/queued/sending delivery exists for the legacy destination (`route_blocked_outstanding_legacy`); the owner must resolve them first. Existing pending approvals keep their stored destination/version; they are never retargeted or resent implicitly.
8. **Roles**: map `hub_members.role` `viewer`→Member (read), `manager`→Admin (manage channels in granted HUBs); workspace Owner stays full control incl. grants. Today workspace Admin is an implicit manager of **all** HUBs (CP04 §1); CP04.1 requires "Admin only in authorized HUBs" — this is a **permission narrowing** for workspace Admins and needs an explicit owner-approved migration plan (existing grants, rollback, no global demotion). Not decided here.
9. **Identity display**: SECURITY DEFINER read of `display_name`/email limited to the Owner of the same workspace, fallback to short opaque label otherwise.

## 3. Blockers / open decisions (owner input needed)
- **B1 Workspace Admin semantics.** Narrowing Admin from "all HUBs" to "granted HUBs" changes existing CP04 behaviour and the legacy workspace permission model; it contradicts "no global demotion" unless gated as per-HUB view only. Needs an owner decision (option: keep implicit Admin for legacy, add the per-HUB role only for CP04 tables via a new column/flag).
- **B2 Verification environment.** The bot PR cannot execute untrusted code; DB/RLS/concurrency tests for items 1–7 can only be proven by independent CI. Several of these functions (`claim_social_deliveries`, `claim_sports_auto_publish`, approval/dispatch) have been replaced many times; changing them without running the existing `tests/db/9x` suites locally is risky and was not attempted.
- **B3 Telegram delivery path for channel targets.** The existing Auto adapter reads a token via `PublisherSecret`; its target pattern must match CP04 channel `target_ref` (`-100…`). Needs confirmation with the existing adapter tests; no live send is allowed.
- **B4 `CHANNEL_CREDENTIAL_KEY`** must be present in the worker runtime (Vercel cron), an owner-side setting this PR must not change.

## 4. Done in this commit
- Roadmap: CP04 → CP04.1 → CP05 … CP10, CP08 keeps multi-channel, legacy single-route transition clarified.
- Rollback harness: CP04 boundary made explicit (`LAST_CP04=20261208100000`); migrations newer than the boundary are no longer "uncovered CP04" failures and are reserved for a separate CP04.1 rollback test (none exists yet because there is no CP04.1 migration). Coverage of the CP04 test is unchanged: same 4 migrations, same fingerprints, same assertions.

## 5. Not done (explicitly)
Route/enable migration, worker credential RPC, revalidation code, role-semantics migration, sidebar/UX changes, new unit/DB/E2E tests, CP04.1 rollback script. Nothing was executed against any platform; no production/preview action; the legacy route is untouched and no cutover exists.
