# CP05 — Platform Intelligence & Content Profiles (audit, design, implementation notes)

Issue #105 · baseline `main` b101904 (CP04.1 + UX hotfix #104 live) · branch `claude/issue-105-20261208-2323` · **draft PR only; no merge/deploy/production migration**.
Scope = configuration only. No variant engine (CP06), queue (CP07), multi-channel send (CP08), analytics (CP09), AI call, live platform call or credential.

## 1. Audit of the existing model (read from code, 2026-12-08)
| Area | Finding |
|---|---|
| HUB | `public.hubs` 1-1 with `content_projects`; Football HUB = `inert=false`, others inert. Display name via `hubDisplayName()` (`src/lib/hubs/display.ts`) — reused, no second resolver. |
| ACL | `hub_access_role(ws, hub)` (CP04.1): **Owner = manager of every active HUB; Admin = exactly the explicit `hub_members` grant; Member = viewer only with a grant; archived/foreign/anon = null**. `assert_hub_access` is the first statement of every RPC. CP05 reuses it unchanged. |
| Channels | `social_channels` (platform telegram/discord/facebook, `enabled` forced false by CHECK), `channel_groups(.brand free text)`, `channel_group_members`. **Groups are organisational; they are NOT a brand source** (a channel may sit in many groups; brand text is free-form). |
| Adapters | `src/lib/publishing/adapters/social.ts`: Telegram text ≤4096 / photo caption ≤1024 (JS `.length`, UTF-16 units), Discord ≤2000 (+ `allowed_mentions:{parse:[]}`), Facebook adapter ceiling 60 000. New channels are **not** destinations and are not used by the worker. CP05 does not touch any of it. |
| Policy docs | PRD CR06/AC06, QC table, roadmap CP05 row, SYSTEM_ARCHITECTURE table row. CP00 deferred official-source verification to CP04/CP05. |
| Stale status | Roadmap still said CP04.1 "chưa hoàn tất / checkpoint thiết kế": **corrected** (CP04.1 + #104 live, owner-verified). IDs CP06–CP10 unchanged. |

## 2. Verified vs unverified platform facts (dated 2026-12-08, read via WebFetch; no live platform call)
Legend: **V** verified technical limit (official docs read) · **A** enforced by our adapter, not claimed as a platform limit · **P** editorial preset (a proposed default, not a platform mandate) · **[U]** unverified.

| Fact | Status | Source / note |
|---|---|---|
| Telegram `sendMessage.text`: 1-4096 characters **after entities parsing** | V | https://core.telegram.org/bots/api (page showed Bot API 10.5, 2026-11-22) |
| Telegram `sendPhoto.caption`: 0-1024 characters **after entities parsing** | V | same |
| Discord Create Message `content`: up to 2000 **characters** | V | https://docs.discord.com/developers/resources/message (301 from discord.com/developers/docs) |
| Discord `allowed_mentions.parse` ∈ {users, roles, everyone}; our adapter sends `[]` | V (parse values) / A (we send empty) | same |
| Length **metric**: platforms say "characters (after entities parsing)"; adapters measure UTF-16 code units. Counting method for Discord is not stated | [U] | Target lengths are therefore *targets in adapter units*, never promises of acceptance |
| Meta Page post: `POST /{page-id}/feed` (`message`,`link`), `/photos` (`url`); Page access token; `pages_manage_posts`, `pages_read_engagement` | V | https://developers.facebook.com/docs/pages-api/posts |
| Meta message length limit | **[U]** not stated in the page read | adapter ceiling 60 000 is internal (A) |
| Meta App Review / Advanced Access requirement | **[U]** not stated | profile ≠ publish capability |
| Telegram/Discord/Meta content & community policies, spam policy, rate limits | **[U]** not read in this milestone | **No compliance guarantee is made.** Listed as the system rule `platform_content_policies_unverified` and surfaced as a warning in every effective preview. |
| Presets: Telegram concise/direct (tone direct, target 600, ≤2 hashtags), Discord community/Markdown (target 900, 0 hashtags, soft CTA), Facebook editorial/careful (target 700, minimal emoji) | P | `contentpilot_private.default_profile_rules` (single source of truth for "restore defaults") |

## 3. Two kinds of rules (owner-approved amendment) — never mixed
| | **EDITORIAL rules** | **SYSTEM rules** |
|---|---|---|
| Stored as | data: `content_profile_revisions.rules` (bounded, typed, normalised) | code constants `src/lib/content-profiles/system-rules.ts`; only `policy_version` + sha256 are registered in `content_policy_versions` (by migration) |
| Who changes | Owner: mandatory flag, per-rule enable/disable, HUB-wide "disable ALL editorial rules", restore defaults, mandatory values. Admin (manager of that HUB): **ordinary** values only | nobody at runtime; a change needs a code change + new policy version + migration |
| Effect | mandatory editorial wins over narrower scopes **while enabled** | **always win**, also over mandatory editorial and over every toggle |
| Examples | tone, hook, target length, format, emoji, hashtags, CTA, language, audience, preferred/avoided terms | technical caps (Telegram 1024/4096, Discord 2000), Discord no mass mention, sensitive-topic ⇒ no emoji, facts integrity, image gates, RLS/ACL, Emergency Stop/dedup/approval/Auto-Publish window |
| Unknown policy | — | flagged `[U]` (`verification:"unverified"`), surfaced as warnings, never converted to certainty |

Owner **cannot** disable system rules; the bulk editorial toggle never touches them (they are not data, so no RPC can address them).

### 3.1 Resolution semantics (pure, deterministic; `src/lib/content-profiles/resolver.ts`)
Scopes broad→narrow: **HUB → Platform → Brand → Channel**. Per field:
1. HUB profile `editorial_disabled=true` ⇒ every editorial field is `disabled_all` (no value). Per-rule states are **not rewritten**; switching back restores exactly the previous per-rule states (lossless).
2. An entry is **ignored and logged** (`blocked`) when an ancestor fixed the field as `mandatory` (enabled mandatory wins) or `disabled` (a disabled field stays disabled for narrower scopes: no hidden inherited reactivation).
3. Else `enabled=false` ⇒ disabled from this scope downward (value kept in data); `enabled=true` ⇒ sets the value; narrower ordinary overrides broader ordinary.
4. Then SYSTEM constraints: `target_length` capped to the technical hard limit (flagged), `emoji=none` on sensitive topics.
Missing scope = no layer (no invented fallback). Duplicate/misordered layers throw. Same input ⇒ same output (golden + property tests, seeded PRNG, no dependency).
Disable semantics by scope: disabling a rule in profile S affects S and every narrower scope; a mandatory ancestor makes narrower entries (incl. their disabled marker) inert, so the Owner disables at the scope that owns the mandatory entry.

### 3.2 Brand scope (explicit, deterministic)
`channel_brand_assignments(channel_id PK, brand_key)`: **a channel has at most one brand**, set explicitly by an Owner/granted Admin manager (`assign_channel_brand`), validated `^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$`. Brand profiles are keyed by `(hub, brand_key)`. Brand is never inferred from group membership or `channel_groups.brand`. Ambiguity is impossible by primary key; an archived/unknown channel or **archived ancestor profile makes resolution fail closed** (22023/CP404), never silently skipped.

## 4. Data model (migration `20261210090000_cp05_content_profiles.sql`, additive)
- `content_profiles` (scope hub|platform|brand|channel; shape CHECK; composite FKs to `hubs` and to `social_channels(ws,hub,id,platform)`; unique target index ⇒ one profile per target; ≤500 per HUB; `current_revision` pointer only moved by RPC).
- `content_profile_revisions` PK `(profile_id, revision)`; `kind` ∈ create/edit/rule_toggle/editorial_all_off/editorial_all_on/restore_defaults; `rules` jsonb ≤8 KiB + `rules_hash` sha256. **Immutable**: trigger refuses UPDATE/DELETE/TRUNCATE, API roles hold SELECT only.
- `content_profile_snapshots`: composite FKs to **every** ancestor `(profile, revision)` (hub/platform/brand/channel), the channel+platform, and `(policy_version, policy_hash)`; `ancestry_hash` unique per HUB ⇒ idempotent; immutable. This is the CP06 `profile_revision_id` contract: CP06 stores a snapshot id, and the effective profile is recomputed by the pure resolver from the referenced revisions + policy, so later ancestor edits never change history. **CP05 creates no variant and selects/sends nothing.**
- `content_policy_versions`: `cp05-2026-12-08` ↔ sha256 of the system catalogue (a unit test asserts the TS hash equals the migration literal).
- RPCs (all SECURITY DEFINER, `search_path=''`, `assert_hub_access` first): `create_content_profile`, `save_content_profile_revision` (expected-revision ⇒ `40001`), `set_content_profile_rule_enabled|mandatory`, `set_hub_editorial_disabled`, `restore_content_profile_defaults` (Owner-only, role checked before anything else), `set_content_profile_status`, `assign_channel_brand`, `get_channel_profile_ancestors`, `create_content_profile_snapshot`.
- Non-owner saves go through `assert_ordinary_edit`: the mandatory flag, `enabled`, mandatory values, removal of a mandatory/disabled rule and `editorial_disabled` must equal the previous revision (stale write, direct RPC, lower scope and assignment cannot bypass).
- Audit: existing `hub_audit_events` (actor, fixed action code, profile id, `r<rev>:<kind|field>`); **never rule values**. Actions: profile_create/edit/rule_on/rule_off/rule_lock/rule_unlock/all_on/all_off/restore/archived/active/snapshot, brand_assign/clear.
- Authorization matrix: Owner all (HUB profile, toggles, mandatory); Admin: create/edit/assign/archive ordinary profiles **only in HUBs with an explicit manager grant**, read in viewer-granted HUBs; Member: read in granted HUBs; no grant / archived HUB / other workspace / anon: denied (RLS + RPC, independent of the UI). No service-role key.
- Profile activation changes nothing at runtime: no destination, no `enabled` channel, no worker/mode/automation read. Legacy single-channel worker and inert HUB status untouched.

## 5. Rollback
Production default = **app-only** (deploy previous code; additive tables stay, nothing reads them). Manual `supabase/rollback/20261210090000_cp05_content_profiles_down.sql` for disposable DBs. `tests/db/rollback/cp05_rollback.sh`: catalog fingerprint before CP05 == after apply+down == after apply/down/re-apply (+ data checksums, + rollback with data). The CP04/CP04.1 harness (`cp04_rollback.sh`) is unchanged except that it recognises the CP05 migration name.
Feature default/rollback: no profile exists after migration (nothing is backfilled); "restore defaults" is an Owner action that appends a revision (never mutates history).

## 6. Residual risks / gaps
- Platform policy documents and rate limits [U]; Meta length / App Review [U]; Discord counting method [U].
- `policy_version` is registered by migration; the effective preview recomputes from code of the running deployment (a code-only change of system rules without a new version is caught by the hash unit test).
- Snapshot UI/consumers arrive with CP06; here only the RPC + tests exist.
- Profile configuration ≠ publication capability: Discord/Facebook remain connection/profile only.

## 7. UI (CP05.4)
Route `/w/:ws/hubs/:hub/profiles` (404 without a HUB role). Sidebar group "Content Profiles → Hồ sơ nội dung" is shown only for HUBs the user is authorized for (same `hub_access_role` as Social Channels; no entry, not even "Sắp có", otherwise; HUB name hint only when several HUBs). Overview/HUB/Platform/Brand/Channel tabs with paginated lists (20/page), create, edit (server rebuilds rules from the current revision, never trusting flags from the browser), revision history, brand assignment, effective preview with provenance/blocked entries/technical limit/warnings, locked system-rule list (with `[U]` flags) visually separate from editorial rules, Owner-only per-rule toggle/mandatory, HUB-wide switch (explicit confirmation to disable) and restore defaults (confirmation). Viewers see read-only pages. Existing Blue design system classes only; no new dependency.

## 8. QC evidence (this branch, local, no network to platforms)
- `npm run check` (lint + typecheck + vitest + build): pass (1736 tests; 2 pre-existing lint warnings in e2e files).
- Disposable PostgreSQL (**18.x** — the only server available in the agent sandbox; the owner asked for 17, so a PG17 run must come from CI): CP05 suite `99g` 81 assertions, all earlier suites 10–99f pass, concurrency scripts (incl. new `content_profile_revision.sh`) pass, `cp04_rollback.sh` and new `cp05_rollback.sh` pass. `20_content_management.sql` fails on PG18 only at one pre-existing assertion (`23001` vs expected `23503` for `ON DELETE RESTRICT`), unrelated to CP05 and untouched.
- Not run here: browser E2E (3 browsers) — requires a local Supabase/app; no new E2E suite was added and workflows were not edited, so the e2e-on-demand workflow exercises only existing suites. Gap: real UI create/edit/history/assignment/Owner-vs-Admin-vs-Member/theme/mobile flows are covered by page/action unit tests and DB tests only.

## 9. Follow-up (QC round 1, PR #106)
- PG17 CI failure (`20_content_management.sql` exact `authenticated` SECURITY DEFINER allowlist): the allowlist now contains exactly the 10 CP05 public RPCs (`create_content_profile`, `save_content_profile_revision`, `set_content_profile_rule_enabled|mandatory`, `set_hub_editorial_disabled`, `restore_content_profile_defaults`, `set_content_profile_status`, `assign_channel_brand`, `get_channel_profile_ancestors`, `create_content_profile_snapshot`). Each is granted to `authenticated` only (revoked from public/anon/service_role) and runs `assert_hub_access` first; the helper functions in `contentpilot_private` are not granted. The `anon`-denial and `search_path` assertions are unchanged.
- Resolver: `EffectiveProfile.systemConstraints.emoji` (`"none"` on sensitive topics) is exposed independently of editorial state, including under the Owner's "disable all" switch (editorial fields stay `disabled_all` without values; per-rule states untouched; snapshot semantics unchanged because it is derived, never stored). The preview shows it (`preview-system-emoji`).
- Browser E2E: new suite `tests/e2e/content-profiles.cjs` (`npm run test:e2e:local -- content-profiles`). **Correction (round 2):** the on-demand workflow does NOT take arbitrary suite names — it allow-lists `hub-management|smoke|entry-routing|content|agent-ui|approval-ui|bulk-approval|profiles|automation-qa` and the label run defaults to `hub-management`, so `content-profiles` was unreachable from CI. Without editing the workflow, `scripts/e2e-local.sh` now runs `content-profiles` right after `hub-management` (and in the default list). Follow-up for the Owner: add `content-profiles` to the workflow allow-list/choice options (workflow edit needs approval; the bot cannot make it).

## 10. QC round 2 decisions (PR #106)
- **Expected revision**: every revision RPC (`save`, `set_..._enabled`, `set_..._mandatory`, `restore_defaults`, `set_hub_editorial_disabled`) rejects `NULL` with `22023` after the access check, and compares with `IS DISTINCT FROM` (stale ⇒ `40001`; the initial HUB toggle requires exactly `0`). `NULL` can no longer slip through `<>` (which yields NULL, i.e. "not true").
- **Brand scope (issue #105)**: a brand is *defined by its active `brand` content profile in the same HUB* (there is no brand table and `channel_groups.brand` is never used). `assign_channel_brand` requires such an active profile (nonexistent, archived or other-HUB key ⇒ `22023`). Assignment stays explicit, one brand per channel.
- **Owner controls cannot be bypassed by assignment or status**: a non-Owner cannot reassign/clear a channel whose *current* brand profile carries Owner-controlled state (a mandatory rule, a disabled rule or the HUB switch), nor archive/restore any such profile (`42501`). Moving *into* a brand is allowed (it only adds that brand's rules). Owner is unrestricted. Archived ancestors still fail resolution (never skipped).
- **Fail closed, consistently**: `get_channel_profile_ancestors` (preview) and the snapshot writer both raise `22023` when no profile applies, when an ancestor is archived, or when the channel's assignment points to a missing/archived brand profile (e.g. a dangling row).
- **Snapshot coherence**: `assign_channel_brand` and `create_content_profile_snapshot` take the same per-channel advisory lock, and the snapshot takes `brand_key` only from the ancestor rows (the second brand read was removed), so `brand_key` and `brand_revision` always belong together. Concurrency test: `tests/db/concurrency/content_profile_revision.sh`.
- No public RPC added/removed, so the exact SECURITY DEFINER allowlist in `tests/db/20_content_management.sql` is unchanged; the new private helper `contentpilot_private.profile_has_owner_controls(uuid)` is not granted to any API role. The migration was edited in place because it has never been applied to any real database (draft PR); the down script drops the new helper.
- Official policy sources: Telegram Bot API page was fetched but the tool truncated it before the `sendMessage`/`sendPhoto` sections, so the limits stay as previously recorded (verified 2026-12-08 by the earlier run); this round could not re-verify them. Discord/Meta not re-fetched: **unknown** this round; `[U]` flags unchanged.
