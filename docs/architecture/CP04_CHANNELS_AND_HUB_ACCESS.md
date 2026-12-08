# CP04 — Per-HUB authorization, Social Channels & Groups

Status: implemented on branch `claude/issue-94-20261207-2044` (draft PR, not merged, **no production migration**). Base: `main` da8ca6e.
Migrations: `20261207090000_hub_access_control.sql` (authorization FIRST), `20261207100000_social_channels.sql`.
Later migrations: `20261208090000_channel_group_rename.sql`, `20261208100000_channel_credential_envelope_health_version.sql`.
Manual down scripts (disposable DB only; production rollback is app-only, see §10): `supabase/rollback/*_down.sql`, applied in reverse migration order.

## 1. Authorization model (new CP04 data only)
| Actor | Access to a HUB's channels/groups/credentials |
|---|---|
| Workspace **Owner / Admin** | implicit `manager` of **every active HUB of their workspace** (computed from `workspace_members`; no row; demotion removes it at once) |
| Ordinary **member**, no grant | **none** (fail closed): zero rows via RLS, every RPC → `42501` |
| Member with `hub_members.role='viewer'` | read channels/groups (never credentials/ciphertext), no writes |
| Member with `hub_members.role='manager'` | manage channels, groups, credentials of **that HUB only** |
| Other workspace / anon | none; a foreign HUB id is never addressable (`(workspace_id, hub_id)` composite lookups) |
| Any role on an **archived** HUB | **none** (Owner/Admin get `CP404`); data is kept, nothing is deleted |

Grant semantics: only Owner/Admin call `grant_hub_member` / `revoke_hub_member` (idempotent, audited). Grantee must be a plain `member` of the same workspace
(composite FK `(workspace_id,user_id)→workspace_members`, cascade: leaving the workspace drops the grant). Granting Owner/Admin is refused (they already manage all HUBs).
No backfill: after migration **nobody but Owner/Admin has access**. Enforcement = RLS (`has_hub_access`) + `contentpilot_private.assert_hub_access` as the first statement of every RPC. The UI/Server Actions only hide controls.

### Scope and legacy exceptions (not claimed as isolated)
Per-HUB authorization applies **only** to the CP04 tables: `hub_members`, `hub_audit_events`, `social_channels`, `channel_groups`, `channel_group_members`, `channel_credentials`.
Still **workspace-level, unchanged**: Football news/automation/FN11/FN12 data and RPCs, Content Studio (`content_projects/posts`), `publishing_destinations`, approvals, existing worker env-targeting.
A member without a HUB grant can still see the active HUB in the registry list (CP03 behaviour) and legacy Football/Content Studio data of that workspace. CP04 does **not** claim per-HUB isolation for them.

## 2. Data model (all scoped by `(workspace_id, hub_id)` composite FKs)
- `social_channels` → `hubs(workspace_id,id)`; unique `(workspace_id,hub_id,platform,target_ref)`; target shape = existing adapter patterns; `enabled` forced `false` by CHECK (**channels cannot be enabled in CP04**, not destinations, not wired to publisher/worker, no `publishing_destinations` row, no ENV read/inherit/backfill).
- `channel_groups` (by platform and/or brand, ≤200 per HUB) and `channel_group_members` with composite FKs to **both** group and channel of the same HUB; trigger refuses archived rows and platform mismatch.
- `channel_credentials` → channel composite FK; no API role can SELECT it (RLS on, no policy, grants revoked even from `service_role`).
- Bounds: ≤1000 channels/HUB, ≤100 ids per bulk call (all-or-nothing; any id outside the HUB aborts), list pages of 20 (max page 500), group list ≤200.
- No DELETE exists: channels/groups are archived/restored; credentials are revoked (ciphertext wiped, metadata kept).

## 3. Credential lifecycle & encryption (choice: application-level AES-256-GCM, not Supabase Vault)
Create → rotate → revoke (`store_channel_credential` with optimistic version, `revoke_channel_credential`). The server encrypts with `CHANNEL_CREDENTIAL_KEY`
(32-byte base64, HKDF-SHA256 per-credential subkey, AES-256-GCM, AAD = workspace|hub|channel|version) and stores **ciphertext only**.
- **Why not Vault**: Vault decrypts inside the database for any SECURITY DEFINER caller and requires project-level extension/key settings we must not change, and cannot be reproduced on the disposable test DB. With app-level encryption the database, backups (`database-backup` workflow) and any SQL-level leak cannot reveal a token; the server key alone is useless without the rows.
- **Least privilege**: the DB has no key and **no decrypt/plaintext RPC exists** (tested). `read_channel_credential_ciphertext` returns opaque ciphertext to a HUB *manager's own server session* for the health check (useless without the key; AAD binds it to its channel/version). Browser calls to it return only ciphertext and only to managers. No service-role key is used anywhere.
- **Fail closed**: no/short/invalid key → `CredentialKeyError`; saving/using a token is refused, nothing stored; UI disables the form.
- **Non-disclosure**: token is read in a Server Action, encrypted, discarded; never returned, put in a URL, log, error or audit (audit stores fixed action codes only). Tests assert this.
- **Master-key rotation**: set new `CHANNEL_CREDENTIAL_KEY`, keep old as `CHANNEL_CREDENTIAL_KEY_PREVIOUS`, re-enter tokens, drop the previous key. **Operator action required**: `CHANNEL_CREDENTIAL_KEY` must be set in Vercel *by the owner* before tokens can be stored (this PR changes no Vercel/Supabase setting).
- Residual risk: the app server holds the master key; compromise of the server process exposes tokens it decrypts. Key custody/KMS is a deployment decision for the owner.

## 4. Health check (server-only, read-only) — `src/lib/channels/health.ts`
Fixed origins only: `https://api.telegram.org`, `https://discord.com`, `https://graph.facebook.com`. GET only, ≤3 requests/check, 8 s timeout, `redirect:"error"`, body ≤64 KiB, 15 s per-channel cooldown, safe codes only.
It **never** calls send/post/edit methods; tests with a mocked `fetch` assert every call is a GET on an allowed origin and no send-like path. Identity/read result is stored separately from `publish_permission`
(`unverified` | `indicated` | `denied`). The recorded health is informational and is **not** an authorization/publish gate (a manager could call `record_channel_health` directly).

| Platform | Calls | Official source | Verified |
|---|---|---|---|
| Telegram | `GET /bot<token>/getMe`, `getChat?chat_id=`, `getChatMember?chat_id&user_id=<bot id>` | https://core.telegram.org/bots/api (request format GET/POST; getMe "testing your bot's authentication token"; getChat "up-to-date information about the chat"; getChatMember "only guaranteed to work for other users if the bot is an administrator"; `can_post_messages` right referenced for channel posting) | getMe/getChat/getChatMember text read 2026-12-07. Exact field list of `ChatMemberAdministrator` **not** read in full → `indicated` is a hint, not proof |
| Discord | `GET /api/v10/users/@me` (Bot token), `GET /api/v10/channels/{id}` | https://docs.discord.com/developers/resources/user , …/resources/channel (redirected from discord.com/developers/docs) | Endpoints exist. Docs page did **not** state bot-token header format or Get-Channel permission needs in the excerpt read → `Authorization: Bot` follows existing adapter; **SEND_MESSAGES not verifiable read-only → always `unverified`** |
| Facebook Page | `GET /{version}/{page-id}?fields=id,name` with `Authorization: Bearer` | https://developers.facebook.com/docs/pages-api/posts (needs Page token + `pages_manage_posts` etc.), https://developers.facebook.com/docs/graph-api/overview (quarterly versions; examples use `access_token` param) | **Gaps**: docs read do not describe the Page-node read request nor the Bearer header (adapter already uses Bearer; Graph examples use `access_token`); whether `pages_manage_posts` needs **App Review/Advanced Access is UNKNOWN**; publish permission always `unverified` |
No live request was made against any platform (no network in tests, no live credentials). Real behaviour of these three calls is unverified until the owner supplies a throw-away bot/page.

## 5. Existing adapter audit (`src/lib/publishing/adapters/social.ts`)
Telegram `sendMessage/sendPhoto` (needs `-100…` target), Discord `POST /channels/{id}/messages` with `allowed_mentions:{parse:[]}`, Facebook `/{page}/feed|photos`; all use `redirect:"error"`, 15 s timeout, `PublisherSecret`.
They read tokens from `SPORTS_NEWS_SOCIAL_TOKENS` (ENV) via the legacy worker and are **untouched**: new channels are not registered as destinations and are never used by the publisher/worker. No evidence in the repo that Discord/Facebook were ever sent live [U].

## 6. Football / UX refinement
Settings: title **Quản lý HUB**, description and note as approved; Football card shows **Football HUB** / “Quản lý và đăng tải tin tức bóng đá.” as presentation only (stored project name/data not rewritten); slug hidden on cards (kept in DB); Football cannot be archived or renamed from this screen; “HUB đang hoạt động” and “Auto Post: chưa bật” are separate badges (Auto Post is only asserted for new HUBs that cannot run it; Football's Auto Post state is not claimed here).

## 8. E2E coverage (round 4) and open gaps
The on-demand workflow (`e2e-on-demand.yml`, not modified) runs ONE suite per run: default `hub-management` (also used by the `e2e-on-demand` label); `workflow_dispatch` can pick another from a fixed list. `channels` is therefore **not** a separate suite: CP04 cases live in `tests/e2e/hub-management.cjs` (section 8/8b) and run with the existing harness (`scripts/e2e-local.sh` now exports a local-only dummy `CHANNEL_CREDENTIAL_KEY`; dummy tokens only).
Covered: exact approved HUB copy (title, new-HUB note, access note, placeholders, separate badges, slug hidden, no fabricated KPI); create Telegram/Discord/Facebook channels (validation, duplicate, enabled=false, zero `publishing_destinations`); credential save/rotate/revoke (ciphertext only, token never rendered, masked input); groups, platform filter, tampered query params, pagination (20/page), bulk add/archive, platform-mismatch refusal; ACL negatives (no-grant member, viewer, manager, revoke, grant not extending to another HUB, outsider, foreign HUB id, archived HUB even for Owner); desktop/mobile × Light/Dark overflow on the channels page with a long unbroken name.
**Not exercised (by design):** the "Kiểm tra kết nối" button — it issues real GET requests to platform APIs and the harness has no mock for server-side `fetch`; the health logic is covered by `src/lib/channels/health.test.ts` with a mocked `fetch`. No claim is made that platform endpoints work live.
**Status of this round:** E2E written but **not executed** by the agent (the action refuses untrusted PR code execution); it must be run via the owner-triggered `e2e-on-demand` workflow. Platform-endpoint verification and Meta App Review/permission questions remain as listed in section 4 (unverified, no re-read of official docs this round).

## 9. Round 7 — UI gaps closed, acceptance comparison, endpoint evidence
**Added (not executed by the agent; independent CI/E2E must validate):**
- Migration `20261208090000_channel_group_rename.sql`: `public.update_channel_group` (manager only via `assert_hub_access` first, composite lookup, `CP404` for foreign group/archived HUB, unique name → `23505`, audit code `group_renamed`; execute granted to `authenticated` only). Rollback: `supabase/rollback/20261208090000_channel_group_rename_down.sql` (run before the `social_channels` down script). Allowlist in `tests/db/20_content_management.sql` extended by exactly this one RPC (equality kept).
- UI (`channels/channel-manager.tsx`): rename channel, rename group, archive/restore the selected group, "Chọn tất cả trang này" (current page only, max 100, toggles off). All hidden for viewers; the database enforces the real ACL.
- Tests: DB assertions (rename, case-insensitive uniqueness, blank, cross-HUB, viewer, no-grant, archive/restore) in `99d_hub_access_channels.sql`; E2E cases for channel rename, group rename/archive/restore and select-all in `hub-management.cjs`.

**Legacy FN11/FN12 audit:** no legacy file, RPC or table touched in this round (new function only; existing allowlist entries unchanged). Existing FN11/FN12 DB/unit suites run in the same independent CI. **Rollback coverage:** each CP04 migration has a manual down script (3 total, order: group_rename → social_channels → hub_access_control); not executed anywhere.

**Official endpoint evidence (read 2026-12-08, partial):**
| Item | Read | Not verified |
|---|---|---|
| Telegram | https://core.telegram.org/bots/api: "We support GET and POST", URL form `https://api.telegram.org/bot<token>/METHOD_NAME`, HTTPS only | Fetch covered only the first ~100k of 640k characters: getMe/getChat/getChatMember text and `ChatMemberAdministrator.can_post_messages` **not re-read**; `indicated` stays a hint |
| Discord | https://docs.discord.com/developers/resources/channel: `GET /channels/{channel.id}` "Get a channel by ID. Returns a channel object." | No required permissions, error list or bot `Authorization` header format on the page read → SEND_MESSAGES remains `unverified` |
| Meta | https://developers.facebook.com/docs/pages-api/posts: Page access token; permissions listed as a set: `pages_manage_engagement`, `pages_manage_posts`, `pages_read_engagement`, `pages_read_user_engagement` (+`publish_video` for video) | Page didn't mention App Review/Advanced Access (only the Page Public Content Access feature for other-Page reads) → **App Review requirement UNKNOWN**; Page-node read request and Bearer header not documented there |
No live platform request was made. Nothing here is claimed as verified live.

**Issue 94 acceptance (what this PR can show):** per-HUB ACL (DB-enforced), channels/groups lifecycle incl. rename/restore/bulk, encrypted credentials with no plaintext path, inert HUB (channels disabled, no destinations), approved HUB copy, desktop/mobile Light/Dark E2E. **Open:** live platform verification, Meta App Review status, `CHANNEL_CREDENTIAL_KEY` set by the owner in Vercel, "Kiểm tra kết nối" not E2E-exercised (no fetch mock), owner visual UX acceptance.

## 10. Final QC (round 8) — hardening and rollback policy

**Migration `20261208100000_channel_credential_envelope_health_version.sql`** (additive; replaces two RPC bodies, no table/data change):
- `store_channel_credential` now accepts only the app's envelope `v1.<keyId>.<salt22>.<iv16>.<tag22>.<body>` (base64url segments of 16/12/16-byte salt/iv/tag) and `p_key_id` must equal the envelope key id. A raw platform token or free text is refused (`22023`). **Limitation:** the database has no key, so it validates shape only and cannot prove the bytes are valid AES-GCM; a manager calling the RPC directly can store a well-formed but undecryptable envelope, which only breaks that channel's own health check (decrypt fails closed). Authenticity is enforced solely by the app-side GCM tag/AAD.
- `record_channel_health` takes `p_credential_version` (the version the check decrypted). If the credential was rotated or revoked meanwhile, the result is refused with `40001` (mapped to the safe `conflict` category) and cannot overwrite the reset status. Health remains informational, never an authorization/publish gate; only fixed codes/vocabularies, no plaintext.

**Rollback policy.** Production default rollback is **app-only**: deploy the previous code and keep every CP04 table and its data (all changes are additive and inert; channels cannot be enabled). The four `supabase/rollback/*_down.sql` scripts (order: `20261208100000` → `20261208090000` → `20261207100000` → `20261207090000`) are for **disposable databases only**; against a real database they destroy channels, groups, credential ciphertext and HUB grants/audit and require explicit owner approval plus a prior export.

**Rollback regression (in the existing harness, no workflow change):** `tests/db/rollback/cp04_rollback.sh`, invoked last by `scripts/test-db.sh` after the normal suite and the concurrency tests. It creates its own scratch database (dropped on exit; never touches the main test DB), builds the pre-CP04 schema with the legacy-data hooks, fingerprints schema (columns, ACLs, RLS, policies, function bodies, triggers, constraints, indexes, types) and every legacy table (row count + checksum), applies the 4 CP04 migrations, runs the 4 down scripts in reverse, requires identical fingerprints, re-applies the migrations, runs `99d_hub_access_channels.sql` on top, and rolls back again with CP04 data present (schema must again equal the pre-CP04 state). It fails if a new migration newer than the first CP04 one is not listed in the script. **Evidence status:** not executed locally (shell execution restricted on this bot PR); the independent CI DB job is the evidence.

## 7. Tests
`tests/db/99d_hub_access_channels.sql` (no-grant member, viewer/manager, cross-HUB, cross-workspace, archived HUB, direct table/RPC access, grant/revoke, credential non-disclosure/rotation/revocation, composite FKs, bulk/caps), unit tests in `src/lib/channels/*.test.ts` and the action/UI tests, e2e cases appended to `tests/e2e/hub-management.cjs`.
