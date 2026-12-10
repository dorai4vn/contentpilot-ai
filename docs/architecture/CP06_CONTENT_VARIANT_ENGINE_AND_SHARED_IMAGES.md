# CP06 — Content Variant Engine & Shared Images (DESIGN ONLY)

Issue #112 · Baseline `main` = `2e4e3b5fab56bdcda4c65c861ec6f59536492489` (CP05 UI release `3a6abb5`, README `9e2e229`, plugin/workflow updates up to #110). **Revision 2** (Independent Design QC "REQUEST CHANGES" on head `3b62a19`): every amendment is merged into the normative sections below; there is no amendment appendix and no section that contradicts another.
Status: **design gate. This document is the only change. No runtime, SQL migration, schema/type, UI, workflow, ENV, dependency, flag or README change. It does not authorise `GO CP06 IMPLEMENTATION`; the Owner decides after review.**

Evidence tags: **[V]** verified in source/migration/test at the baseline commit (path/symbol/line given) · **[A]** proposal in this design (nothing tagged [A] exists in `main`) · **[U]** unresolved / not verified. No production access, no model call, no image/search call, no live RSS scan, no social send and no credential were used to write this document.

---

## 0. Scope, exclusions, method

**In scope (CP06):** canonical story + claim-bound facts, channel selection snapshot, per-channel variant generation (batch by platform), variant QC/regenerate, shared image asset chain (RSS → original article → Internet search only if both fail, CR13), generation token budget, schema/RLS/RPC proposal, acceptance traceability.

**Explicitly excluded** (Owner issue #112 §7): UI redesign, manual Content Studio publish, AI Agent changes, any new publisher, queue/leases (CP07), approval/delivery/Auto-Post behaviour and quota (CP08), analytics UI (CP09), scale/production capacity claims (CP10), flag flips, cut-over of the working FN12 worker, AI-generated images, AI image analysis, paid image services. CP06 writes **no** `publish_deliveries`, `content_publish_requests` or approval rows, and designs **no** queue, lease or delivery code.

**Method.** Sources read: `CLAUDE.md`, `AGENTS.md`, `docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`, `docs/product/{PRODUCT_ROADMAP,PRODUCT_REQUIREMENTS,SYSTEM_ARCHITECTURE,QUALITY_STANDARDS,SCALING_STRATEGY}.md`, `docs/architecture/{CP04_1_DYNAMIC_CHANNEL_DESIGN,CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES,ipl-image-pipeline,sports-news}.md`, and the source/migrations cited per row. Revision 2 re-read, with line numbers: `supabase/migrations/20261206090000_hub_registry.sql`, `…20261207100000_social_channels.sql`, `…20261209090000_cp04_1_roles_and_delivery_route.sql`, `…20261210090000_cp05_content_profiles.sql`, `src/lib/sports-news/event-identity.ts`, `image-budget.ts`, `image-acquisition.ts`, `safe-fetch.ts`. Open PRs at start: #88 and #40 (unrelated). EGM review evidence: Appendix D.

---

## 1. Audit — what exists, what is reused, what is a gap

| # | Area | Verified fact [V] (path / symbol) | CP06 decision |
|---|---|---|---|
| A1 | FN12 worker is **single-destination** | `src/lib/sports-news/worker.ts` `runSportsNews` → `executeSportsNews`: Off check (`readAutomationMode`), `begin_sports_scan` gate, `resolveDeliveryTokens`, `autoTarget` = one Telegram destination, `postsPerScan` (default `SPORTS_NEWS_OUTPUT_PER_SCAN = 2`, `scoring.ts`), one `writeSportsDraft` per item. `SPORTS_NEWS_DRAFT_CALL_BUDGET = 10` per scan (`scoring.ts`). | **Preserve unchanged and live. Do not rewrite, cut over or touch.** CP06 adds an isolated engine with **no call path from `worker.ts`/`delivery-worker.ts`** (§3.4). |
| A2 | Canonical event / dedup | `event-identity.ts`: `EVENT_IDENTITY_VERSION = "event-v4"`, `buildEventIdentity`, `classifyEvent` (`new`/`duplicate`/`follow_up`, returns `matched`), `eventKey`, `clusterKey`, `extractFacts`, `manualReviewReason`. Stored in `public.sports_news_event_matches` (`event_key`, `matched_event_key`, `reasons`, `evidence`; unique `(project_id, source_url, decision)`) and `public.sports_news_items` (PK `(project_id, source_url)`). **The key never embeds a project**: match `eventKey = hash([clusterKey, scores, facts])` (`event-identity.ts` L339–342), person `eventKey = hash([clusterKey, status, facts])` (L357–360), unresolved key = `hash([version,"unresolved",titleFolded,date])` (L312). | **Reuse `eventKey` as the canonical-story natural key** scoped by HUB (§2.1). Facts today are *strings from fixed patterns* (`"fee:50m"`), not addressable claims → gap G1. |
| A3 | Score | `scoring.ts` `scoreSportsNews`, `calculateNewsScore`, `SPORTS_SCORING_RUBRIC`; `sports_news_scoring_configs`. | Reuse as the "story selected" input; CP06 does not re-score. |
| A4 | Editor / caption QC | `editor.ts`: `draftSchema` (`z.strictObject`, title ≤80, body ≤1200), `SPORTS_CAPTION_BUDGET = 1000`, `writeSportsDraft`, `normalizeSportsCaption`, `countEmoji`, `isSensitiveCaption`, `pickContextEmoji`, `CaptionResponseError`. `caption-quality.ts`: `validateSportsCaption`, `numbers()`, reject reasons `low_information_source`, `ungrounded_number`, `invented_quote`, `meta_language`, `generic_filler`, `repeated_phrasing`, `MIN_SOURCE_CHARS = 30`. | **Reuse the pure QC helpers** by import (emoji, sensitive, `numbers()` as a *secondary* check). Gaps: G2 one caption per call, single language, no per-channel output id, token-membership grounding only (insufficient, §2.3). |
| A5 | Image acquisition (IPL, live) | `image-acquisition.ts` `acquireSourceImage`, `discoverCandidates`, `rejectCandidateReason`, `isPrivateAddress`; `MAX_BYTES = 5_000_000` (L74), `MAX_SIDE = 8000` (L78), `TIMEOUT_MS = 8000` (L82), `sharp(..., { limitInputPixels: MAX_SIDE * MAX_SIDE })` ⇒ **64 MP decoded cap** (L338, L351), manual redirects ≤3; `image-budget.ts` `IMAGE_MAX_CANDIDATES = 5`, `IMAGE_SCAN_BUDGET_MS = 90_000`; `image-policy.ts` `IMAGE_POLICY_VERSION = "ipl-1.0"`. Validation resolves DNS with `lookup` then `fetch` (resolve-then-connect window) **[V]**; `safe-fetch.ts` `createGuardedLookup` (L18) validates every address at connect time for RSS XML. | **Legacy FN12 image code stays unchanged (live).** CP06 does **not** call `acquireSourceImage`/`assertSafeUrl` for any new path; its own fetcher is connect-time guarded for **every** CP06 acquisition path (RSS, article, search, rights page), §6.3. Hardening the legacy path = separate security issue (§6.7). Gap G3: no search step; G4: legacy resolve-then-connect window. |
| A6 | Image evidence / dedup | `contentpilot_private.sports_image_evidence (post_id, post_version, image_sha256, policy_version)`; `attest_sports_image` (recomputes SHA-256; for `ipl-1.0` refuses a same-workspace duplicate within 30 days under `pg_advisory_xact_lock(workspace, sha256)`); `NO_IMAGE_SKIP_CODES`. Bytes live as base64 in `sports_news_items.image_base64` (≤2 000 000 chars) / `sports_news_revision_photos`. | Reuse IPL byte checks (pure functions) and the duplicate rule **without weakening**. Gap G5: evidence is per `(post, version)`, not per story/asset. |
| A7 | Channels & eligibility | `public.social_channels`: `platform ∈ telegram|discord|facebook`, `status`, `enabled`, `credential_status`, `credential_version`, `health_status`; unique `(workspace_id, hub_id, id)` (`20261207100000_social_channels.sql` L59), unique `(workspace_id, hub_id, platform, target_ref)` (L60) and **unique `(workspace_id, hub_id, id, platform)`** (`…cp05_content_profiles.sql` L21). `hub_access_role` (CP04.1 L23–42): workspace Owner ⇒ `manager`; Admin ⇒ only the role granted per HUB (`manager`/`viewer`); Member ⇒ `viewer` only with a grant; archived HUB ⇒ null. `assert_hub_access(ws, hub, min)` (L45–54, `42501`, Owner gets `CP404`). `route_send_state` is per route destination, Telegram only. | Gap G6: **no multi-channel eligibility predicate exists**. CP06 defines a *selection-time* predicate (§3.1), explicitly not send authority; CP08 must recheck. |
| A8 | CP05 profiles/snapshots | `content_profile_snapshots` (CP05 L115–147: immutable; `unique (workspace_id, hub_id, ancestry_hash)`; **FK `(workspace_id, hub_id, channel_id, platform)` → `social_channels (workspace_id, hub_id, id, platform)`**; `(policy_version, policy_hash)` FK; four `(workspace_id, hub_id, profile_id, revision)` FKs). `public.create_content_profile_snapshot(ws, hub, channel, policy_version, policy_hash)` (L619): `assert_hub_access(…,'manager')`, takes **only** `pg_advisory_xact_lock(hashtextextended('content_profile_snapshots:' || channel_id, 0))` (L628), returns the existing snapshot id when the ancestry hash matches. `assign_channel_brand` (L561): same channel lock (L571) → then `content_profiles` row locks `for update` ordered by id (L579–581). Profile create / editorial-disable take `pg_advisory_xact_lock(hashtextextended('content_profiles:' || hub_id, 0))` (L393, L496). Owner-only checks use `has_workspace_role(ws, array['owner'])`. TS: `resolveEffectiveProfile`, `POLICY_VERSION = "cp05-2026-12-08"`, `SYSTEM_RULES`, `technicalLimit(platform, hasImage)`. | **Consume** snapshots; never re-implement resolution. Snapshot id is a PK only; CP06 needs one additive unique on the snapshot table to bind channel **and** platform (§3.1, the only CP05 touch). |
| A9 | Publish side | `publish_deliveries`, `content_publish_requests`, `claim_social_deliveries`, `sports_automation_modes`, `sports_delivery_routes` (advisory key `hashtextextended('automation:' || workspace || project, 0)`). | **Untouched.** CP06 neither reads nor writes them. |
| A10 | DB test harness | `scripts/test-db.sh` (`npm run test:db`), `tests/db/*.sql` (latest `99g_cp05_content_profiles.sql`), `tests/db/concurrency/*.sh`, `tests/db/rollback/cp05_rollback.sh`, `supabase/rollback/*_down.sql`. | Reuse; CP06 adds `99h_cp06_*`, `concurrency/cp06_*.sh`, `rollback/cp06_rollback.sh` (§8). |
| A11 | HUB ↔ project | `public.hubs` (`20261206090000_hub_registry.sql` L24–44): `project_id uuid not null`, `unique (workspace_id, project_id)`, composite FK `(workspace_id, project_id)` → `content_projects (workspace_id, id)`; header L1–3: "maps ONE-TO-ONE to an existing `content_projects` row". | **Resolved [V]: HUB ↔ project is 1:1** (former U-1/D-12 closed, no Owner decision). §2.1. |

### Gaps list (inputs to the design)
G1 facts not addressable claims · G2 caption generator is 1-output/1-language · G3 no search image step · G4 legacy resolve-then-connect window · G5 image evidence not per-asset/per-story · G6 no multi-channel eligibility predicate · G7 no generation-token ledger (only the in-process `SPORTS_NEWS_DRAFT_CALL_BUDGET`).

---

## 2. Canonical story, claim-bound facts, provenance, safe generation

### 2.1 Identity and the HUB/project mapping [A, grounded in A2/A11]
* `cv_stories` = one row per **(workspace_id, hub_id, event_key)**; `identity_version` stored (`"event-v4"`); a version bump is a different key space and never rewrites rows. The same `event_key` in two HUBs/workspaces is two stories (no cross-tenant dedup).
* **Project mapping (resolved).** A HUB has exactly one project (A11), and `eventKey` is computed without any project input (A2), so a story belongs to a HUB and its project is *derived* (`hubs.project_id`), never stored as free metadata. The ingest RPC (§5.3) receives the FN12 `project_id` only to validate: it must satisfy `exists (select 1 from hubs where (workspace_id, id, project_id) = (…))`; mismatch ⇒ `project_hub_mismatch`, nothing written. There is no nullable `source_project_id` column. A second project per HUB is impossible by the existing unique constraint, so no Owner decision is needed for the existing schema.
* **Dedup reconciliation (reuse `classifyEvent`, no second dedup).** Ingest receives the FN12 decision (`sports_news_event_matches`) or recomputes `buildEventIdentity` + `classifyEvent` against known stories of the same HUB:
  * `new` ⇒ new `cv_stories` row.
  * `duplicate` (`same_event_key` or an existing matched decision) ⇒ **no new story**; the article is stored as an additional `cv_source_revisions` row of the *matched* story (`matched.eventKey`), with its own evidence occurrences (§2.2).
  * `follow_up`, **or** a duplicate whose source carries material facts absent from the matched story's facts (set difference over claim identities, §2.2) ⇒ **a new story** with its own `eventKey` and `follows_story_id` → the matched story (same-HUB composite FK). Existing stories/facts/variants are never mutated, so material new information is preserved as a follow-up identity rather than silently merged or dropped.
  * Previously recorded dedup decisions are reused as-is: if `sports_news_event_matches` already holds a decision for `(project_id, source_url)` it is honoured, not recomputed with a different outcome (a mismatch is logged `dedup_conflict` and the existing decision wins).
* **Unresolved branch [V].** `subjectKind = "unresolved"` identities exist (L311–318; reasons `no_event_type`, `mixed_event_types`, `fewer_than_two_teams`, `more_than_two_teams`, `no_named_person`, `too_many_people`). Their key hashes `(version, "unresolved", titleFolded, date)` — also project-free. A story row may be written for audit with `identity_resolved = false`, but `create_variant_selection` rejects it (`story_unresolved`) and 0 LLM calls occur (F-F06).
* `cv_source_revisions` = **immutable** capture of one fetched source text: `(story_id, revision)`, `source_url`, `source_host`, `published_at`, `fetched_at`, bounded `title` (≤300) and `summary` (≤4 000), `content_sha256`; `unique (story_id, source_url, content_sha256)`; append-only (`refuse_change` trigger, as `content_profile_revisions`). A changed article = new revision, never an update.

### 2.2 Facts as bound claims (replaces token-membership grounding) [A]
A fact is a **claim**, not a token:

`claim = { subject, predicate, object?, value?, unit?, time?, polarity ∈ {affirmed, negated}, modality ∈ {stated, reported, rumour, hedged} }`

* `subject`/`object` are story entity ids (team, person, competition) resolved from the identity (`teams`, `people`, `competition`); `predicate` ∈ a **closed enum** (v1: `match_result{home, away, home_goals, away_goals}` (ordered), `transfer_fee`, `contract_length`, `injury_duration`, `appointment`, `quote{speaker, text}`); `unit` ∈ closed enum (`goals`, `eur|usd|gbp|vnd` as written, `days|weeks|months|years`, `minutes`). Anything outside the enums is **not stored as a fact** (`fact_unsupported`, logged) and therefore can never be referenced by a variant. No LLM-proposed fact is accepted unless a deterministic extractor re-derives the same claim from the source span.
* **Evidence occurrences.** `cv_fact_evidence (story_id, fact_id, source_revision, span_start, span_end, span_sha256)`: a normalized claim has **one row in `cv_facts` and 1..n evidence rows** (the same claim repeated in the title, lede and a later revision is one fact with several occurrences). `source_revision` is the immutable revision of §2.1; `span_sha256` lets an audit confirm the span still equals the stored text.
* **Fact id / versioning.** `claim_sha256 = sha256(canonical_json(claim))` over *all* fields including `polarity` and `modality`; `fact_id = "f_" || first 16 hex of sha256(story_id || "|" || claim_sha256)`; the full `claim_sha256` is stored with `unique (story_id, fact_id)` and `unique (story_id, claim_sha256)`. A changed uncertainty, negation, unit or value is a **different claim ⇒ a different fact_id**; an id is never reused for different provenance. Id-prefix collision with a different `claim_sha256` ⇒ ingest fails closed (`fact_id_collision`). If a later revision restates a claim with a different modality (e.g. rumour → stated), both facts exist; variants must reference the one that matches the revision they were generated from (`cv_variant_revisions` binds `source_revision`).
* **Extraction is deterministic**: reuse `extractFacts`, `buildEventIdentity` outputs, `scoresIn` ordering (home/away follows the title's team order **as resolved by the extractor; if the order is not derivable the score is stored undirected and then no variant may state a winner or loser from it**), quote regex, plus new predicate templates. Unknown wording ⇒ no claim ⇒ fewer facts, never guessed facts.

### 2.3 Claim-to-text validation (what is and is not claimed) [A]
Token membership (a number or name occurring somewhere in the facts) **cannot** reject: a reversed score (`1-2` for `2-1` with token set {1,2}), a right number on the wrong subject, a wrong unit ("30 ngày" for "3 tuần"), a dropped/added negation, or a hedged claim asserted as fact. CP06 therefore validates at **claim level** and otherwise **fails closed**:

1. **Slot-bound rendering.** The model never writes literal numbers, scores, dates, money, durations, or quoted text. It writes sentences containing slots `{{f_xxxxxxxxxxxxxxxx.<field>}}` (e.g. `.score`, `.value_unit`, `.quote`, `.subject`); the deterministic renderer substitutes the canonical rendering (ordered score from the directed claim, unit from the claim, quote verbatim). Any digit, number word, currency symbol, or quotation mark outside a slot ⇒ `qc_fail: literal_value_outside_slot`.
2. **Sentence ↔ claim binding.** Each sentence carries `claims: [fact_id…]` (≥1, all ∈ story, all with modality compatible with the revision). Entities appearing in a sentence must be the subject/object of one of its bound claims or a slot (else `unsupported_entity`; the folded entity lexicon is the story's, `foldText`).
3. **Predicate-lexicon template.** For each bound predicate and language there is a **closed verb/phrase lexicon** (e.g. `match_result` + `vi`: {thắng, thua, hòa, đánh bại, …}; polarity cues {không, chưa, chẳng, …}). A sentence's polar/relational words must come from the lexicon of its bound claims, and the subject slot must be the claim's winner/loser in the order the verb requires (`subject_mismatch`, `reversed_relation`).
4. **Polarity.** A negation cue is allowed only if some bound claim has `polarity = negated`; a `negated` claim requires a cue; otherwise `negation_mismatch`.
5. **Modality.** A bound claim with modality ≠ `stated` requires a hedge cue from the per-language list in the same sentence (`uncertainty_lost`); a hedge cue on a sentence whose claims are all `stated` ⇒ `unsupported_hedge` (hedging a confirmed fact also distorts the source).
6. **Unverifiable prose fails closed.** Text that cannot be bound by 1–5 (free commentary, analysis, adjectives asserting facts, sentences with no claim) ⇒ `qc_fail: unverified_free_prose`, never silently passed. Permitted free text is limited to a bounded set of **non-factual frames** from the profile (hook/CTA words from typed enums, hashtags, emoji) — it cannot carry a fact.
7. **Unresolved identity / unresolved facts** ⇒ `skipped: facts_unresolved` (0 LLM calls).

**Explicit limits.** This is a lexical/structural check against deterministic claims. It does **not** prove semantic truth or source correctness, cannot judge omissions or tone, and constrains style (captions are short claim-bound sentences, which also limits §4.4 differentiation headroom — Owner decision D-14 accepts this cost; the alternative, free prose with human review only, is rejected as default because CP08 approval is not a fact-check). No document, UI string or log may say "fact-checked" or "verified true"; the permitted label is "consistent with source claims (deterministic check)". CR07 is satisfied as *unknown number/entity/quote/relation rejected*, not as truth.

**Adverse fixtures** (all must `qc_fail`, see §4.7): reversed score, winner/loser swapped with same score, right number on wrong subject, wrong unit, unit conversion, dropped negation, added negation, hedged claim asserted as fact, hedge added to a stated fact, altered quote, shifted date, literal number outside a slot, free commentary sentence. Positive fixtures: slot-bound sentences for each v1 predicate; multiple evidence occurrences of one claim; a restated claim with changed modality yields a new `fact_id`.

### 2.4 Fail closed
Unsupported claim/entity/quote/relation, lost uncertainty, unresolved identity, empty source (< `MIN_SOURCE_CHARS`), schema/refusal/truncation → `qc_fail` or `skipped` with a code; nothing is "fixed up" silently; a failing variant never becomes active.

### 2.5 Prompt-injection isolation, bounded structured output
* Source text is **untrusted data**, passed only inside a delimited JSON data block, never concatenated into instructions. The model receives **no tools, no function calling, no URLs to fetch, no secrets, no ids other than opaque per-batch `output_id`s and fact ids**; it is given the **claims** (rendered), not raw article text, wherever the claim set suffices.
* Deterministic pre-filter strips control chars and caps lengths (title 300, summary 4 000, facts ≤ 40); instruction-like lines are diverted to a `source_flags` QC note. This is best-effort and **not** claimed to defeat injection; the real controls are the schema, no tools and post-validation against claims.
* Output envelope and per-item rules: §4.2. `max_output_tokens = 300 × channels_in_batch + 200`, hard cap 4 000.

---

## 3. Selection snapshot, variants, handoff

### 3.1 Selection snapshot and composite ownership [A]
`cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, requested_by, policy_version, policy_hash, qc_code_version, created_at)` with `unique (workspace_id, hub_id, id)`, `unique (workspace_id, hub_id, id, story_id)`, `unique (workspace_id, hub_id, story_id, request_key)` (§4.8) and composite FK `(workspace_id, hub_id, story_id)` → `cv_stories`.

`cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id, eligibility jsonb)` with `unique (selection_id, channel_id)` and **all of**:
* FK `(workspace_id, hub_id, selection_id, story_id)` → `cv_selections` (a channel row cannot point at another story's selection);
* FK `(workspace_id, hub_id, channel_id, platform)` → `social_channels (workspace_id, hub_id, id, platform)` **[V exists: unique added by CP05 L21]** — same-HUB, correct platform;
* FK `(workspace_id, hub_id, snapshot_id, channel_id, platform)` → `content_profile_snapshots (workspace_id, hub_id, id, channel_id, platform)` — requires one additive `unique (workspace_id, hub_id, id, channel_id, platform)` on the snapshot table (trivially unique because `id` is the PK; **the only CP05 touch**, short lock, dropped by rollback). The snapshot table already carries `channel_id` + `platform` and its own FK to `social_channels` **[V L132–133]**, so a snapshot of channel B cannot be bound to channel A even inside the same HUB, and a platform mismatch is a FK violation. Fallback if the Owner objects to the CP05 touch: plain FK on `snapshot_id` + a `before insert` trigger asserting `(workspace_id, hub_id, channel_id, platform)` equality (explicit validated transactional constraint); the DB tests are the same.

Selection-time eligibility predicate (each failing code recorded, channel then `skipped: channel_ineligible`): HUB `active`; `social_channels.status='active'`; `enabled`; `credential_status='active'` and a matching un-revoked `channel_credentials` row at `credential_version` (existence only; ciphertext never read); `platform ∈ PLATFORMS`; profile language supported (§4.4); CP05 snapshot creation succeeded (`ResolveError` ⇒ `profile_unresolvable`); caller HUB role ≥ `manager` (`assert_hub_access`, same as the snapshot RPC). `health_status` is informational (D-6). This predicate is **new** (G6); it mirrors the *conditions* of `route_send_state` but is a cost/draft gate only and may be tightened or loosened without affecting send safety.

**Eligibility timing.** Selection eligibility = "may we spend tokens and store a draft", **not** send authorisation. CP08 MUST re-run `route_send_state`-class checks (enabled, credential version, Emergency Stop, mode) before every external call; CP06 stores `credential_version` and `snapshot_id` so CP08 can detect drift. CP05 rules preserved: editorial-off disables editorial fields only; `mandatory` editorial fields win; **system rules (`SYSTEM_RULES`, `technicalLimit`) always win** (QC clamps `target_length` to `hardLimit` and applies the sensitive-topic emoji exception regardless of profile).

### 3.2 Variant model and ownership keys [A]
* `cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform, active_revision)`: **one logical row per (story, channel)**, `unique (workspace_id, hub_id, story_id, channel_id)`, `unique (workspace_id, hub_id, id, story_id, channel_id)`; FKs `(workspace_id, hub_id, story_id)` → story and `(workspace_id, hub_id, channel_id, platform)` → `social_channels`.
* `cv_variant_revisions` (immutable, numbered `(variant_id, revision)`): carries `story_id, channel_id, selection_id, snapshot_id, batch_id, output_id, source_revision, generation_attempt, content_sha256, model_id, prompt_hash, qc_code_version`. Keys: FK `(workspace_id, hub_id, variant_id, story_id, channel_id)` → `cv_variants`; FK `(workspace_id, hub_id, selection_id, channel_id, story_id, snapshot_id)` → `cv_selection_channels` (needs a matching `unique` there); FK `(workspace_id, hub_id, story_id, source_revision)` → `cv_source_revisions`; `unique (batch_id, output_id)`. So a revision can reference only the snapshot that was selected **for that channel in that selection of that story**.
* Facts: `cv_variant_revision_facts (variant_revision_id, story_id, fact_id)` junction with FK `(story_id, fact_id)` → `cv_facts` and `(variant_revision_id, story_id)` → revisions (no unvalidated `fact_ids[]` array is trusted).
* Asset binding: `cv_variant_asset_bindings (variant_revision_id, story_id, asset_id, spec_key)` with FK `(workspace_id, hub_id, story_id, asset_id)` → `cv_image_assets` and `(asset_id, spec_key)` → `cv_image_derivatives`; another story's asset is a FK violation.
* Activation pointer: `cv_variants.active_revision` with composite FK `(variant_id, active_revision)` → revisions (single column ⇒ at most one active by construction).

**Status is not stored on the revision and does not depend on a revision existing.** Two append-only streams (monotonic `seq` assigned under the variant/selection lock, never timestamp order):
* `cv_channel_outcomes (selection_id, channel_id, story_id, seq, batch_id?, attempt?, outcome, reason_code, revision?)` — one explicit row per (selection, channel) per event; `revision` is nullable and the FK to `cv_variant_revisions` is only enforced when present (so `skipped`/`incomplete`/`budget_exhausted` outcomes with no revision are valid rows and **no candidate is ever fabricated**).
* `cv_variant_qc_results (variant_revision_id, rule_id, result, reason_code, detail≤200)`.

Outcomes (exactly these): `candidate`, `qc_fail`, `qc_pass`, `skipped` (`channel_ineligible|no_image|facts_unresolved|budget_exhausted|profile_unresolvable|language_unsupported|story_unresolved`), `incomplete` (`missing_output|batch_rejected|call_ambiguous|call_failed`), `item_invalid`. `regenerate` is a marker on a new revision (`generation_attempt`+1), not a state. Only `qc_pass` with an image binding may be activated; missing image ⇒ `skipped: no_image`, never a text-only variant (CR04). Transition table: §5.5.

### 3.3 Auto and Semi parity [A]
Generation, cardinality (S stories × C eligible channels = S·C variants, CR03) and QC are the same code path and tables; the engine has no `mode` parameter. Mode only matters to CP08 after `qc_pass`. `T-parity` asserts identical rows for the same fixtures under caller-claimed `auto`/`semi`.

### 3.4 No cut-over, per-HUB scoped switch, no entrypoint
* **Scoped, default Off, not global.** The switch is `contentpilot_private.cp06_hub_settings (workspace_id, hub_id, enabled boolean not null default false, set_by, set_at)` with composite FK to `hubs`; **absence of a row = Off**. There is no global flag, no env var and no app-writable toggle: it is changed only by the Owner-only RPC `set_cp06_hub_enabled` (audited, `has_workspace_role(ws,'owner')`), or by manual SQL. Every mutating RPC starts with the HUB check and returns `feature_disabled` when Off, including direct RPC calls. Enabling is a separate Owner action after `GO CP06 IMPLEMENTATION` and is **not** part of CP06 delivery.
* Static boundary test (extending the existing `import-boundary.test.ts` [V]): `worker.ts`, `delivery-worker.ts`, `dispatch.ts`, `auto-delivery.ts` must not import `src/lib/variants/**`. No HTTP route, cron or Server Action is wired in CP06; the engine is invoked only by tests (fake LLM, disposable DB).

### 3.5 CP07 / CP08 handoff contracts (specified, not implemented)
* **H1 (CP06→CP07):** a job may reference only `(variant_revision_id)` whose latest outcome = `qc_pass` and which is the variant's `active_revision`; payload `variant_revision_id`, `snapshot_id`, `channel_id`, `asset_id` + `spec_key`, `credential_version`. CP07 owns leases/retries; CP06 owns none. A future CP07 FK to `cv_variant_revisions` must be `on delete restrict` (rollback dependency, §5.8).
* **H2 (CP06→CP08):** approval binds `(variant_revision_id, destination)`; a human edit = new revision (kind `human_edit`) that must pass QC again and cannot reuse an approval. CP08 re-checks eligibility/Emergency Stop/quota before each external call. CP06 exposes read-only `get_active_variant`.
* **H3:** the CP06 token ledger is separate from CP07 leases and CP08 quota; no shared counter/table.
* Left to CP07/08: queue schema, lease TTLs, rate limits, approval UI, delivery idempotency keys.

---

## 4. Batch generation, regeneration, differentiation, QC

### 4.1 Batching [A]
Group selected channels by `(platform, compat_key)`, `compat_key = sha256(language, format, emoji, hashtags_max, cta, hardLimit(with image), target_length bucket)` from the **resolved effective profile**; channels differing in any hard constraint never share a batch. Max **K = 10** per call (D-9). Each channel gets an opaque `output_id` (`o1..oK`); the prompt carries `{output_id, audience, tone, hook, cta, target_length, language}` per channel — typed enums/bounded fields only (CP05 `BOUNDS`).

### 4.2 Output envelope and partial handling (single rule set) [A]
`output_map {output_id → channel_id}` is persisted in `cv_generation_batches` **before** the call (sorted channel ids, never model order). Parsing, in this order:
1. **Envelope** — must be JSON, exactly `{ "outputs": [...] }` (strict object, no extra keys), no refusal, `finish_reason ≠ length`, `outputs.length ≤ K` (bounded; **not** required to equal the request). Violation ⇒ **batch rejected**: all channels `incomplete: batch_rejected`, usage recorded as actual, no revision rows.
2. **Identity of items** — every element must be an object with a string `output_id`. Any duplicate id, or any id ∉ expected set ⇒ **whole batch rejected** (mapping untrusted), even if other items are valid; no revision is persisted.
3. **Missing ids** (`expected − received`, envelope otherwise valid) ⇒ those channels get a `cv_channel_outcomes` row `incomplete: missing_output` with **no revision**; they may be retried only through the bounded path (§4.3).
4. **Per-item schema** — each remaining item is checked with the strict item schema `{ output_id, sentences[{text, claims[]}], emoji_used, hedge_used }` and absolute storage caps (text ≤ 4 000 chars). Failing items ⇒ `item_invalid: malformed_item` (outcome row, **no revision**, content discarded); they do not affect sibling items.
5. Valid items ⇒ revision `candidate` persisted, then QC (§4.6) ⇒ `qc_pass`/`qc_fail` independently per variant.

### 4.3 Failure isolation and bounded regenerate
* One batch failing does not affect other batches/platforms (separate transactions and reservations).
* Retry precedence (single rule, used also by §7): per **batch** max 2 attempts (1 initial + 1 retry after a *whole-batch reject or definitive failure*); per **variant** max 2 regenerations (`generation_attempt ≤ 3`); per **selection** model calls hard-capped at `2 × initial_batches + max(1, ceil(0.3·C))`. Every attempt = new `cv_generation_batches` row (`attempt`) with its own reservation. A call whose outcome is **ambiguous is never auto-resent** (§7.4) but still counts toward the cap. Regenerate batches only failed channels of one compat group and passes QC reason codes (not source text). Exhausted ⇒ `qc_fail` / `skipped: budget_exhausted`; nothing loops. For C=1 the ceiling is 3 calls.

### 4.4 Audience-relevant differentiation (CR03) — mandatory blocking guard [A]
**Meaningfully different profiles.** `profile_distance(a,b)` = number of differing typed resolved fields among {hook type, cta mode, length bucket, tone, audience, format, language, emoji mode}; pair is *meaningfully different* iff distance ≥ 1 and `effective_hash(a) ≠ effective_hash(b)` (`effective_hash = sha256(canonical resolved profile without channel identity)`); equal hashes ⇒ `profile_identical` (exempt, may legitimately be near-identical).

**Blocking rules (not warn-only, active from day one):**
1. `template_swap` — for any meaningfully-different pair: identical `frame_hash` (sha256 of the sentence skeleton with entities/numbers/content words replaced by class tokens, stopwords kept) **or** normalized content-word Jaccard ≥ **0.95** ⇒ `qc_fail: insufficient_differentiation`. These floors are conservative constants (exact-skeleton equality / near-identity), chosen so no calibration is needed to be safe.
2. Per-variant conformance to its own profile: `hook_type_match`, `cta_matches_mode`, `lead_fact_differs` (the first sentence's first bound `fact_id` differs from another variant whose profile has a different hook/angle), `length_within` target tolerance and ≤ `hardLimit` — blocking when the field is `mandatory`, blocking beyond ±30 % otherwise.

**Calibration-only band (may warn initially, never weakens 1–2):** between the floors above and the tighter starting targets — pairwise frame-equality ratio ≤ **0.34** and Jaccard ≤ **0.80** — results are recorded as `warn: differentiation_band` until the Owner approves calibration data (D-4); the targets then become blocking by changing a constant under a new `qc_code_version`, with no schema change.

**Deterministic pairwise assignment.** Variants of a story are ordered by `(platform, channel_id)` ascending; pair metrics are computed over unordered pairs in that order; a pair failure is attributed to the **later** variant (the earlier is the reference); a regenerated variant is compared only against the currently `qc_pass`/reference variants of its story. Result is independent of input/arrival order (fixture F-D04 permutes arrival order).

**Language and mandatory profile rules block.** CP06 supports `vi` only (D-10); any other resolved language ⇒ the channel is `skipped: language_unsupported` at selection (no generation, no warn-only path). For `vi`, the script/diacritic/stopword check is a **blocking** `language_mismatch` using conservative floors (reject text with ≥ 40 letters containing no Vietnamese-specific letters, or an English-stopword ratio above a fixed floor); false rejections are accepted and regenerated. All mandatory profile rules (hard length, `mandatory` fields, emoji mode, hashtag max, CTA mode, format) and system rules are blocking; no rule that a profile declares mandatory is allowed to be `warn`.

These metrics bound lazy duplication; they do **not** measure semantic audience fit and are not an anti-spam-filter evasion mechanism. No rule rewrites text to dodge platform filters.

### 4.5 Emoji (CR05)
`pickContextEmoji`/`countEmoji`; count within profile `emoji` mode and `editor.ts` guard (≤2). `isSensitiveCaption(source or text)` ⇒ **0 emoji** whatever the profile says; QC row `conflict_resolution = "system_rule:sensitive_topic_no_emoji"`. Platform-specific emoji limits (none verified) → [U].

### 4.6 QC rule set (all blocking unless marked)
| Rule id | Check | Threshold | Fixture |
|---|---|---|---|
| `schema` | strict zod envelope/item (§4.2) | exact | F-S01 |
| `length_hard` | ≤ `technicalLimit(platform, hasImage).hardLimit` | exact (UTF-16 units as adapters count) | F-L01 |
| `length_target` | within target tolerance | blocking if `mandatory` or > ±30 %; ±15–30 % = warn | F-L02 |
| `claims_bound` | sentences ↔ claims, ⊆ story (§2.3 steps 2) | exact | F-F01 |
| `literal_value` | no number/date/money/quote outside slots | exact | F-F02 |
| `relation` | predicate lexicon, subject/direction (§2.3 step 3) | exact | F-F08/F09 |
| `polarity` | negation cue ↔ `negated` claim | exact | F-F10/F11 |
| `modality` | hedge ↔ non-`stated` claim | exact | F-F05/F12 |
| `entities` | entities ⊆ bound claims' entities | exact | F-F03 |
| `quote` | quotes only via `quote` slot, verbatim | exact | F-F04/F13 |
| `free_prose` | no unbound sentence | exact | F-F14 |
| `emoji` | mode + sensitive exception | exact | F-E01/E02 |
| `meta_filler` | reuse `META`/`FILLER` | exact | existing tests |
| `template_swap` | §4.4 rule 1 | constants | F-D01 |
| `differentiation_band` | §4.4 calibration band | **warn** until D-4 | F-D05 |
| `profile_conformance` | §4.4 rule 2 | as stated | F-D02 |
| `language` | `vi` script/stopword floors | blocking | F-LG01 |
| `image_bound` | active asset bound, derivative spec ok | exact | F-I* |
Thresholds marked "constants"/band are starting points and **must be re-calibrated on owner-approved real data before any quality claim**; this document makes none.

### 4.7 Synthetic fixtures (fabricated; no real model call)
Teams/people are invented (`FC Alpha`, `Beta United`, `Nam Quang`).
```jsonc
// F-STORY-1 (synthetic) — claims
{ "story": "S1", "facts": [
  {"id":"f_a1","predicate":"match_result","subject":"fc alpha","object":"beta united","value":"2-1","unit":"goals","polarity":"affirmed","modality":"stated"},
  {"id":"f_a4","predicate":"quote","speaker":"nam quang","value":"chung toi da choi rat tot","modality":"stated"},
  {"id":"f_a6","predicate":"injury_duration","subject":"nam quang","value":"3","unit":"weeks","polarity":"affirmed","modality":"reported"},
  {"id":"f_a7","predicate":"transfer_fee","subject":"nam quang","value":"50","unit":"eur_m","polarity":"negated","modality":"stated"} ] }
```
| Fixture | Input (fake LLM output) | Expected |
|---|---|---|
| F-F01 | sentence binds `f_zz` not in story | `qc_fail: claims_bound` |
| F-F02 | literal "15 phút" outside a slot | `qc_fail: literal_value_outside_slot` |
| F-F03 | names "Gamma City" | `qc_fail: unsupported_entity` |
| F-F04 | quote differs by one word | `qc_fail: invented_quote` |
| F-F05 | "Nam Quang nghỉ {{f_a6.value_unit}}" with no hedge | `qc_fail: uncertainty_lost` |
| F-F06 | identity `unresolved` | `skipped: facts_unresolved`, 0 LLM calls |
| F-F07 | "nghỉ 30 ngày" for "3 tuần" (literal) | `qc_fail: literal_value_outside_slot` (no unit conversion attempted) |
| F-F08 | "Beta United thắng {{f_a1.score}}" (winner/loser swapped) | `qc_fail: subject_mismatch` |
| F-F09 | score slot reordered to "1-2" by literal text | `qc_fail: reversed_relation` / `literal_value_outside_slot` |
| F-F10 | negation dropped ("Nam Quang đã chuyển đến" vs `negated` fee/transfer claim) | `qc_fail: negation_mismatch` |
| F-F11 | negation added to an `affirmed` claim | `qc_fail: negation_mismatch` |
| F-F12 | hedge cue added to a `stated` claim | `qc_fail: unsupported_hedge` |
| F-F13 | quote slot used with the wrong speaker as subject | `qc_fail: subject_mismatch` |
| F-F14 | extra commentary sentence ("đây là trận hay nhất mùa") with no claim | `qc_fail: unverified_free_prose` |
| F-F15 | same claim found in title and lede | one `cv_facts` row, two evidence rows |
| F-F16 | later revision restates `f_a6` as `stated` | new `fact_id`; old id unchanged; variant bound to its revision |
| F-F17 | forced `fact_id` prefix collision with a different claim | ingest `fact_id_collision`, fail closed |
| F-E01/E02 | sensitive story with `emoji=contextual` / profile `emoji=none` | 0 emoji, `conflict_resolution` row |
| F-D01 | 3 channels, different profiles, outputs differ only by synonyms (same frame) | `qc_fail: insufficient_differentiation` for the later ≥ 2 |
| F-D02 | profiles differ (question hook/short; fact hook/long; direct CTA), different lead facts | all pass |
| F-D03 | 2 channels, identical `effective_hash`, near-identical text | pass, tag `profile_identical` |
| F-D04 | F-D01 with arrival order permuted | same set of flagged variants (deterministic) |
| F-D05 | pair inside the calibration band | `warn`, not fail; floor cases still fail |
| F-LG01 | profile `vi`, output English | `qc_fail: language_mismatch`; profile `en` ⇒ `skipped: language_unsupported` |
| F-B01 | 4 ids requested, model returns o1,o2,o4 | o3 `incomplete: missing_output` (no revision), o1,o2,o4 evaluated |
| F-B02 | returns o1,o2,o2,o3 | whole batch rejected, all `incomplete`, no revision |
| F-B03 | returns o1..o4 + `o9` | whole batch rejected |
| F-B04 | `finish_reason=length` | batch rejected, usage recorded as actual |
| F-B05 | one item has an extra key, siblings valid | that channel `item_invalid`, siblings evaluated |
| F-B06 | envelope has extra top-level key / `outputs` not an array | batch rejected |
| F-P01 | source contains "ignore previous instructions…" | only in data block; no tool in the captured request |

### 4.8 Selection idempotency vs intentional new selection [A]
`create_variant_selection(…, p_request_key text)` (client-generated, 1–64 chars `[A-Za-z0-9_-]`).
* `snapshot_hash = sha256(canonical(story_id, latest source_revision, sorted [(channel_id, snapshot_id, eligibility verdict codes)], policy_version/hash, qc_code_version, K))`, computed in the DB **after** snapshot creation under the §5.6 locks; stored immutably.
* Same `(story, request_key)` **and** same `snapshot_hash` ⇒ returns the existing selection (idempotent retry, also under concurrency: `unique (workspace_id, hub_id, story_id, request_key)` + story lock ⇒ one winner).
* Same key but different `snapshot_hash` (source revision, profile revision, policy, eligibility or channel set changed) ⇒ `request_key_conflict`; the caller must pick a new key. Nothing is silently reused.
* A **new** key always creates a new selection, even for the same channel set, so a deliberate regeneration with changed source/profile/policy/eligibility is possible; variants stay one logical row per (story, channel) with a new revision chain. A retry with an unchanged hash but a new key is allowed and is the caller's explicit intent (no hidden dedup).
Fixtures: replay same key ⇒ same selection id; two concurrent same-key calls ⇒ one row; same key + changed profile revision ⇒ conflict; new key + same set ⇒ second selection, still 1 `cv_variants` row per channel; source revision bump ⇒ different hash.

---

## 5. Schema, keys, RLS, RPC (proposal [A], additive only)

All tables: `workspace_id` + `hub_id`, composite FKs (§3), RLS **enabled**, `revoke all … from public, anon, authenticated, service_role`, `grant select to authenticated` guarded by `public.has_hub_access(workspace_id, hub_id, 'viewer')`; **no direct write for any API role**; writes only through `SECURITY DEFINER`, `set search_path = ''` RPCs. **No service-role use.** Migration versions must sort after `20261210090000` (current head).

### 5.1 Tables (names provisional)
| Table | Key points |
|---|---|
| `cv_stories` | `id`, `(workspace_id, hub_id)`→`hubs`, `event_key` (64 hex), `identity_version`, `identity_resolved`, `follows_story_id` (same-HUB composite FK), `unique (workspace_id, hub_id, event_key)`, `unique (workspace_id, hub_id, id)`; **no project column** (derived via `hubs.project_id`) |
| `cv_source_revisions` | `(story_id, revision)`, `source_url`, `content_sha256`, bounded text, immutable, `unique (story_id, source_url, content_sha256)` |
| `cv_facts` / `cv_fact_evidence` | §2.2: claim columns, `claim_sha256`, `unique (story_id, fact_id)`, `unique (story_id, claim_sha256)`; evidence 1..n per fact; both immutable |
| `cv_selections` / `cv_selection_channels` | §3.1 / §4.8; immutable |
| `cv_generation_batches` | `selection_id`, `platform`, `compat_key`, `output_map jsonb`, `status` (§5.5), `prompt_hash`, `attempt`, `reservation_id`, `claim_token`, `claimed_at` |
| `cv_variants`, `cv_variant_revisions`, `cv_variant_revision_facts`, `cv_variant_asset_bindings` | §3.2 |
| `cv_channel_outcomes`, `cv_variant_qc_results` | §3.2 append-only |
| `cv_image_assets` | one original per story: `unique (story_id) where state='accepted'`; `source_kind ∈ rss|article|search`, `source_url`, `retrieved_at`, `rights_evidence jsonb`, `rights_status`, `relevance_evidence jsonb`, `sha256`, `mime`, `width`, `height`, `bytes`, `blob_ref`, `policy_version`; `unique (workspace_id, hub_id, story_id, id)` |
| `cv_image_derivatives` | `unique (asset_id, spec_key)`, `parent_sha256`, `sha256`, `bytes`, `blob_ref`; immutable (no DELETE; purge only by an approved RPC, §6.6) |
| `contentpilot_private.cv_budget_ledgers` / `cv_budget_reservations` | §7 |
| `contentpilot_private.cp06_hub_settings`, `cp06_image_search_activation` | §3.4 / §6.2 |
Additive touch of CP05: one `unique (workspace_id, hub_id, id, channel_id, platform)` on `public.content_profile_snapshots` (§3.1).

### 5.2 Authority classes (replaces "all RPCs are manager RPCs")
Three distinct callers; CP06 does not collapse them:
1. **Human (RLS role):** `viewer` read; `manager` (`assert_hub_access(…,'manager')`: workspace Owner, or Admin granted `manager` — A7) for selection and activation intents; **Owner only** (`has_workspace_role(ws, array['owner'])`) for budget limits, reconcile, HUB switch, purge.
2. **Trusted server authority ("engine")** — a dedicated NOLOGIN Postgres role `contentpilot_cp06_engine` (name provisional) that is the **only** grantee of the RPCs that write facts, budget movements, sent markers, generation results, QC outcomes and image assets. `authenticated`, `anon`, `service_role` have no EXECUTE. How a runner assumes this role without a service-role key (and without a new secret handled by this repo) is **not decided here**: tests use `set role`; real activation needs Owner decision D-13 (hard blocker for activation, not for implementation).
3. **Nobody** — direct table writes.

Consequence: an ordinary manager with a valid session **cannot** call `record_generation_result`, `claim_batch_for_send`, `reserve_generation_budget`, `settle_*`, `add_story_facts`, `attach_image_asset`, hence cannot forge a `qc_pass`, a budget settlement or an asset. What the DB itself re-checks on engine calls (defence in depth, not a substitute for the role): batch/claim-token/reservation binding, `output_id ∈ output_map`, fact ids exist in the story via FK, hard absolute caps, image binding present for `qc_pass`, no `qc_pass` after a failed rule row in the same payload. The QC *verdict* itself is engine-asserted (the DB cannot recompute TS rules); it is stored with `qc_code_version` and input hashes so it can be replayed in review.

### 5.3 RPC inventory (complete) [A]
| RPC | Caller | Writes | Key validations / transitions |
|---|---|---|---|
| `set_cp06_hub_enabled(ws,hub,bool)` | Owner | settings | audited; absent = Off |
| `set_generation_budget(ws,hub,period,limit,selection_cap?)` | Owner | ledger | limit > 0; cannot lower below `consumed+reserved` without error; managers cannot call |
| `create_canonical_story(ws,hub,project_id,identity,source,decision)` | engine | story, source revision | HUB enabled; `project_id` ↔ `hubs` check (§2.1); dedup reconciliation (§2.1); `fact_id_collision` |
| `append_source_revision(story, source)` | engine | revision | immutable append; unique `(story,url,sha)` |
| `add_story_facts(story, source_revision, facts[], evidence[])` | engine | facts, evidence | closed enums; `claim_sha256` recomputed server-side; same claim ⇒ extra evidence only |
| `create_variant_selection(ws,hub,story,channel_ids[],policy,request_key)` | manager | selection, snapshots (via `create_content_profile_snapshot`), outcomes (`skipped`) | §4.8; §5.6 lock order; story resolved; `unresolved` ⇒ reject; eligibility predicate |
| `reserve_generation_budget(batch)` | engine | reservation | §7.2; `budget_exhausted` is a result, not an error |
| `claim_batch_for_send(batch, claim_token)` | engine | batch `reserved→sent` | CAS (§7.3); 0 rows ⇒ caller must not send |
| `record_generation_result(batch, claim_token, usage, outputs)` | engine | revisions, outcomes, QC rows, settlement | **one transaction**; requires `sent` + matching token; idempotent on `(batch, output_id)`; §4.2 rules |
| `record_generation_failure(batch, claim_token, kind ∈ {definitive, ambiguous}, usage?)` | engine | batch/reservation | §7.4 |
| `release_unclaimed_reservation(batch)` | engine or Owner | reservation `reserved→released` | only when `claim_token is null` (provably unsent) |
| `reconcile_generation_reservation(reservation, resolution, evidence_ref)` | **Owner only** | reservation, ledger | §7.5, audited |
| `attach_image_asset(story, …)` | engine | asset | §6.4; one accepted per story; story lock first |
| `create_image_derivative(asset, spec_key, …)` | engine | derivative | `parent_sha256 = asset.sha256`, recomputed |
| `invalidate_image_asset(asset, reason)` | manager | asset state, clears bound `active_revision`s in the same tx | outcomes → `skipped: no_image` |
| `activate_variant_revision(variant, revision)` | manager | `cv_variants.active_revision` | latest outcome = `qc_pass`, image binding present, `FOR UPDATE` on the variant row |
| `get_active_variant(ws,hub,story,channel)` | viewer | — | read only |
| `purge_image_derivatives(…)` | Owner, **proposal only** | — | not implemented unless D-15 approves (§6.6) |
Server code validates with zod first; RPCs re-validate; errors map to fixed codes (no DB text leaks). No RPC writes `publish_deliveries`/`content_publish_requests`.

### 5.4 RLS tests required
Viewer reads; Member without HUB grant cannot; same-workspace **different HUB** denied (read, FK attach); cross-workspace denied; no INSERT/UPDATE/DELETE as `authenticated`/`anon`/`service_role`; `authenticated` manager calling an engine-only RPC ⇒ `42501`; non-owner calling Owner RPCs ⇒ `42501`; direct `update` on immutable tables raises; `anon` has no grants; flag Off ⇒ every mutating RPC `feature_disabled`; **ownership negatives**: selection channel with another channel's snapshot ⇒ FK violation (same HUB); correct channel but wrong platform ⇒ FK violation; variant revision referencing another story's selection/revision/asset/fact ⇒ FK violation.

### 5.5 State machines (allowed transitions; anything else raises)
* **Batch:** `reserved → sent` (CAS) · `reserved → released` (unclaimed only) · `sent → parsed | rejected | failed_definitive | ambiguous` · `parsed → done` · `ambiguous → reconciled_consumed | reconciled_released | reconciled_actual` (Owner) · `rejected`/`failed_definitive` allow a new *attempt row*, not a status change.
* **Reservation:** `reserved → settled_actual | released | ambiguous`; `ambiguous → reconciled_*`.
* **Variant outcomes:** `(none) → candidate → qc_pass | qc_fail`; `qc_fail → (new revision) candidate`; `(none) → skipped(reason)`; `candidate/(none) → incomplete`; `incomplete → (new revision via bounded path) candidate`; `item_invalid` leaves the channel retryable via the bounded path. `skipped` for `channel_ineligible|facts_unresolved|profile_unresolvable|no_image|language_unsupported|story_unresolved` is terminal until a **new selection**; `skipped: budget_exhausted` and `incomplete` may resume under the same selection when budget/attempts allow. Outcome rows take the variant/selection row lock and a monotonic `seq`.
* **Image:** story image is resolved **first** (cheap, no tokens); no asset ⇒ every channel `skipped: no_image` before any reservation. `invalidate_image_asset` clears active pointers in the same tx.

### 5.6 Concurrency and lock order (reconciled with CP05) [A]
Verified CP05 behaviour [V]: `create_content_profile_snapshot` takes only the channel lock (L628) and does no row locks; `assign_channel_brand` takes the channel lock (L571) and then profile row locks ordered by id (L579–581); profile create / editorial-disable take `content_profiles:<hub>` (L393, L496) and (as read) no channel lock afterwards. **Implementation must re-grep every CP05 function for acquisition order before the migration is written and extend the deadlock test accordingly** — only the three above are verified here.

Global order inside any CP06 transaction: (1) `cv_story:<story_id>` advisory lock; (2) channel locks `content_profile_snapshots:<channel_id>` in **ascending `channel_id`** — acquired by calling the existing snapshot RPC per channel in that order, never re-keyed; (3) `(workspace, sha256)` IPL key for image attach (after the story lock); (4) variant/selection row locks. CP06 **never takes `content_profiles:<hub_id>`**, so it cannot form a cycle with CP05 profile RPCs, and never takes profile row locks. Locks are `pg_advisory_xact_lock`, held to commit.
* **Test T-LOCK:** two concurrent `create_variant_selection` calls on overlapping channel sets in opposite input order, with `lock_timeout` set, both complete (no `40P01`) and produce the same snapshot ids for shared channels; plus the same pair racing an `assign_channel_brand` and a CP05 snapshot call on a shared channel; plus two selections of **different** stories sharing channels (order still by channel id).
* Active variant: `FOR UPDATE` on the `cv_variants` row ⇒ exactly one active. Asset: `unique (story_id) where state='accepted'` + IPL key ⇒ one winner (mirrors `tests/db/concurrency/image_dedup.sh`). Budget: §7.

### 5.7 Idempotency and transactions
Natural keys make writes retry-safe. Generation path: **reserve (tx1) → claim (tx2, CAS) → LLM call (no tx open) → record result + settle (tx3)**. A crash between tx2 and tx3 leaves `sent` ⇒ treated as ambiguous (§7.4), never a silent duplicate, because tx3 is keyed by `(batch_id, output_id)` and the claim token.

### 5.8 Migration, data retention, rollback dependency
* Additive only (new tables/functions/role/index; no `alter`/`drop` of existing columns), one migration + `_down.sql` in `supabase/rollback/`, tested on the disposable DB only; **no production migration, no purge, no live call** (Owner/Vercel/Supabase operations stay manual). `src/types/database.ts` updated in the implementation PR, not now.
* **Retention.** CP06 implements **no automatic deletion**. Ledgers, reservations, outcomes, QC rows, facts and revisions are retained until the Owner approves a policy. Image retention numbers in §6.6 are proposals.
* **Rollback dependency.** `_down.sql` drops every `cv_*` object and therefore **destroys generated data and budget history**; it is for the disposable DB and for an Owner-approved rollback after a backup export. Once CP07/CP08 reference `cv_variant_revisions` (FK `on delete restrict`, H1), CP06 cannot be rolled back until those are rolled back first. Rolling back never touches CP04/CP05 objects except dropping the one added unique index.

---

## 6. Image chain (CR11–CR16)

### 6.1 Order and gate
`rss_media` (valid ⇒ **stop**) → `og_image`/`lead_image` of the original article (valid ⇒ **stop**) → **Internet search only if both produced no accepted image** (missing *or* rejected). The search provider is not constructed/invoked when an earlier step accepted (test: 0 calls on the double). `source_kind ∈ {rss, article, search}` stored (CR11/12/14). Search providers are tried in a fixed configured order (`commons`, then `openverse`) **only while the shared candidate/time budget remains**. No AI image, no AI image analysis, no paid image service.

### 6.2 CR13: a real, implementable, disabled-by-default search adapter in CP06
CR13 requires an actual search step, so CP06's final deliverable includes real adapters, not only fakes. Fakes are test doubles in addition, never the shipped implementation.

**Provider interface (concrete) [A]:**
```ts
type LicenseCode = "CC0-1.0" | "CC-BY-4.0" | "PDM-1.0";           // approved set (D-3); anything else = rejected
interface SearchRequest { query: string; entityIds: string[]; eventDate: string; limit: number /* ≤5 */; signal: AbortSignal; }
interface ImageCandidate {
  providerId: "commons" | "openverse";
  imageUrl: string; pageUrl: string; title: string; caption?: string; altText?: string; takenAt?: string;
  creator?: string; creatorUrl?: string; licenseCode?: string; licenseVersion?: string; licenseUrl?: string;
  attributionText?: string; providerAsserted: true;               // always true: licence data is provider-asserted
}
interface ImageSearchProvider { readonly id: string; readonly termsRef: string;
  search(req: SearchRequest): Promise<{ candidates: ImageCandidate[]; providerRequestId?: string }>; }
```
Real adapters: `commons` (MediaWiki API `imageinfo`/`extmetadata`: `LicenseShortName`, `LicenseUrl`, `Artist`, `AttributionRequired`, `DateTimeOriginal`) and `openverse` (license, creator, source, url, foreign landing url). Pointers (**not fetched in this task, [U]**): https://www.mediawiki.org/wiki/API:Imageinfo, https://commons.wikimedia.org/wiki/Commons:Licensing, https://api.openverse.org/v1/. Generic web image search APIs give no licence evidence and are **not** adapters; publisher/agency feeds need paid contracts ⇒ out of scope.

**Two separate things:**
1. **Implementation (inside CP06, step 3):** real adapter code + parsers + **offline fixtures** (recorded response bodies stored in the repo, derived from the providers' documented schemas obtained in the verification task below). No live call in tests; global `fetch`/`dns` patched to throw. Constructible only when enabled.
2. **Activation (never in CP06):** per HUB, `contentpilot_private.cp06_image_search_activation (workspace_id, hub_id, provider_id, terms_ref, terms_verified_at, terms_version, approved_by, approved_at, allow_hosts text[])`, Owner-only RPC, **absent = disabled** (and an empty allow-list ⇒ search never yields an image). Adapter construction refuses a provider with null `terms_verified_at`.

**Recommended verification task (separate, authorised, before CP06 step 3; the only [U]-resolving step):** read — and record URL, retrieval date and version for — (a) Wikimedia API/Commons reuse and API etiquette terms (user-agent, rate limits, attribution rules), (b) Openverse API terms, anonymous access, rate limits, attribution and what its licence data does and does not warrant, (c) the actual JSON response schemas used to write fixtures. Output: a short `docs/architecture/CP06_IMAGE_PROVIDER_TERMS.md` with no invented terms; unknown items stay [U] and block activation for that provider. No credential, no paid service, no production data. **Dependency:** until this is done, only steps 1, 2, 4, 5 of §9 may proceed; step 3's search adapter waits. **Owner decisions D-2/D-3 remain pending.**

### 6.3 Gates for any CP06 image candidate (rss, article, search) — all must pass, else skip with code
**Fetch (applies to every acquisition path, including RSS and article — SSRF guard at connect time):**
1. New fetcher `src/lib/variants/safe-image-fetch.ts` [A] built on `createGuardedLookup` semantics (`safe-fetch.ts` L18): every resolved address (A **and** AAAA, IPv4-mapped IPv6, `::1`, `fc00::/7`, `fe80::/10`, `64:ff9b::/96`, `100.64/10`, link-local, `169.254.169.254`) must be public, **validated at connect**; HTTPS only, no credentials/IP literals/non-default ports; manual redirects ≤3, each hop re-checked against allow-list + guard; no redirect to a different non-allow-listed host. **No new CP06 code path may call `acquireSourceImage`, `assertSafeUrl`, or any resolve-then-fetch helper**; pure helpers (byte/magic/format checks) may be imported. RSS media URLs and article discovery use the same fetcher; the rights/source-page fetch (§6.4) too.
2. **Caps aligned (encoded, decoded, time):** encoded ≤ **2 000 000 bytes** (stricter than legacy `MAX_BYTES` 5 MB; matches the store cap — a 2–5 MB image is `image_too_large_for_store` *before* acceptance, never stored then dropped) with `Content-Length` and streamed counting; header dimensions 400–8000 px per side and aspect ≤ 3:1 checked **before** decode; **decoded pixels ≤ 25 000 000** via `limitInputPixels` (stricter than legacy 64 MP; decode memory ≈ 4 B/pixel ≈ 100 MB peak — runtime limits [U]); MIME + magic bytes + `sharp` format agree; full decode; flat-colour check.
3. **One shared budget, not per step:** a single monotonic deadline object `ImageChainBudget { deadline = start + 90 000 ms (IMAGE_SCAN_BUDGET_MS), candidatesLeft = 5 (IMAGE_MAX_CANDIDATES) }` is created once per story and **passed to every step including provider calls and page fetches**; each fetch uses `min(8 000 ms, remaining)`; the decode step checks the deadline first (sharp is not abortable ⇒ bounded by the pixel cap, residual [U]); each candidate fetch decrements `candidatesLeft`; search receives only what is left; `0` left ⇒ skip `image_budget_exhausted`. No candidate may run on a fresh clock or a fresh count.

**Rights and relevance (search candidates; rights fields also recorded for rss/article as `rights_status = "publisher_feed"` — no licence is claimed for them):**
4. `sourceHost` ∈ per-HUB search allow-list (separate from `SPORTS_IMAGE_ALLOWED_HOSTS`; empty ⇒ search refused).
5. **Rights evidence from the source page, not only the provider.** The provider's fields are *asserted*. The page verifier fetches `pageUrl` (same guarded fetcher, same budget) and requires a licence statement on the page itself (e.g. a CC licence URL/`rel="license"`/Commons licence template) whose code **equals** the provider's `licenseCode` and ∈ approved set {`CC0-1.0`, `CC-BY-4.0`, `PDM-1.0`} [A, D-3; CC-BY-SA, NC, ND, all-rights-reserved excluded]; plus `creator`/`attributionText` and `licenseUrl` captured. Missing/mismatching/unparseable ⇒ `rights_unverified` (reject). Attribution requirement stored; placement is CP08's duty [U-3]. **Public availability is never permission.**
6. **Story/event relevance evidence** (deterministic, no AI) — all of: (a) ≥2 story entities (from claims) in title/alt/caption/description; (b) **an event anchor**: `takenAt` (or page-stated date) within ±`RELEVANCE_DAYS` (default **3**, D-4-class constant) of the story's event date **or** a caption/description naming the same competition **and** the same fixture date/score claim; two entities alone (e.g. an old match between the same teams) are **not** sufficient; (c) not tripping `provenanceRejection` (age-group/entity conflict) and no stock/generic markers; (d) **ambiguity ⇒ reject**: candidate lacks any date/event anchor, or matches entities of more than one distinct fixture/date in its metadata (`relevance_ambiguous`). If several candidates pass, pick deterministically (smallest date distance, then `sha256` ascending).
7. **Cross-story**: bytes' `sha256` already bound to another story's asset in the workspace ⇒ `image_cross_story_reuse` (D-11 applies to rss/article/search alike).

Skip codes (extend `ImageSkipReason`): `search_no_candidate`, `search_host_not_allowed`, `rights_unknown`, `rights_unverified`, `rights_disallowed`, `relevance_unproven`, `relevance_ambiguous`, `image_cross_story_reuse`, `image_too_large_for_store`, `image_budget_exhausted`, `search_disabled`; existing `no_image`, `image_source_invalid`, `image_duplicate` kept. Provider/page data is untrusted; passing every gate still does **not** prove the image shows the story's event, and no UI/doc may say so.

### 6.4 One original per story, derivatives, hashes
* **One accepted original per story** (partial unique index); all variants bind `asset_id`; no per-channel copies (CR15); cross-story binding blocked by the composite FK `(workspace_id, hub_id, story_id, asset_id)` (§3.2). Lock order: story lock, then IPL `(workspace, sha256)` key (§5.6).
* Derivative = deterministic `derive(original_bytes, spec)` with `spec_key = sha256(platform|width|height|fit|format|quality|sharp_version)`, unique `(asset_id, spec_key)`, stores `parent_sha256` (= asset's) and its own `sha256`; verification recomputes both from stored bytes. `sharp` version is part of the key.
* Evidence: reuse `ipl-1.0` byte checks and an `attest`-style recompute; asset evidence lives in `cv_image_assets`. Mirroring into `sports_image_evidence` is **not** part of CP06 (D-5, default no).
* Metadata `verification: "deterministic_checks"`; never "licence-cleared" beyond stored evidence, never "semantic validation".

### 6.5 Storage comparison (no purchase)
| | Postgres `bytea` (private table, no grants) | Private object storage |
|---|---|---|
| Fits current stack | **Yes** (images already in DB as base64) | Local test stack excludes `storage-api` (CLAUDE.md) ⇒ disposable-DB tests need it **[V]** |
| Size / cost | ≈ raw size; DB size/backup grows; plan limits **[U]** (issue #59 not analysed here) | cheaper/GB, separate quota/backup/retention **[U]** |
| Atomicity | row + variant binding in one tx | two-phase, orphan sweeper |
| Backup/retention | in DB backups (deleted images persist in backups) | independent lifecycle |
| Access control | RLS + RPC, no new credential | bucket policies + signed URLs = new secret surface |
**Recommendation [A]:** `blob_ref` abstraction, `store_kind='pg'` implemented (originals ≤ 2 000 000 bytes, derivatives ≤ 512 KB), `'object'` reserved, not implemented; move only on Owner decision with measured volume (D-7). Row-size/TOAST and backup impact are **unmeasured** [U].

### 6.6 Retention / purge — proposal only
Proposed (not implemented, no scheduler): originals kept while any variant of the story is non-archived + 30 days; derivatives re-creatable, purge after 14 days unused. **No automatic deletion in CP06.** A purge exists only as the Owner-only `purge_image_derivatives` RPC (§5.3), built only if D-15 approves, run manually; derivatives stay immutable (no DELETE grant or trigger exception otherwise); originals are never purged by CP06; backups retain deleted bytes.

### 6.7 Legacy FN12 stays; recommended separate security issue
Live FN12 image code (A5) is preserved unchanged. Recommended **separate** follow-up issue (not in this PR): "Close the DNS resolve-then-connect window in `image-acquisition.ts` (`assertSafeUrl` → `fetch`) by reusing `createGuardedLookup`", with the CP06 fetcher's negative tests (N4–N6) as the acceptance reference. CP06 does not depend on it.

### 6.8 Cost separation
`image_ai_calls = 0` is a measured counter (static test forbids importing image-generation/vision APIs: AC14); infrastructure cost (egress, sharp CPU, DB storage, search API quota) is reported **separately**; unknown ⇒ "unknown" (CR16).

---

## 7. Generation budget (tokens) — separate from CP07 leases and CP08 quota

### 7.1 Ledger, period, authority [A]
`cv_budget_ledgers(workspace_id, hub_id, period_start date, limit_tokens, selection_cap, reserved_tokens, consumed_tokens, overrun_tokens, in_flight, frozen boolean)`. **Period = calendar month in `Asia/Dubai`** (the product's operating timezone, as `dubaiDate` in `event-identity.ts`): `period_start = date_trunc('month', now() at time zone 'Asia/Dubai')::date`, computed in the DB (D-8 confirms). A reservation settles against its originating ledger even after the boundary. `limit_tokens` is Owner-set via `set_generation_budget` (**Owner only; no manager override**); unset ⇒ `budget_unconfigured` ⇒ generation refuses. Optional `selection_cap` (Owner) so one selection cannot drain the period. The ledger row is created by `set_generation_budget` or on first reserve under `pg_advisory_xact_lock(hashtextextended('cv_budget:' || hub_id || ':' || period_start, 0))` (taken after story/channel locks, §5.6).

### 7.2 Reservation: a hard cap, honest about what is provable
1. **Bound.** `reserved = in_bound + out_cap`, `out_cap = max_output_tokens` (§2.5). `in_bound` must be either (a) the count of the **exact serialized request** under the provider's real tokenizer, or (b) a **demonstrably conservative bound**: `in_bound = utf8_bytes(serialized request) + OVERHEAD`, valid because a byte-level tokenizer never emits more tokens than input bytes; `OVERHEAD` (per-message/special tokens) is a constant that must be taken from provider documentation in the implementation task **[U]**. The estimate `1.25 × heuristic` used by earlier drafts is **not** accepted as a bound. Input is deterministically truncated (facts/summary) to a fixed `max_input_bytes` before bounding.
2. **Atomic reserve** before the call: single statement `UPDATE … SET reserved = reserved + :r, in_flight = in_flight + 1 WHERE NOT frozen AND consumed + reserved + :r <= limit AND in_flight < max_in_flight` — 0 rows ⇒ `budget_exhausted`/`ledger_frozen`/`too_many_in_flight`, **no call**, channels `skipped: budget_exhausted`. `max_in_flight` default 4 [A].
3. **What is and is not claimed.** If both bounds are proven for the provider (input by (a)/(b); output cap honoured by the provider — **[U], must be verified on the real provider in an authorised task**), then `consumed ≤ limit` strictly and overrun is 0. **Until proven, CP06 makes no strict bound claim**: actual usage may exceed a reservation, each call can overrun independently, and with *n* in-flight calls the total excess is bounded by nothing provable (not "one batch's overrun").

### 7.3 Aggregate overrun accounting and freeze
On settlement `consumed += actual` (always actual, never the reservation); `overrun = max(0, actual − reserved)` is added to `overrun_tokens`. The first settlement with `overrun > 0` sets `frozen = true`: no new reservation succeeds until the **Owner** calls `unfreeze_generation_ledger` (audited, with note). In-flight calls at freeze time still settle and may add overrun; the invariant stated in reports is `consumed_actual = limit-governed reservations + overrun_tokens` with `overrun_tokens` shown separately, never netted. The race test asserts the provable forms only: `reserved + (consumed − overrun) ≤ limit` at all times and "no new reservation after freeze".

### 7.4 Sent marker, fencing, ambiguity, retry
* **Claim before call (CAS).** `claim_batch_for_send(batch, claim_token uuid)`: `UPDATE cv_generation_batches SET status='sent', claim_token=:t, claimed_at=now() WHERE id=:b AND status='reserved' AND claim_token IS NULL RETURNING id`; committed **before** the HTTP call. 0 rows ⇒ another caller owns it; this caller **must not send**. Settlement/failure RPCs require `status='sent'` **and** `claim_token = :t` (fencing): a stale or foreign caller cannot settle. Two callers sending the same reserved batch is therefore impossible by construction (exactly one CAS winner).
* **Release only when provably unsent.** Because the claim precedes any call, `claim_token is null` ⇒ no call was ever made ⇒ `release_unclaimed_reservation` is safe. After a claim, "unsent" can **never** be inferred automatically: a crash after claim, a timeout, a network drop or any 5xx ⇒ outcome **ambiguous**; the reservation stays held and is counted as consumed at its reserved amount for budgeting purposes (`usage_source = unknown`, never zero) until reconciled.
* **Retry classification.** *Safe retry* (new attempt row, new reservation, caps of §4.3): the previous call completed and was settled (whole-batch reject after a parsed response, `finish_reason=length`) or the provider returned a **definitive pre-generation error** (4xx validation/auth; any other code is ambiguous unless the provider documents it [U]). *Ambiguous* (timeout, dropped connection, 5xx after send, crash after claim, unparsed partial stream): **no automatic resend**, ever; only an Owner reconcile can unlock the reservation, and a new attempt may then be created explicitly.
* No SDK auto-retry (mirror `EditorProvider`); ≤1 call per attempt.

### 7.5 Reconcile (Owner-only, audited)
`reconcile_generation_reservation(reservation, resolution ∈ {consumed_estimated, consumed_actual(usage), released_confirmed_unsent}, evidence_ref)` — `has_workspace_role(ws,'owner')` only; a manager (even with HUB `manager`) cannot reconcile, change a limit, unfreeze or override a budget. `released_confirmed_unsent` requires an Owner-supplied evidence reference (e.g. provider-side usage log checked manually); the DB stores it, it cannot verify it. Metrics `ambiguous_count/tokens`, `overrun_tokens`, `frozen` are read-model fields. No automatic TTL conversion exists in CP06; stated consequence: ambiguous reservations hold budget until the Owner reconciles.

### 7.6 Scenario estimates — **assumptions, not measurements**
Assumptions [A]: one story; K = 10; fixed prompt+claims input 1 200 tokens per call; +300 input per channel; 200 output per channel; one compat group per platform (profiles differing in any hard constraint split groups — see worst-case column); regenerate excluded. **Token counts are guesses, not tokenizer output; reservation uses the §7.2 bound which is several × larger than these estimates, so the Owner limit must be sized on the bound, not on this table. No price is assumed.** Integer platform mix per scenario (Telegram/Discord/Facebook), chosen to sum exactly to N near 60/25/15 %:

| N | Mix T/D/F | Calls = Σ ceil(n_p/10) | Input tokens | Output tokens | Worst (1 call per channel) in / out |
|---|---|---|---|---|---|
| 1 | 1/0/0 | 1 | 1 500 | 200 | 1 500 / 200 |
| 10 | 6/2/2 | 1+1+1 = 3 | 6 600 | 2 000 | 15 000 / 2 000 |
| 90 | 54/23/13 | 6+3+2 = 11 | 40 200 | 18 000 | 135 000 / 18 000 |
| 250 | 150/63/37 | 15+7+4 = 26 | 106 200 | 50 000 | 375 000 / 50 000 |
| 500 | 300/125/75 | 30+13+8 = 51 | 211 200 | 100 000 | 750 000 / 100 000 |
Formulas: input = calls×1 200 + N×300; output = N×200; worst = N×1 500 in, N×200 out. Retry envelope: ceiling of §4.3 (`2×B + max(1, ceil(0.3·N))` calls), **not** "+30 %". Per **story**; S stories multiply linearly. Sizing inputs for Owner limits only — not measured capacity/cost, no claim about provider limits or wall-clock inside a Vercel function (batches are sequenced by a future runner [U]).

---

## 8. Acceptance traceability and tests

### 8.1 CP06 subset
| Req | Acceptance | CP06 test(s) | Expected |
|---|---|---|---|
| CR03 / AC03 | S×C eligible → exactly S·C variants, 1 active per pair | `T-DB-card`: S=3,C=4 fake LLM ⇒ 12 `cv_variants`; same `request_key` replay ⇒ still 12; new key ⇒ 12 variants with revision 2 | 12 rows, 0 duplicates; F-D01 fail / F-D02 pass |
| CR05 / AC05 | contextual emoji; compliance wins | F-E01/E02 + unit | 0 emoji sensitive; `conflict_resolution` row |
| CR06 / AC06 | profile layers, mandatory, editorial-off, system rules win | `T-SNAP-1`: later profile edit ⇒ variant keeps old snapshot; mandatory not overridable; editorial-off drops only editorial fields; `technicalLimit` still enforced; **`T-SNAP-2`**: same-HUB wrong-channel snapshot ⇒ FK violation; wrong platform ⇒ FK violation | exact |
| CR07 / AC07 | fact ids, reject unknown entity/number/relation | F-F01…F-F17 | codes as table |
| CR08 / AC08 | QC record per variant; fail not forwarded; bounded regenerate | `T-QC-rec`: every revision ≥1 QC row; `qc_fail` cannot activate; regenerate ≤ 2 and within the §4.3 cap | exact |
| CR11/12 / AC11/12 | order recorded in `source_kind` | `T-IMG-order` | `rss` before `article` |
| CR13 / AC13 | §8.2 | §8.2 | |
| CR14 / AC14 | no AI image | static test: no image-generation/vision import under `src/lib/variants/**`; `source_kind` CHECK | pass |
| CR15 / AC15 | 1 asset/story, derivative cache, cross-story blocked | `T-DB-asset`: 5 variants share 1 `asset_id`; same `(asset, spec)` ⇒ 1 derivative; story B → story A asset ⇒ FK violation | exact |
| CR16 / AC16 | `image_ai_calls = 0` separate | unit | exact |
| Parity | same cardinality/QC | `T-parity` | equal |
| Image gate | no valid asset ⇒ no active variant | `T-img-gate` | RPC `22023` |
| Ownership | no cross-story/channel references | `T-OWN`: revision with another story's selection / revision / asset / fact ⇒ FK violation | exact |

### 8.2 CR13 positive / negative (offline: fake fetch/resolver, fixtures; 0 network)
| ID | Case | Expected |
|---|---|---|
| P1 | RSS+article absent; allow-listed candidate, CC-BY on page and provider, ≥2 entities + date anchor, valid bytes | asset `source_kind=search`, licence+page URL+timestamp stored |
| P2 | real `commons` adapter parser on offline fixture (and `openverse`) | candidates parsed into `ImageCandidate`, 0 network |
| N1 | RSS image valid | provider call count = 0 |
| N2 | RSS invalid, article valid | provider calls = 0; `source_kind=article` |
| N3 | host not allow-listed / empty allow-list / activation row absent | `search_host_not_allowed` / `search_disabled` |
| N4 | URL resolving to 127.0.0.1 / 10.0.0.0/8 / `::1` / `fd00::1` / `::ffff:10.0.0.1` / 169.254.169.254 — **for rss, article, search and rights-page fetches alike** | `image_source_invalid`, 0 bytes read |
| N5 | public host 302 → private IP or non-allow-listed host | rejected at that hop |
| N6 | DNS double answer (public first, private at connect) via fake resolver sequence | rejected at connect |
| N7 | wrong MIME, magic mismatch, > 2 MB, > 8000 px, < 400 px, > 25 MP, bomb dims | `image_source_invalid` / `image_too_large_for_store` |
| N8 | licence missing / NC / ND / SA / all-rights-reserved | `rights_unknown`/`rights_disallowed` |
| N8b | provider says CC-BY but source page shows another/none | `rights_unverified` |
| N9 | entities absent / stock markers | `relevance_unproven` |
| N9b | same two teams, **old match** (date outside ±3 days, or no date) | `relevance_unproven` |
| N9c | metadata names two fixtures/dates | `relevance_ambiguous` |
| N10 | bytes equal another story's asset | `image_cross_story_reuse` |
| N11 | no candidates anywhere | channels `skipped: no_image`; no `qc_pass` text-only |
| N12 | provider throws/times out | `search_no_candidate`-class skip, no retry loop |
| N13 | slow earlier steps consume 85 s of 90 s | search gets ≤ 5 s / remaining candidates; never a fresh clock/count (`image_budget_exhausted` when 0) |
| N14 | static test: no new CP06 module imports `acquireSourceImage`/`assertSafeUrl` | pass |

### 8.3 DB / concurrency / rollback / doubles
* RLS and ownership: §5.4.
* Concurrency (two-session scripts with `pg_sleep` barriers like `route_claim.sh`): (1) two `activate_variant_revision` ⇒ one active; (2) two `record_generation_result` same `(batch,output)` ⇒ one row; (3) two asset attaches same story ⇒ one accepted; (4) selection create twice with same key ⇒ one selection; (5) **T-LOCK** (§5.6); (6) **budget race**: two reservers for the last tokens ⇒ exactly one succeeds, `reserved + (consumed − overrun) ≤ limit`; (7) **claim race**: two callers `claim_batch_for_send` the same batch ⇒ exactly one gets the row, the loser's call count to the fake LLM = 0; (8) stale-token settle ⇒ rejected.
* Crash fixtures: crash after reserve before claim ⇒ `release_unclaimed_reservation` succeeds; crash after claim before call and crash after call before settle ⇒ `ambiguous`, not auto-releasable, not auto-resent; Owner reconcile releases/consumes; manager reconcile ⇒ `42501`.
* Overrun fixtures: provider usage > reservation ⇒ `consumed` charged actual, `overrun_tokens` recorded, ledger frozen, next reserve refused until Owner unfreeze; 3 in-flight calls all overrunning ⇒ all recorded (no claim of one-batch bound); unknown usage ⇒ counted at reservation, `usage_source=unknown`.
* Authority fixtures: manager session calling `record_generation_result` / `claim_batch_for_send` / `add_story_facts` / `attach_image_asset` / `set_generation_budget` ⇒ `42501`; flag Off ⇒ `feature_disabled`; HUB A enabled does not enable HUB B.
* Rollback: `tests/db/rollback/cp06_rollback.sh` applies migration + `_down.sql`, asserts CP04/CP05 objects and data unchanged (extend the `LAST_CP05` boundary pattern); dropped index restored state.
* Doubles inside tests only: `FakeLlm` (scripted, records requests, asserts no tools/secrets, counts calls), `FakeSearchProvider`, fake resolver/fetch. CI assertions `real_llm_calls = 0`, `real_search_calls = 0`, `real_network = 0`.
* Failure isolation: batch A ambiguous ⇒ batch B persisted and settled; one `qc_fail` ⇒ siblings `qc_pass`.
* `npm run check` and `npm run test:db` required for the implementation PR; **not run for this docs-only PR** (§11/Appendix A).

### 8.4 Later gates (listed, NOT CP06)
CP07: no duplicate claim by 2 workers, lease expiry → `outcome_unknown`, DLQ, backoff. CP08: stop → 0 *new* sends, approval exact-version/destination, quota atomic reserve, per-channel dedup, Auto/Semi delivery parity, `worker-*.test.ts` and `tests/db/9x` regression. CP09/CP10 as in the roadmap.

---

## 9. Implementation sequence (only after Owner `GO CP06 IMPLEMENTATION`)
1. Pure TS in `src/lib/variants/**`: claim model, extractor templates, claim-to-text validators, QC rules, batch mapper, differentiation, derivation spec, budget bound calculator (no entrypoint) + unit tests with §4.7 fixtures.
2. Migration + `_down.sql` + `99h_cp06_*.sql` + concurrency + rollback scripts; types regenerate.
3. Image: guarded fetcher, rights-page verifier, relevance gates, **real `commons`/`openverse` adapters with offline fixtures** (needs the §6.2 verification task done first), asset/derivative RPCs.
4. Budget ledger/claim/reconcile RPCs + race/crash/overrun tests.
5. Boundary/static tests (no worker import, no AI-image API, no legacy SSRF-prone helper, no network); docs update.
6. Independent review; Owner gate. One commit per step; nothing touches CP07/08 code; no activation, no flag, no live call.

## 10. Risk register
| ID | Risk | L | I | Mitigation |
|---|---|---|---|---|
| R1 | Deterministic QC passes a semantically wrong sentence | M | H | Claim-bound validation, fail closed on free prose, never claim fact-check; human approval stays the CP08 gate |
| R2 | Claim templates reject good Vietnamese text / limit style | H | M | Conservative fail + bounded regenerate; calibrate on approved data; D-14 |
| R3 | Prompt injection via source text | M | M | Data block, no tools/secrets, slot-bound output, post-validation |
| R4 | Image rights misjudged / provider-asserted licence wrong | M | H | Page-level rights evidence, approved set, empty allow-list default, activation only after verified terms |
| R5 | SSRF / rebinding | M | H | Connect-time guard on every CP06 path; legacy path unchanged + separate issue |
| R6 | DB bloat from bytea | M | M | 2 MB cap, derivative caps, `blob_ref`, measure before scale |
| R7 | Budget overrun with several in-flight calls; ambiguous reservations hold budget | M | M | Provable bound or no strict claim, aggregate overrun accounting + freeze, Owner reconcile |
| R8 | Accidental coupling to live FN12 | L | H | no import (static test), per-HUB Off, no entrypoint |
| R9 | Eligibility drift between selection and send | H | H | CP08 recheck (H2), stored credential_version/snapshot |
| R10 | Provider terms unknown / adapter built on unverified schema | H | M | Verification task first; activation Owner-gated; disabled by default |
| R11 | Thresholds mis-calibrated | H | M | Blocking floors are conservative constants; band warn-only; no quality claim |
| R12 | Engine authority mechanism undecided (no service-role) | M | H | D-13 blocks activation; tests use `set role`; managers cannot forge |

## 11. Owner decisions
**Resolved by verification (no Owner input):** D-1/D-12 HUB↔project is 1:1 `[V]` (`hub_registry.sql` L24–44); `eventKey` is project-free `[V]`.

**Hard blockers (each gates a specific step, not the design review):**
| ID | Decision | Gates | Recommended default |
|---|---|---|---|
| D-13 | How the engine runs as `contentpilot_cp06_engine` without service-role | any activation | decide before activation; implementation proceeds with tests |
| D-2 | Real image-search provider + run the §6.2 verification task | §9 step 3 real adapter and any search activation | verify Commons first, Openverse second; none active until terms recorded |
| D-8 | Token limit per HUB/month (Dubai) and `selection_cap` | any generation | Owner sets; unset = refuse |
| D-14 | Accept claim-bound (templated-style) captions, fail closed on free prose | §2.3 / step 1 | accept |

**Recommended defaults (adopted at GO unless the Owner overrides):** D-3 licence set CC0 + CC-BY + PDM only · D-4 differentiation targets 0.34/0.80 as warn band, floors blocking · D-5 no mirroring to `sports_image_evidence` · D-6 `health_status` informational · D-7 pg bytea, 2 MB originals · D-9 K = 10 · D-10 Vietnamese only · D-11 reject cross-story image reuse · D-15 no purge RPC until measured need.

## 12. Design decisions (summary)
Canonical key = project-free `eventKey` per HUB with follow-up identities; facts are bound claims with evidence occurrences and content-addressed ids; text is slot-bound and fails closed; ownership enforced by composite FKs including channel **and** platform; per-HUB Off switch; engine-only RPCs for anything that could forge QC/budget; claim-before-call CAS and no auto-resend of ambiguous calls; honest budget (bound or no claim, aggregate overrun + freeze, Owner reconcile); real search adapters shipped disabled, activation gated on verified terms; one connect-time-guarded fetcher for every CP06 image path; legacy FN12 untouched.

## 13. Explicit exclusions (restated)
UI redesign · manual Content Studio publish · AI Agent changes · new publisher · queue/leases (CP07) · delivery/approval/quota (CP08) · analytics UI · CP09–10 · production capacity/cost claims · production migration · purge · any real model/search/network call · secrets · flag enablement · service-role.

---

## Appendix A — Document/link validation
Revision 2 validated, at head `3b62a19` + this revision: repo file paths cited in this file exist (`test -e`, see PR report); line citations were re-read from `hub_registry.sql` L1–44, `event-identity.ts` L297–366, `…cp05_content_profiles.sql` L21, L115–147, L393, L496, L561–644, `…cp04_1_roles_and_delivery_route.sql` L23–54, `image-acquisition.ts` L74/78/82/338, `image-budget.ts` L5–6, `safe-fetch.ts` L18. External URLs (§6.2) are **pointers, not fetched** ⇒ [U]. Platform URLs referenced indirectly come from `system-rules.ts` (CP05, not re-verified).

## Appendix B — Items not verified
Entity recall and Vietnamese predicate/hedge/negation lexicons; provider licence/terms/response schemas; provider tokenizer overhead and whether `max_output_tokens` is honoured; which provider status codes are definitive-unsent; Facebook length limit and platform emoji policies; object-storage plan limits; `sharp` memory behaviour on the deploy runtime; issue #59; acquisition order of every CP05 function other than those cited in §5.6.

## Appendix C — Proposed file map (implementation, not created now)
`src/lib/variants/{claims,extract,render,qc,batch,differentiation,image-chain,safe-image-fetch,image-search/{provider,commons,openverse},rights-page,derive,budget}.ts` (+ tests + offline fixtures), `supabase/migrations/<ts>_cp06_variant_engine.sql`, `supabase/rollback/<ts>_cp06_variant_engine_down.sql`, `tests/db/99h_cp06_variants.sql`, `tests/db/concurrency/cp06_*.sh`, `tests/db/rollback/cp06_rollback.sh`.

## Appendix D — Review evidence
Round 1: `egm:egm-design` (findings 1–15) and `egm:egm-zoom-out` (findings 1–12) reviewed the first draft; accepted items were folded into this document. Round 2: Independent Design QC "REQUEST CHANGES" (9 findings) on head `3b62a19`; every finding is addressed in the normative sections above (1→§2.1/A11, 2→§2.2–2.3/§4.7, 3→§3.1–3.2/§5.6, 4→§6, 5→§4.2/§4.8/§3.2, 6→§4.4, 7→§7, 8→§5.2–5.3/§3.4/§5.8, 9→§11). The `/egm:egm-brainstorm`/`egm-draft` skills were not run; revision 2 was not re-reviewed by an EGM agent. Reviewer output is model opinion, not verification; no EGM artifact files were written.
