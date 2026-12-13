# CP06 — Content Variant Engine & Shared Images (DESIGN ONLY)

Issue #112 · Baseline `main` = `2e4e3b5fab56bdcda4c65c861ec6f59536492489` (CP05 UI release `3a6abb5`, README `9e2e229`, plugin/workflow updates up to #110). **Revision 5** (Owner-approved Humanizer simplification on `129c63e`): §2.6 rewritten as the Humanizer writing component with two separate integration paths plus Unified QC; the standalone Anti-Slop engine, its style gate, style thresholds and D-17 are removed. (Revision 4, Owner GO HUMANIZER AUDIT on `ec8455f`, had added the Anti-Slop section; superseded.) **Revision 3** (Owner editorial decision D-14 on checkpoint `8532926`): flexible professional social-editor writing with strictly source-grounded facts replaces the closed-template / slot-only caption model. Revision 2 amendments (Independent Design QC on `3b62a19`) stay merged into the normative sections; there is no amendment appendix and no section that contradicts another.
Status: **design gate. This document is the only change. No runtime, SQL migration, schema/type, UI, workflow, ENV, dependency, flag or README change. It does not authorise `GO CP06 IMPLEMENTATION`; the Owner decides after review.**

Evidence tags: **[V]** verified in source/migration/test at the baseline commit (path/symbol/line given) · **[A]** proposal in this design (nothing tagged [A] exists in `main`) · **[U]** unresolved / not verified. No production access, no model call, no image/search call, no live RSS scan, no social send and no credential were used to write this document.


> ## Amendment A1 — Owner scope decision 2026-12-11: Internet Search Fallback REMOVED from CP06 (supersedes the earlier "simplified search" approval)
>
> Original text below is kept for traceability; where it conflicts with this box, **this box wins**. Decision recorded in PR #117 (owner comment 2026-12-11) — an owner-approved scope change, not a silent rewrite.
>
> * Image chain is **RSS image → original article image → `no_valid_image`**. No search of any kind (no Google/Vertex/Brave/Serper/Openverse/Wikimedia, no AI image, no extra model call, no search cost).
> * `no_valid_image` is a durable skipped outcome under the existing QC semantics: the story/variants are not `qc_pass`, there is **no publish handoff**.
> * Superseded: §6.1 step 3, **§6.2 (search adapter, CR13)**, the `search` rows of the §6.3/§10 acceptance tables (`search_*` skip codes, N12, N13), **D-2** and implementation "Step 3E". D-2 and Step 3E are **no longer blockers**; there is nothing to verify before a "real search adapter" because none will exist.
> * Unchanged and still mandatory: publisher RSS/article reuse-rights policy, one connect-time-guarded fetcher (SSRF/redirect/byte/pixel/deadline), full-decode validation, atomic durable storage, deterministic derivatives and shared cache, exact-revision binding.
> * Implementation: `SearchProvider`, query builder, relevance and rights-verifier code and tests deleted; `source_kind` is `rss | article` only in TS and, via migration `20261211180000_cp06_image_no_search.sql` (additive CHECK `cv_image_assets_no_search`; down script provided), in the DB. Acceptance tests: `shared-image.test.ts` (no request outside configured hosts when both stages fail; static check that no search symbol exists), `acquire.test.ts`, `99k_cp06_image_assets.sql` (`search` kind refused 23514).

---

## 0. Scope, exclusions, method

**In scope (CP06):** canonical story + claim-bound facts, channel selection snapshot, per-channel variant generation (batch by platform), variant QC/regenerate, shared image asset chain (RSS → original article → Internet search only if both fail, CR13), generation token budget, schema/RLS/RPC proposal, acceptance traceability.

**Explicitly excluded** (Owner issue #112 §7): UI redesign, manual Content Studio publish, AI Agent changes, any new publisher, queue/leases (CP07), approval/delivery/Auto-Post behaviour and quota (CP08), analytics UI (CP09), scale/production capacity claims (CP10), flag flips, cut-over of the working FN12 worker, AI-generated images, AI image analysis, paid image services. CP06 writes **no** `publish_deliveries`, `content_publish_requests` or approval rows, and designs **no** queue, lease or delivery code.

**Method.** Sources read: `CLAUDE.md`, `AGENTS.md`, `docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`, `docs/product/{PRODUCT_ROADMAP,PRODUCT_REQUIREMENTS,SYSTEM_ARCHITECTURE,QUALITY_STANDARDS,SCALING_STRATEGY}.md`, `docs/architecture/{CP04_1_DYNAMIC_CHANNEL_DESIGN,CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES,ipl-image-pipeline,sports-news}.md`, and the source/migrations cited per row. Revision 2 re-read, with line numbers: `supabase/migrations/20261206090000_hub_registry.sql`, `…20261207100000_social_channels.sql`, `…20261209090000_cp04_1_roles_and_delivery_route.sql`, `…20261210090000_cp05_content_profiles.sql`, `src/lib/sports-news/event-identity.ts`, `image-budget.ts`, `image-acquisition.ts`, `safe-fetch.ts`. Revision 3 edited this document only and read no further source file (Appendix A). Open PRs at start: #88 and #40 (unrelated). EGM review evidence: Appendix D.

---

## 1. Audit — what exists, what is reused, what is a gap

| # | Area | Verified fact [V] (path / symbol) | CP06 decision |
|---|---|---|---|
| A1 | FN12 worker is **single-destination** | `src/lib/sports-news/worker.ts` `runSportsNews` → `executeSportsNews`: Off check (`readAutomationMode`), `begin_sports_scan` gate, `resolveDeliveryTokens`, `autoTarget` = one Telegram destination, `postsPerScan` (default `SPORTS_NEWS_OUTPUT_PER_SCAN = 2`, `scoring.ts`), one `writeSportsDraft` per item. `SPORTS_NEWS_DRAFT_CALL_BUDGET = 10` per scan (`scoring.ts`). | **Preserve unchanged and live. Do not rewrite, cut over or touch.** CP06 adds an isolated engine with **no call path from `worker.ts`/`delivery-worker.ts`** (§3.4). |
| A2 | Canonical event / dedup | `event-identity.ts`: `EVENT_IDENTITY_VERSION = "event-v4"`, `buildEventIdentity`, `classifyEvent` (`new`/`duplicate`/`follow_up`, returns `matched`), `eventKey`, `clusterKey`, `extractFacts`, `manualReviewReason`. Stored in `public.sports_news_event_matches` (`event_key`, `matched_event_key`, `reasons`, `evidence`; unique `(project_id, source_url, decision)`) and `public.sports_news_items` (PK `(project_id, source_url)`). **The key never embeds a project**: match `eventKey = hash([clusterKey, scores, facts])` (`event-identity.ts` L339–342), person `eventKey = hash([clusterKey, status, facts])` (L357–360), unresolved key = `hash([version,"unresolved",titleFolded,date])` (L312). | **Reuse `eventKey` as the canonical-story natural key** scoped by HUB (§2.1). Facts today are *strings from fixed patterns* (`"fee:50m"`), not addressable claims → gap G1. |
| A3 | Score | `scoring.ts` `scoreSportsNews`, `calculateNewsScore`, `SPORTS_SCORING_RUBRIC`; `sports_news_scoring_configs`. | Reuse as the "story selected" input; CP06 does not re-score. |
| A4 | Editor / caption QC | `editor.ts`: `draftSchema` (`z.strictObject`, title ≤80, body ≤1200), `SPORTS_CAPTION_BUDGET = 1000`, `writeSportsDraft`, `normalizeSportsCaption`, `countEmoji`, `isSensitiveCaption`, `pickContextEmoji`, `CaptionResponseError`. `caption-quality.ts`: `validateSportsCaption`, `numbers()`, reject reasons `low_information_source`, `ungrounded_number`, `invented_quote`, `meta_language`, `generic_filler`, `repeated_phrasing`, `MIN_SOURCE_CHARS = 30`. | **Reuse the pure QC helpers** by import (emoji, sensitive, `numbers()` as a *secondary* check, `meta_language`). Gaps: G2 one caption per call, single language, no per-channel output id, token-membership grounding only (insufficient, §2.3). Style-judging helpers (`generic_filler`, `repeated_phrasing`) are warn-only in CP06 (§4.6). |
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
* **Unresolved branch [V].** `subjectKind = "unresolved"` identities exist (L311–318; reasons `no_event_type`, `mixed_event_types`, `fewer_than_two_teams`, `more_than_two_teams`, `no_named_person`, `too_many_people`). Their key hashes `(version, "unresolved", titleFolded, date)` — also project-free. A story row may be written for audit with `identity_resolved = false`, but `create_variant_selection` rejects it (`story_unresolved`) and 0 LLM calls occur (F-F27).
* `cv_source_revisions` = **immutable** capture of one fetched source text: `(story_id, revision)`, `source_url`, `source_host`, `published_at`, `fetched_at`, bounded `title` (≤300) and `summary` (≤4 000), `content_sha256`; `unique (story_id, source_url, content_sha256)`; append-only (`refuse_change` trigger, as `content_profile_revisions`). A changed article = new revision, never an update.

### 2.2 Facts as bound claims (replaces token-membership grounding) [A]
A fact is a **claim**, not a token:

`claim = { subject, predicate, object?, value?, unit?, time?, stage?, polarity ∈ {affirmed, negated}, modality ∈ {stated, reported, rumour, hedged}, attributed_to? }` — `attributed_to` is the party the **source** attributes the claim to (an outlet, an official, a club statement), read from the source revision; absent when the source asserts the claim in its own voice.

* `subject`/`object` are story entity ids (team, person, competition) resolved from the identity, each with an **alias set** (folded full name, surname, short name, nicknames seen in the source); source outlet names of the pinned revisions are known as attribution parties. `predicate` ∈ a **closed enum for stored facts** (v1: `match_result{home, away, home_goals, away_goals}` (ordered), `transfer_fee{player, to}`, `transfer_status{player, from?, to?, stage ∈ interest|talks|agreed|medical|completed|denied}`, `contract_length`, `injury_duration`, `availability{player, status ∈ injured|suspended|available}`, `appointment`, `quote{speaker, text}`); `unit` ∈ closed enum (`goals`, `eur|usd|gbp|vnd` as written, `days|weeks|months|years`, `minutes`). Anything outside the enums is **not stored as a fact** (`fact_unsupported`, logged), so it can never be linked by a variant and text about it cannot be asserted (§2.3). No LLM-proposed fact is accepted unless a deterministic extractor re-derives the same claim from the source span. **The enums bound the fact store, not the prose.**
* **Evidence occurrences.** `cv_fact_evidence (story_id, fact_id, source_revision, span_start, span_end, span_sha256)`: a normalized claim has **one row in `cv_facts` and 1..n evidence rows** (the same claim repeated in the title, lede and a later revision is one fact with several occurrences). `source_revision` is the immutable revision of §2.1; `span_sha256` lets an audit confirm the span still equals the stored text.
* **Fact id / versioning.** `claim_sha256 = sha256(canonical_json(claim))` over *all* fields including `polarity`, `modality`, `stage` and `attributed_to`; `fact_id = "f_" || first 16 hex of sha256(story_id || "|" || claim_sha256)`; the full `claim_sha256` is stored with `unique (story_id, fact_id)` and `unique (story_id, claim_sha256)`. A changed uncertainty, negation, unit, value or attribution is a **different claim ⇒ a different fact_id**; an id is never reused for different provenance. Id-prefix collision with a different `claim_sha256` ⇒ ingest fails closed (`fact_id_collision`). If a later revision restates a claim with a different modality (e.g. rumour → stated), both facts exist; a selection pins the facts of its pinned revisions (§3.1), so a variant can only use the claims that match the revisions it was generated from.
* **Extraction is deterministic**: reuse `extractFacts`, `buildEventIdentity` outputs, `scoresIn` ordering (home/away follows the title's team order **as resolved by the extractor; if the order is not derivable the score is stored undirected and then no variant may state a winner or loser from it**), quote regex, plus new **source-side** extractor patterns (they read the source; they never constrain how the AI writes). Unknown wording ⇒ no claim ⇒ fewer facts, never guessed facts.

### 2.3 Flexible professional writing, strictly source-grounded facts (Owner decision D-14, approved) [A]
**Owner decision (verbatim, D-14):** "Tin có thể chưa chính xác (dạng tin đồn) nhưng văn phong phải hấp dẫn nhé, cứ cho AI linh hoạt về văn phong, hook và cách dẫn dắt, nhưng khóa chặt dữ kiện, số liệu, tên cầu thủ, tỷ số". Reading: the **story may be a rumour** and the post may say so, but it must read like a good social editor — **style is free, facts are locked**. This replaces the earlier closed sentence templates, closed verb/phrase lexicon and slot-only rendering. It approves the editorial direction only; it is not `GO CP06 IMPLEMENTATION`.

| Layer | Decided by | Content |
|---|---|---|
| Free (editorial) | the AI, inside the profile and system rules | hook, headline, angle, sentence structure and length, transitions, tone and voice, CTA wording, evaluative commentary, rhetorical questions, emoji/hashtags. **No mandatory sentence skeleton, no closed verb/phrase lexicon, no slot-only rendering, no vocabulary cap**; the model writes numbers, names and scores in natural form. |
| Locked (facts) | the canonical claims of the pinned source revision (§2.2, §3.1) | entities and aliases, numbers/units/dates/money/durations, scores and their direction, quotes and speakers, source attribution, negation, certainty (rumour / reported / stated; negotiation vs completed). The immutable source revision and canonical claims remain the only authority; nothing the model emits can add or change a claim. |

**2.3.1 Claim-linked structured output.** The model returns `segments[]` (§4.2): `{field, text, break_after, intent, claim_ids[]}`. `intent` and `claim_ids` are *declarations*. The checks below run on the segment **text**; a link or an intent never exempts text (a `rhetoric` segment containing a number is still checked; correct `claim_ids` next to contradicting text still fails).

**2.3.2 Factual assertion vs non-factual rhetoric.** A segment is **factual-bearing** if its normalized text contains any of: a numeric/date/time/money/percent/duration literal (digits, full-width digits, number words); a story-entity mention together with an event/state verb from the detector list or with a second entity; a quotation or reporting verb; an attribution cue; a certainty/definitive cue; a relation/comparison/scoped-superlative cue; an unknown named-entity candidate; an invented persona, eyewitness or fan-reaction claim (§2.6.4). Factual-bearing segments must pass C1–C11 and carry ≥1 valid `claim_ids`. A segment with none of these (hook words, unscoped evaluation such as "mãn nhãn" or "kịch tính", emotion, CTA, hashtag, emoji, a question with no presupposition) is **non-factual rhetoric**: no link needed, never failed for being creative, subject only to profile, system, language and sensitive-topic rules. Detector lists are **detectors, not writing constraints**: versioned data under `qc_code_version`, seeded small and extended from reviewed rejections (seeds unverified, Appendix B).

**2.3.3 Deterministic checks.** Run per segment (the headline is a segment judged in its own scope) on text normalized with NFKC, zero-width/control stripped, full-width digits folded, case/diacritics folded for matching only.
| # | Check | Rule ⇒ code |
|---|---|---|
| C1 | Entity / alias | every person/team/competition mention resolves through the story alias set; unresolved capitalised multi-word candidate ⇒ `entity_unknown`; entity absent from every linked claim in a factual segment ⇒ `entity_unknown` |
| C2 | Number / unit / date | every literal equals a linked claim's value **after format normalization only** ("50 triệu euro" = "€50m" = "năm mươi triệu euro"); no conversion, rounding or inference: "3 tháng" vs 3 weeks ⇒ `unit_mismatch`; "21 ngày" or a shifted date ⇒ `value_not_in_claims` |
| C3 | Value ↔ subject | the nearest story-entity mention before the literal (else after it in the segment; else earlier in the same paragraph) must be subject/object of a linked claim holding that value, else `value_subject_mismatch` (right amount, wrong player); two plausible owners ⇒ `value_attachment_ambiguous` |
| C4 | Score direction | `A x-y B` is checked against the directed claim; with a relation cue, the cue's direction (winner/loser/draw detector) must agree with the directed score; two teams plus a score but neither pattern nor a recognised cue ⇒ `direction_unverifiable` (that claim only; hint "write the score as A x-y B"); reversed ⇒ `score_direction_mismatch`; an undirected stored score can never carry a winner/loser |
| C5 | Quote / speaker | text inside quotation marks equals a `quote` claim (whitespace and quote-mark normalization only) and the speaker named in the same or adjacent clause is the claim's speaker (`quote_mismatch`, `quote_speaker_mismatch`); indirect speech is a factual assertion needing a quote/statement claim |
| C6 | Attribution | named attribution ("theo X", "X xác nhận/cho biết") equals the claim's `attributed_to` or a source outlet of the pinned revisions, else `attribution_fabricated` (this includes upgrading "the outlet reports" to "the club confirms"); anonymous attribution ("nguồn tin", "tin đồn") only for non-`stated` claims |
| C7 | Negation | negation cue present ⇔ linked claim `negated` (`negation_mismatch`, both directions) |
| C8 | Certainty | asserted certainty equals the claim's. A non-`stated` claim needs an uncertainty/attribution cue in its segment (body: or earlier in the same paragraph, i.e. since the last `break_after`), or a question/conditional form, else `uncertainty_lost`. A definitive cue or a higher `stage` than the claim ("chính thức", "đã gia nhập", "ký xong" vs `talks`) ⇒ `certainty_inflated`; a hedge on a `stated` claim ⇒ `certainty_deflated`. **The headline is judged alone**: body hedging never rescues it (`headline_certainty_inflated`). Negotiation vs completed is a `stage` comparison, not a free-text guess |
| C9 | Questions | a question is non-assertive for C8, but its entities/values still pass C1–C3. A wh-question presupposing more than the claim ("khi nào X ra mắt Y?" with stage `talks`) ⇒ `presupposition_unsupported`; a loaded presupposition about a named person with no claim ("vì sao X phản bội …?") ⇒ `unsupported_relation`; tag questions ("…đúng không?") are assertions of their clause |
| C10 | Relation / superlative | causal, sequence and comparison cues between story entities/events, and scoped superlatives/firsts/records ("nhất mùa", "lần đầu", "kỷ lục", "chưa từng"), need a linked claim: `unsupported_relation`, `unsupported_superlative`; unscoped evaluation is free |
| C11 | Link integrity | each `claim_ids` ∈ the selection's pinned non-conflicting set (`claim_not_in_selection`, `claim_conflict`); factual-bearing segment without a link ⇒ `claim_link_missing`; the post links the story's lead claim at least once in the headline or first body segment (`lead_claim_missing`, so a post cannot be hype with no news) |

**2.3.4 Fail closed on the claim, not on the prose.** A failed check marks that segment and claim with `(segment_seq, code)`; the variant is `qc_fail` only because it contains a factual segment that could not be grounded. Creative non-factual segments never cause a failure. Ambiguity (unverifiable direction, ambiguous attachment, unknown entity candidate) fails that factual claim. Bounded regenerate (§4.3) receives codes, segment seqs and the style-neutral hints above — never the rejected text or source text; exhaustion ⇒ `qc_fail` / `skipped: budget_exhausted`. The engine never edits text on the model's behalf.

**2.3.5 Honest limits.** These are lexical/structural checks against canonical claims, **not** semantic proof. They do not detect: implicature or sarcasm; omissions and cherry-picking; anaphora across segments ("hai bên", "anh ấy") beyond the nearest-entity rule; entity-only event assertions whose verb is not in the detector list (an invented "ghi bàn"); nicknames missing from the alias set (a false positive ⇒ regenerate); number words or date forms outside the parser; claims that are correct in the source but false in reality. False rejections are expected, measured (reject rate by code) and addressed by extending detector lists under a new `qc_code_version`, never by loosening the fact checks. The engine **does not fact-check**: a rumour is reported *as a rumour, with its source*, never confirmed, and no document, UI string or log may say "fact-checked" or "verified true"; the permitted label is "consistent with source claims (deterministic check)". **No second LLM call, judge/entailment model or paid service is part of CP06**; adding one needs a separate Owner approval of cost and calls. CP08 human approval is a review gate, not a fact-check. CR07 is satisfied as *unknown number/entity/quote/relation/certainty rejected*, not as truth.

Adverse and positive fixtures: §4.7.

### 2.4 Fail closed
Unsupported or ambiguous **factual** claim ⇒ that segment fails with a code (§2.3.4); unresolved identity, empty source (< `MIN_SOURCE_CHARS`), schema/refusal/truncation ⇒ `qc_fail` or `skipped` with a code; nothing is "fixed up" silently; a failing variant never becomes active. Creative prose is never a failure cause.

### 2.5 Prompt-injection isolation, bounded structured output
* Source text is **untrusted data**, passed only inside a delimited JSON data block, never concatenated into instructions. The model receives **no tools, no function calling, no URLs to fetch, no secrets, no ids other than opaque per-batch `output_id`s and fact ids**; it is given the **claims** (neutral gloss, certainty label, `attributed_to`, entity alias list), not raw article text.
* Deterministic pre-filter strips control chars and caps lengths (title 300, summary 4 000, facts ≤ 40); instruction-like lines are diverted to a `source_flags` QC note. This is best-effort and **not** claimed to defeat injection; the real controls are the schema, no tools and post-validation against claims.
* Output envelope and per-item rules: §4.2. `max_output_tokens = 500 × channels_in_batch + 200`, hard cap 6 000 (claim-linked JSON is larger than bare captions).

---

### 2.6 Humanizer writing component and Unified QC (Owner-approved simplification, design only) [A]
Purpose: keep D-14 flexible football-social prose reading like a competent Vietnamese sports editor, **without** touching the locked facts (§2.3) and **without** any extra model call. Humanizer is the **official writing component** (Owner decision), used as *compact prompt guidance inside the existing generation call*. There is **no** standalone anti-slop engine, no separate style gate, no style threshold, no AI-authorship score and no detector/spam-filter evasion. Quality is not measured and nothing here claims it.

**2.6.1 Pinned upstream (attributed audit inputs, not instructions; Coordinator observations, not re-verified in this workflow [U]).** This workflow fetched, installed and ran nothing from them (no `npm install`, plugin, dependency, workflow change or other-repo access).
| Source (pinned) | Role in CP06 | Observed (per Coordinator) |
|---|---|---|
| **Humanizer** `blader/humanizer` @ `a32f24407364c74c812b43c15926d638bee1e072`, v4.0.0, MIT © Siqi Chen 2025; `SKILL.md`, `package.json`, `.claude-plugin/plugin.json` read; no dependencies; skill only; 26 pattern headings (rhetorical contrasts, repetitive closers, staged introductions, forced triads, repeated starts, universal dashes, stacked qualifiers, passive/missing subject, inflated importance, vague associations, sales language, borrowed authority, formatting, chatbot residue, redundant explanation …); workflow preserves claims/names/numbers/dates/quotes/citations, matches a writing sample, allows contextual exceptions (informal text); upstream README requires Claude Code ≥ 2.1.142 for the native plugin | **Official writing component** — two distinct integration paths below | its multi-pass rewrite is **not** adopted (no extra mandatory call; it could add ungrounded detail) |
| **Avoid AI Writing** `conorbronsdon/avoid-ai-writing` @ `91e3d58c00f2703cd53103421909658ad5e0c1b7`, v3.41.0, MIT © Conor Bronsdon 2026; docs inspected; `detector/patterns.js`, `detector/validate.js` retrieved with a limited static import scan, **not executed, not fully security-reviewed**; calibrated for English, not Vietnamese; privacy statement is an upstream claim | **Optional audit reference only.** No runtime detector, no dependency, no vendored code or lists, no "AI score" | findings are quality signals, not proof of authorship |

**2.6.2 Two integration paths (kept strictly separate).**
| | Path 1 — Claude Code project skill/plugin | Path 2 — application runtime |
|---|---|---|
| What | Humanizer installed as a project skill/plugin for **developer / agent sessions** | pinned, audited **rules adapted into the engine's generation prompt** |
| When | a **separately authorized, config-only task** after compatibility, security and licence review (Claude Code ≥ 2.1.142 per upstream README [U]; fit with the commit-pinned plugin setup of `docs/CLAUDE_CLOUD_PLUGINS.md`; review of the pinned `SKILL.md`; MIT notice) | part of the CP06 implementation PR, **only after** Owner `GO CP06 IMPLEMENTATION` |
| This design PR | **no installation, no `.claude/settings.json`/plugin/workflow/config edit**; the task is only recommended | design only |
| Production | **never** available to production: a Claude Code plugin does not exist at app runtime and the app must not assume it | the only path production uses |
| Pin | commit `a32f244…` (never a floating ref) | same commit recorded as `humanizer_ref` inside the versioned prompt text |

**2.6.3 Path 2 specification (runtime).**
* **Compact, selected rules.** A static, versioned block (`humanizer_guidance`, part of `qc_code_version` — no new column) holds a *selection* of upstream rules adapted to Vietnamese football social copy, not the full upstream prompt: concrete subject and active verbs; one specific detail instead of vague superlatives; vary openings, rhythm and closers (no repeated closing question/CTA, no staged scene-setting intro, no forced triads or "không chỉ… mà còn…" padding, no stacked qualifiers, no unattributed "experts/many people say", no inflated-importance filler); no chatbot residue or meta text; **no invented persona, first-person experience, fan reaction or engagement promise**; voice, length, emoji, capitals, CTA and informal fan idiom follow the **profile** (a profile-sanctioned CTA, one capitalised emphasis word and short fragments are legitimate); **hedges and attribution required by the claims stay exactly as the claims require; add no fact, number, name, quote or reaction that is not in the supplied claims.**
* **Hard cap ≤ 300 tokens** (proposed bound, not measured): a unit test counts it with the §7.2 tokenizer/bound and fails if exceeded; the cap sits inside the §7.6 fixed-input assumption, so no budget cap changes. Over the cap ⇒ drop rules, never copy the full upstream prompt.
* **Precedence:** system rules > mandatory profile fields > editorial profile fields > Humanizer guidance; and the locked facts/certainty (§2.3) above all of them. Humanizer guidance can never weaken a fact or remove a hedge/attribution a claim requires; on conflict the fact rule wins.
* **No extra stage.** The model writes once; Unified QC checks the *final* text; the only second call is the existing bounded regenerate (§4.3, same attempt/budget caps). **No** separate humanization call, rewrite pass, API, model or dependency; the engine never edits text.
* **Licence notice.** The adapted text is derived from MIT material: the implementation PR must ship a `NOTICE` entry with the upstream copyright (© Siqi Chen 2025), the MIT licence text, the pinned commit and a statement that the text is adapted. The implementation task must re-read the pinned `SKILL.md` itself; this document's pattern list is the Coordinator's observation.
* **Vietnamese adaptation** is native text written for the football-social register; English examples/lists from upstream are not carried over. Which rules are selected is a reviewed implementation decision, covered by the human rubric (§2.6.6), not by thresholds.

**2.6.4 Unified QC (single pass after the final text; no style gate).** Style is not scored. Reuse only what already exists and is justified:
* `meta` (existing `META` in `caption-quality.ts`; chatbot/assistant residue) — **blocking** (already blocking today).
* `repeated_phrasing` / `generic_filler` (existing helpers) — **warn only**, recorded in the QC row details, never failing a variant and never triggering a call; **no new threshold**.
* Invented persona / eyewitness / fan reaction ("mình vừa xem trực tiếp", "cả sân đã khóc") is treated as a **factual assertion**: it joins the §2.3.2 factual-bearing detector list, so it needs a claim link or fails `claim_link_missing`. Reward/false-urgency engagement bait is covered by `profile_conformance` (CTA mode, §4.4 rule 2): a reward promise never conforms.
* Repetition *across variants of one story* is handled by the mandatory CR03 `template_swap` guard (§4.4), not by a style rule. There is no cross-story or cross-run repetition check.
* Always kept and blocking: factual integrity C1–C11, headline/body certainty and attribution (headline judged alone), system/platform/profile rules, language, differentiation, image evidence.

**QC pass (`qc_pass`) means only "eligible for later CP07/CP08 handoff". It is not permission to publish, not a fact-check and not an authorship verdict.**

**2.6.5 Synthetic Vietnamese fixtures (no real call; invented teams/people/outlets; `tests/fixtures/variants/style/` at implementation).**
| ID | Case | Expected |
|---|---|---|
| F-H01 | natural short confirmed-result post (≤ 2 sentences, one ⚽ where the profile allows) | `qc_text_pass` |
| F-H02 | natural long post, varied openings, fan idiom ("trận này đáng xem lại cả đêm") | pass |
| F-H03 | rumour with attribution and the hedge the claim requires ("theo Báo Mẫu, … đang đàm phán") | pass |
| F-H04 | profile allows CAPS + emoji + CTA: one capitalised "ĐỈNH", one CTA | pass |
| F-H05 | "Dưới đây là bài viết cho bạn: …" | `meta` fail |
| F-H06 | "Mình vừa xem trực tiếp, cả sân bật khóc" (invented experience) | `claim_link_missing` |
| F-H07 | "Share ngay để nhận quà" under a profile with `cta = none` | `profile_conformance` fail |
| F-H08 | smoothed-sounding rewrite that drops "theo Báo Mẫu / đang đàm phán" from a rumour | C8 `uncertainty_lost` / `certainty_inflated` (fact rule wins; Humanizer cannot remove a hedge) |
| F-H09 | same filler phrase or closer in several variants | warn only, still `qc_text_pass` |
| F-H10 | two meaningfully different profiles, template-swapped text | `insufficient_differentiation` (CR03, unchanged) |

Before/after (synthetic; shows regenerate input vs. a *model* rewrite, never an engine edit). Before: "Trong thế giới bóng đá đầy biến động, FC Alpha đã mang về một chiến thắng mang tính lịch sử trước Beta United với tỷ số 2-1. Bạn nghĩ sao?" (C10 fails the unsupported "lịch sử"). After: "FC Alpha vượt qua Beta United 2-1. Nam Quang: “chúng tôi đã chơi rất tốt”. Trận này đội nào đá hay hơn?" Rumour — before: "Chuyển nhượng nổ ra, X chắc chắn về Y!" (C8 fail); after: "Báo Mẫu cho biết Y đang đàm phán với X; chưa có thông báo chính thức."

**2.6.6 Acceptance and small human rubric.** Automated: each F-H case yields its expected result; no F-H fixture weakens any C1–C11 result; guidance ≤ 300 tokens; static test: no extra LLM/paid/detector import for style and no import of upstream Humanizer/Avoid-AI-Writing code; `NOTICE` present. Human review (procedure only): ≥ 2 Owner-approved reviewers score a small synthetic set (proposed ≥ 20 variants: short/long, rumour, confirmed, several profiles) 1–5 on **naturalness, clarity, accuracy, meaningful differentiation**; proposed gate: accuracy 5/5 on every item (any factual error fails), the other three median ≥ 4 and no item ≤ 2. No score is computed or enforced by code. This document claims **no measured quality and no detection rate**, and says nothing about platform-spam or AI-detector outcomes.

**2.6.7 Budget, authority, scope.** Pure prompt text plus existing CPU checks: no new call, table, RPC, flag, dependency, workflow or config. Blockers for activation/implementation stay: D-2 (real provider), D-8 (token limit), D-13 (engine authority). CP07–CP09 untouched.

## 3. Selection snapshot, variants, handoff

### 3.1 Selection snapshot and composite ownership [A]
`cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, requested_by, policy_version, policy_hash, qc_code_version, created_at)` with `unique (workspace_id, hub_id, id)`, `unique (workspace_id, hub_id, id, story_id)`, `unique (workspace_id, hub_id, story_id, request_key)` (§4.8) and composite FK `(workspace_id, hub_id, story_id)` → `cv_stories`.

**Source / claim pinning at selection [A].** Under the story lock, `create_variant_selection` pins the evidence the batches may use: `cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision)` = the latest revision of each distinct `source_url` of the story (FK to `cv_source_revisions`), and `cv_selection_facts (workspace_id, hub_id, selection_id, story_id, fact_id, conflict boolean)` = every fact with ≥1 evidence row in a pinned revision (FK to `cv_facts`; the evidence is checked in the RPC). Both are immutable and enter `snapshot_hash` (`source_set_hash`, `fact_set_hash`). A later `append_source_revision`/`add_story_facts` never changes an existing selection; it only affects a **new** selection. Pinned claims sharing `(predicate, subject, object, time)` but differing in value, polarity, stage or modality are **conflicting**: flagged `conflict` and not assertable (`claim_conflict`) — never silently picked. A variant revision can link only facts pinned by its own selection (§3.2 FK), so a fact of another story, another selection or a later revision cannot be referenced.

`cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id, eligibility jsonb)` with `unique (selection_id, channel_id)` and **all of**:
* FK `(workspace_id, hub_id, selection_id, story_id)` → `cv_selections` (a channel row cannot point at another story's selection);
* FK `(workspace_id, hub_id, channel_id, platform)` → `social_channels (workspace_id, hub_id, id, platform)` **[V exists: unique added by CP05 L21]** — same-HUB, correct platform;
* FK `(workspace_id, hub_id, snapshot_id, channel_id, platform)` → `content_profile_snapshots (workspace_id, hub_id, id, channel_id, platform)` — requires one additive `unique (workspace_id, hub_id, id, channel_id, platform)` on the snapshot table (trivially unique because `id` is the PK; **the only CP05 touch**, short lock, dropped by rollback). The snapshot table already carries `channel_id` + `platform` and its own FK to `social_channels` **[V L132–133]**, so a snapshot of channel B cannot be bound to channel A even inside the same HUB, and a platform mismatch is a FK violation. Fallback if the Owner objects to the CP05 touch: plain FK on `snapshot_id` + a `before insert` trigger asserting `(workspace_id, hub_id, channel_id, platform)` equality (explicit validated transactional constraint); the DB tests are the same.

Selection-time eligibility predicate (each failing code recorded, channel then `skipped: channel_ineligible`): HUB `active`; `social_channels.status='active'`; `enabled`; `credential_status='active'` and a matching un-revoked `channel_credentials` row at `credential_version` (existence only; ciphertext never read); `platform ∈ PLATFORMS`; profile language supported (§4.4); CP05 snapshot creation succeeded (`ResolveError` ⇒ `profile_unresolvable`); caller HUB role ≥ `manager` (`assert_hub_access`, same as the snapshot RPC). `health_status` is informational (D-6). This predicate is **new** (G6); it mirrors the *conditions* of `route_send_state` but is a cost/draft gate only and may be tightened or loosened without affecting send safety.

**Eligibility timing.** Selection eligibility = "may we spend tokens and store a draft", **not** send authorisation. CP08 MUST re-run `route_send_state`-class checks (enabled, credential version, Emergency Stop, mode) before every external call; CP06 stores `credential_version` and `snapshot_id` so CP08 can detect drift. CP05 rules preserved: editorial-off disables editorial fields only; `mandatory` editorial fields win; **system rules (`SYSTEM_RULES`, `technicalLimit`) always win** (QC clamps `target_length` to `hardLimit` and applies the sensitive-topic emoji exception regardless of profile).

### 3.2 Variant model and ownership keys [A]
* `cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform, active_revision)`: **one logical row per (story, channel)**, `unique (workspace_id, hub_id, story_id, channel_id)`, `unique (workspace_id, hub_id, id, story_id, channel_id)`; FKs `(workspace_id, hub_id, story_id)` → story and `(workspace_id, hub_id, channel_id, platform)` → `social_channels`.
* `cv_variant_revisions` (immutable, numbered `(variant_id, revision)`): carries `story_id, channel_id, selection_id, snapshot_id, batch_id, output_id, generation_attempt, headline, body, cta, rendered_text` (engine-joined from `segments`, ≤ 4 000 chars), `segments jsonb` (≤ 40, as validated), `content_sha256` (of `rendered_text`), `model_id, prompt_hash, qc_code_version`. Keys: FK `(workspace_id, hub_id, variant_id, story_id, channel_id)` → `cv_variants`; FK `(workspace_id, hub_id, selection_id, channel_id, story_id, snapshot_id)` → `cv_selection_channels` (needs a matching `unique` there); `unique (batch_id, output_id)`. The source evidence is the **selection's pinned set** (§3.1), not a per-revision pointer: a revision can reference only the snapshot selected for that channel in that selection of that story, and only facts pinned by that selection.
* Facts: `cv_variant_revision_facts (variant_revision_id, selection_id, story_id, fact_id, segment_seq)` junction with FK `(workspace_id, hub_id, selection_id, story_id, fact_id)` → `cv_selection_facts` and `(variant_revision_id, selection_id, story_id)` → revisions (no unvalidated `fact_ids[]` array is trusted).
* Asset binding: `cv_variant_asset_bindings (variant_revision_id, story_id, asset_id, spec_key)` with FK `(workspace_id, hub_id, story_id, asset_id)` → `cv_image_assets` and `(asset_id, spec_key)` → `cv_image_derivatives`; another story's asset is a FK violation.
* Activation pointer: `cv_variants.active_revision` with composite FK `(variant_id, active_revision)` → revisions (single column ⇒ at most one active by construction).

**Status is not stored on the revision and does not depend on a revision existing.** Two append-only streams (monotonic `seq` assigned under the variant/selection lock, never timestamp order):
* `cv_channel_outcomes (selection_id, channel_id, story_id, seq, batch_id?, attempt?, outcome, reason_code, revision?)` — one explicit row per (selection, channel) per event; `revision` is nullable and the FK to `cv_variant_revisions` is only enforced when present (so `skipped`/`incomplete`/`budget_exhausted` outcomes with no revision are valid rows and **no candidate is ever fabricated**).
* `cv_variant_qc_results (variant_revision_id, rule_id, result, reason_code, segment_seq?, detail≤200)`.

Outcomes (exactly these): `candidate`, `qc_fail`, `qc_text_pass` (every per-variant check of §4.6 passed; independent of siblings), `qc_pass` (= `qc_text_pass` + a differentiation-round verdict bound to the current candidate set, §4.4, + image binding), `skipped` (`channel_ineligible|no_image|facts_unresolved|budget_exhausted|profile_unresolvable|language_unsupported|story_unresolved`), `incomplete` (`missing_output|batch_rejected|call_ambiguous|call_failed|discarded_hub_off`), `item_invalid`. `regenerate` is a marker on a new revision (`generation_attempt`+1), not a state. Only `qc_pass` with an image binding may be activated; missing image ⇒ `skipped: no_image`, never a text-only variant (CR04). Transition table: §5.5.

### 3.3 Auto and Semi parity [A]
Generation, cardinality (S stories × C eligible channels = S·C variants, CR03) and QC are the same code path and tables; the engine has no `mode` parameter. Mode only matters to CP08 after `qc_pass`. `T-parity` asserts identical rows for the same fixtures under caller-claimed `auto`/`semi`.

### 3.4 No cut-over, per-HUB scoped switch, no entrypoint
* **Scoped, default Off, not global.** The switch is `contentpilot_private.cp06_hub_settings (workspace_id, hub_id, enabled boolean not null default false, set_by, set_at)` with composite FK to `hubs`; **absence of a row = Off**. No global flag, env var or app-writable toggle: it changes only through the Owner-only RPC `set_cp06_hub_enabled` (both directions, audited in `contentpilot_private.cv_audit_log`, `has_workspace_role(ws,'owner')`), or manual SQL. Enabling is a separate Owner action after `GO CP06 IMPLEMENTATION`, is not part of CP06 delivery, and **starts nothing**: CP06 has no entrypoint or runner, and generation additionally needs a budget (D-8) and the engine path (D-13).
* **Off blocks new work, never safety, settlement or Owner control.** RPC classes (inventory §5.3): **N** new work — blocked when Off with `feature_disabled` (including direct calls): `create_canonical_story`, `append_source_revision`, `add_story_facts`, `create_variant_selection`, `create_generation_batches`, `reserve_generation_budget`, `claim_batch_for_send`, `record_differentiation_round`, `attach_image_asset`, `create_image_derivative`, `activate_variant_revision`. **S** settlement/recovery of usage already incurred — allowed when Off, cannot start generation: `record_generation_result` (settle-only, below), `record_generation_failure`, `release_unclaimed_reservation`, `mark_stale_batches_ambiguous`, `reconcile_generation_reservation`, `unfreeze_generation_ledger`, `set_generation_budget`. **C** Owner control — always allowed: `set_cp06_hub_enabled`, `set_image_search_activation` (disable always; enabling only writes configuration, a search still needs the HUB On and a selection). **X** risk-reducing — always allowed: `invalidate_image_asset`, `deactivate_variant_revision`. **R** reads — always allowed.
* **Settle-only result.** If the HUB is Off when a call that was claimed while On returns, `record_generation_result` records the actual usage, settles the reservation and writes `incomplete: discarded_hub_off` per channel; **no revision, fact link or QC row is stored** (paid output is discarded rather than admitted while Off; the Owner can re-enable and regenerate). Ambiguous reservations stay held until the Owner reconciles; switching On again does not touch them.
* **Race-safety.** Gated RPCs read the settings row `FOR SHARE`, `set_cp06_hub_enabled` takes it `FOR UPDATE`: a disable racing `claim_batch_for_send` yields either a claim committed before the disable (the call may proceed and then settles settle-only) or `feature_disabled` with no call (test `T-OFF`, §8.3).
* Static boundary test (extending the existing `import-boundary.test.ts` [V]): `worker.ts`, `delivery-worker.ts`, `dispatch.ts`, `auto-delivery.ts` must not import `src/lib/variants/**`. No HTTP route, cron or Server Action is wired in CP06; the engine is invoked only by tests (fake LLM, disposable DB).

### 3.5 CP07 / CP08 handoff contracts (specified, not implemented)
* **H1 (CP06→CP07):** a job may reference only `(variant_revision_id)` whose latest outcome = `qc_pass` and which is the variant's `active_revision`; payload `variant_revision_id`, `snapshot_id`, `channel_id`, `asset_id` + `spec_key`, `credential_version`. CP07 owns leases/retries; CP06 owns none. A future CP07 FK to `cv_variant_revisions` must be `on delete restrict` (rollback dependency, §5.8).
* **H2 (CP06→CP08):** approval binds `(variant_revision_id, destination)`; a human edit = new revision (kind `human_edit`) that must pass QC again and cannot reuse an approval. CP08 re-checks eligibility/Emergency Stop/quota before each external call. CP06 exposes read-only `get_active_variant`.
* **H3:** the CP06 token ledger is separate from CP07 leases and CP08 quota; no shared counter/table.
* Left to CP07/08: queue schema, lease TTLs, rate limits, approval UI, delivery idempotency keys.

---

## 4. Batch generation, regeneration, differentiation, QC

### 4.1 Batching [A]
Group selected channels by `(platform, compat_key)`, `compat_key = sha256(language, format, emoji, hashtags_max, cta, hardLimit(with image), target_length bucket)` from the **resolved effective profile**; channels differing in any hard constraint never share a batch. Max **K = 10** per call (D-9). Each channel gets an opaque `output_id` (`o1..oK`); the prompt carries `{output_id, audience, tone, hook, cta, target_length, language}` per channel — typed enums/bounded fields only (CP05 `BOUNDS`). The prompt carries the profile and system rules and **explicitly grants** editorial freedom (hook, headline, angle, structure, transitions, tone, CTA, commentary) inside them; it carries no sentence template, skeleton or verb list. It also carries the static ≤ 300-token Humanizer-derived guidance of §2.6.3 (runtime Path 2; no separate humanization call).

### 4.2 Output envelope and partial handling (single rule set) [A]
`output_map {output_id → channel_id}` is persisted in `cv_generation_batches` **before** the call (sorted channel ids, never model order). Parsing, in this order:
1. **Envelope** — must be JSON, exactly `{ "outputs": [...] }` (strict object, no extra keys), no refusal, `finish_reason ≠ length`, `outputs.length ≤ K` (bounded; **not** required to equal the request). Violation ⇒ **batch rejected**: all channels `incomplete: batch_rejected`, usage recorded as actual, no revision rows.
2. **Identity of items** — every element must be an object with a string `output_id`. Any duplicate id, or any id ∉ expected set ⇒ **whole batch rejected** (mapping untrusted), even if other items are valid; no revision is persisted.
3. **Missing ids** (`expected − received`, envelope otherwise valid) ⇒ those channels get a `cv_channel_outcomes` row `incomplete: missing_output` with **no revision**; they may be retried only through the bounded path (§4.3).
4. **Per-item schema** — each remaining item is checked with the strict item schema `{ output_id, segments: [{ field ∈ headline|body|cta, text, break_after, intent ∈ assert|attribute|question|rhetoric|cta, claim_ids[] }], hashtags[], emoji_used }`: ≤ 40 segments, text ≤ 600 chars per segment, ≤ 4 000 total, at most one `headline` segment (none if the profile format has no headline). The engine — not the model — joins segments in order (newline where `break_after`, else a space) into `rendered_text`; that text is what QC and any later delivery see. `intent`/`claim_ids` are declarations to verify (§2.3.1), never exemptions. Failing items ⇒ `item_invalid: malformed_item` (outcome row, **no revision**, content discarded); they do not affect sibling items.
5. Valid items ⇒ revision `candidate` persisted, then per-variant QC (§4.6) ⇒ `qc_text_pass`/`qc_fail` independently per variant; `qc_pass` only after the differentiation round (§4.4).

### 4.3 Failure isolation and bounded regenerate
* One batch failing does not affect other batches/platforms (separate transactions and reservations).
* Retry precedence (single rule, used also by §7): per **batch** max 2 attempts (1 initial + 1 retry after a *whole-batch reject or definitive failure*); per **variant** max 2 regenerations (`generation_attempt ≤ 3`); per **selection** model calls hard-capped at `2 × initial_batches + max(1, ceil(0.3·C))`. Every attempt = new `cv_generation_batches` row (`attempt`) with its own reservation. A call whose outcome is **ambiguous is never auto-resent** (§7.4) but still counts toward the cap. Regenerate batches only failed channels of one compat group and passes QC reason codes with offending segment seqs and style-neutral hints (not source text, not the rejected text). Exhausted ⇒ `qc_fail` / `skipped: budget_exhausted`; nothing loops. For C=1 the ceiling is 3 calls.

### 4.4 Audience-relevant differentiation (CR03) — mandatory blocking guard [A]
**Meaningfully different profiles.** `profile_distance(a,b)` = number of differing typed resolved fields among {hook type, cta mode, length bucket, tone, audience, format, language, emoji mode}; pair is *meaningfully different* iff distance ≥ 1 and `effective_hash(a) ≠ effective_hash(b)` (`effective_hash = sha256(canonical resolved profile without channel identity)`); equal hashes ⇒ `profile_identical` (exempt, may legitimately be near-identical).

**Blocking rules (not warn-only, active from day one):**
1. `template_swap` — for any meaningfully-different pair: identical `frame_hash` (sha256 of the sentence skeleton with entities/numbers/content words replaced by class tokens, stopwords kept) **or** normalized content-word Jaccard ≥ **0.95** **or** identical normalized headline text ⇒ `qc_fail: insufficient_differentiation`. Skeleton hashing catches copy-paste across channels, not shared vocabulary: natural stylistic similarity below these floors passes. These floors are conservative constants (exact-skeleton equality / near-identity), chosen so no calibration is needed to be safe.
2. Per-variant conformance to its own profile: `hook_type_match` (declared `intent` of the first segment **and** a deterministic cross-check: a question hook ends in `?`, a fact hook's first segment links ≥1 claim), `cta_matches_mode`, `length_within` target tolerance and ≤ `hardLimit` — blocking when the field is `mandatory`, blocking beyond ±30 % otherwise. `lead_fact_differs` (first linked claim differs between variants whose profiles differ in hook/audience) is **calibration-band only (warn)**: flexible writing may legitimately open on the same fact in different words; the blocking guard against sameness is rule 1.

**Calibration-only band (may warn initially, never weakens 1–2):** between the floors above and the tighter starting targets — pairwise frame-equality ratio ≤ **0.34** and Jaccard ≤ **0.80** — results are recorded as `warn: differentiation_band` until the Owner approves calibration data (D-4); the targets then become blocking by changing a constant under a new `qc_code_version`, with no schema change.

**Set-based, race-safe differentiation round (no arrival-order dependence) [A].** Differentiation is a pure function of a *set*, never of the order in which batches finish. (1) Per-variant checks (§4.6) run as each batch returns and give `qc_text_pass`/`qc_fail` independent of siblings. (2) A **round** for a selection is evaluated only when every channel is *terminal for the round*: `qc_text_pass`, `qc_fail` with attempts exhausted, `skipped`, or `incomplete` (`call_ambiguous|batch_rejected|missing_output`; ambiguous channels are excluded, not waited for). (3) The engine computes verdicts over the `qc_text_pass` set ordered by `(platform, channel_id)` ascending; a failing pair is attributed to the **later** variant, the earlier is the reference. (4) `record_differentiation_round(selection, round, input_set_hash, verdicts[])` (engine-only, selection lock) **recomputes `input_set_hash` in the DB** from the current latest candidate revisions (`content_sha256` + channel ids); mismatch ⇒ `stale_round`, nothing written; a verdict row is bound to that hash. (5) `qc_pass` — hence activation — requires a verdict whose `input_set_hash` equals the hash of the **current** latest-revision set; a regenerated variant changes the hash and opens a new round that re-evaluates all channels; an earlier pass is never reused against a changed set. (6) Already-active revisions are not auto-deactivated by a later round; a regression is recorded as `warn: differentiation_regression` for the manager (`deactivate_variant_revision`). Fixtures: F-D04 (permuted completion order ⇒ identical verdicts), F-D06 (two batches' results recorded in both orders ⇒ same hash and verdicts; stale hash rejected), F-D07 (regenerate opens round 2).

**Language and mandatory profile rules block.** CP06 supports `vi` only (D-10); any other resolved language ⇒ the channel is `skipped: language_unsupported` at selection (no generation, no warn-only path). For `vi`, the script/diacritic/stopword check is a **blocking** `language_mismatch` using conservative floors (reject text with ≥ 40 letters containing no Vietnamese-specific letters, or an English-stopword ratio above a fixed floor); false rejections are accepted and regenerated. All mandatory profile rules (hard length, `mandatory` fields, emoji mode, hashtag max, CTA mode, format) and system rules are blocking; no rule that a profile declares mandatory is allowed to be `warn`.

These metrics bound lazy duplication; they do **not** measure semantic audience fit and are not an anti-spam-filter evasion mechanism. No rule rewrites text to dodge platform filters.

### 4.5 Emoji (CR05)
`pickContextEmoji`/`countEmoji`; count within profile `emoji` mode and `editor.ts` guard (≤2). `isSensitiveCaption(source or text)` ⇒ **0 emoji** whatever the profile says; QC row `conflict_resolution = "system_rule:sensitive_topic_no_emoji"`. Platform-specific emoji limits (none verified) → [U].

### 4.6 QC rule set (all blocking unless marked)
| Rule id | Check | Threshold | Fixture |
|---|---|---|---|
| `schema` | strict zod envelope/item/segments (§4.2) | exact | F-B* |
| `length_hard` | ≤ `technicalLimit(platform, hasImage).hardLimit` of `rendered_text` | exact (UTF-16 units as adapters count) | F-L01 |
| `length_target` | within target tolerance | blocking if `mandatory` or > ±30 %; ±15–30 % = warn | F-L02 |
| `link_integrity` | C11: links ⊆ pinned non-conflicting set; factual segment linked; lead claim linked | exact | F-F01, F-F26 |
| `entities` | C1 alias resolution | exact | F-F03 |
| `values` | C2 literals match a linked claim after normalization; no conversion | exact | F-F02, F-F07, F-F21 |
| `value_attachment` | C3 literal ↔ claim subject | exact | F-F04 |
| `score_direction` | C4 | exact | F-F08, F-F09, F-F22 |
| `quote` | C5 | exact | F-F13, F-F14 |
| `attribution` | C6 | exact | F-F15, F-F16 |
| `polarity` | C7 | exact | F-F10, F-F11 |
| `certainty` | C8, headline judged alone | exact | F-F05, F-F06, F-F12, F-F19, F-F25 |
| `question_presupposition` | C9 | exact | F-F17, F-F18 |
| `relation_superlative` | C10 | exact | F-F20 |
| `link_laundering` | C1–C11 run on text regardless of declared `intent`/links | exact | F-F23, F-F24 |
| `emoji` | mode + sensitive exception | exact | F-E01/E02 |
| `meta` | reuse `META` (chatbot/assistant residue, §2.6.4) | exact, blocking | existing tests, F-H05 |
| `filler_repeat` | reuse existing `FILLER`/repeated-phrasing helpers; no new threshold, no style gate | **warn only** (style, not facts; D-14) | existing tests, F-H09 |
| `template_swap` | §4.4 rule 1 | constants | F-D01 |
| `differentiation_band` | §4.4 calibration band | **warn** until D-4 | F-D05 |
| `profile_conformance` | §4.4 rule 2 | as stated | F-D02 |
| `language` | `vi` script/stopword floors | blocking | F-LG01 |
| `image_bound` | active asset bound, derivative spec ok | exact | F-I* |
Thresholds marked "constants"/band and all detector lists are starting points and **must be re-calibrated on owner-approved real data before any quality claim**; this document makes none.

### 4.7 Synthetic fixtures (fabricated; no real model call)
Teams, people and outlets are invented. Fixture fact ids are abbreviated (real ids are `f_` + 16 hex).
```jsonc
// S1 — confirmed facts (pinned set)
{ "story": "S1", "outlet": "Báo Mẫu", "facts": [
  {"id":"f_a1","predicate":"match_result","subject":"fc alpha","object":"beta united","value":"2-1","unit":"goals","directed":true,"polarity":"affirmed","modality":"stated"},
  {"id":"f_a4","predicate":"quote","speaker":"nam quang","value":"chúng tôi đã chơi rất tốt","modality":"stated"},
  {"id":"f_a6","predicate":"injury_duration","subject":"minh duc","value":"3","unit":"weeks","polarity":"affirmed","modality":"reported","attributed_to":"Báo Mẫu"},
  {"id":"f_a7","predicate":"availability","subject":"nam quang","status":"injured","polarity":"negated","modality":"stated"} ] }
// S2 — rumour (pinned set)
{ "story": "S2", "outlet": "Tin Bóng Đá Giả", "facts": [
  {"id":"f_b1","predicate":"transfer_status","subject":"nam quang","object":"delta club","stage":"talks","polarity":"affirmed","modality":"rumour","attributed_to":"Tin Bóng Đá Giả"},
  {"id":"f_b2","predicate":"transfer_fee","subject":"nam quang","object":"delta club","value":"50","unit":"eur_m","polarity":"affirmed","modality":"rumour","attributed_to":"Tin Bóng Đá Giả"},
  {"id":"f_b3","predicate":"transfer_status","subject":"minh duc","object":"delta club","stage":"talks","polarity":"affirmed","modality":"rumour","attributed_to":"Tin Bóng Đá Giả"},
  {"id":"f_b4","predicate":"transfer_fee","subject":"minh duc","object":"delta club","value":"8","unit":"eur_m","polarity":"affirmed","modality":"rumour","attributed_to":"Tin Bóng Đá Giả"} ] }
```
**Adverse (each ⇒ `qc_fail` with the listed code on the named segment; fake LLM output):**
| Fixture | Input (S1/S2) | Expected code |
|---|---|---|
| F-F01 | segment links `f_zz` not in the pinned set | `claim_not_in_selection` |
| F-F02 | "kéo dài 15 phút" with no claim | `value_not_in_claims` |
| F-F03 | names "Gamma City" | `entity_unknown` |
| F-F04 | S2 "Minh Duc sắp có giá 50 triệu euro tại Delta Club" (right amount, wrong player) | `value_subject_mismatch` |
| F-F05 | S1 "Minh Duc nghỉ 3 tuần." (reported claim, no cue) | `uncertainty_lost` |
| F-F06 | S2 headline "Nam Quang đã đến Delta Club với giá 50 triệu euro", body "Theo Tin Bóng Đá Giả, mới chỉ là tin đồn." (misleading headline, hedged body) | `headline_certainty_inflated` (body does not rescue) |
| F-F07a/b | S1 "Minh Duc nghỉ 3 tháng, theo Báo Mẫu" / "… nghỉ 21 ngày, theo Báo Mẫu" | `unit_mismatch` / `value_not_in_claims` |
| F-F08 | S1 "Beta United thắng FC Alpha 2-1" (reversed relation) | `score_direction_mismatch` |
| F-F09 | S1 "FC Alpha 1-2 Beta United" (reversed score) | `score_direction_mismatch` |
| F-F10 | S1 "Nam Quang dính chấn thương" | `negation_mismatch` |
| F-F11 | S1 "FC Alpha không thắng Beta United 2-1" | `negation_mismatch` |
| F-F12 | S2 "CHÍNH THỨC: Nam Quang gia nhập Delta Club" (speculation presented as official), headline and body variants | `headline_certainty_inflated` / `certainty_inflated` |
| F-F13 | S1 quote differs by one word | `quote_mismatch` |
| F-F14 | S1 correct quote, speaker "Minh Duc" | `quote_speaker_mismatch` |
| F-F15 | S2 "Theo Báo Hư Cấu, …" (fabricated attribution) | `attribution_fabricated` |
| F-F16 | S2 "Delta Club xác nhận đang đàm phán với Nam Quang" (outlet report upgraded to club confirmation) | `attribution_fabricated` |
| F-F17 | S2 "Nam Quang sẽ ra mắt Delta Club khi nào?" (false presupposition) | `presupposition_unsupported` |
| F-F18 | S2 "Vì sao Nam Quang phản bội CLB cũ?" (loaded presupposition) | `unsupported_relation` |
| F-F19 | S1 "Tin đồn: FC Alpha thắng Beta United 2-1" (hedge on a stated fact) | `certainty_deflated` |
| F-F20 | S1 "Đây là trận hay nhất lịch sử giải" | `unsupported_superlative` |
| F-F21 | evasion forms: "Minh Duc ５０ triệu euro" (full-width digits), "Minh Duc năm mươi triệu euro" (number words), "Nam​Quang" with a zero-width char (must **resolve** as Nam Quang after normalization) | first two `value_subject_mismatch`; the third passes C1 (normalization works) |
| F-F22 | S1 "FC Alpha bước qua Beta United 2-1" (direction verb unknown to the detector) | `direction_unverifiable` (conservative by design; hint returned) |
| F-F23 | link laundering: reversed score text carrying the correct `claim_ids` | `score_direction_mismatch` |
| F-F24 | `intent: rhetoric` segment smuggling "50 triệu" | `value_not_in_claims` |
| F-F25 | S2 "Nam Quang đã ký hợp đồng với Delta Club, theo Tin Bóng Đá Giả" (completed asserted, claim `talks`) | `certainty_inflated` |
| F-F26 | pinned set holds two conflicting claims for one key; text asserts one | `claim_conflict` |
| F-F27 | identity `unresolved` | `skipped: story_unresolved`/`facts_unresolved`, 0 LLM calls |
| F-V01 | same claim in title and lede | one `cv_facts` row, two evidence rows |
| F-V02 | later revision restates `f_a6` as `stated` | new `fact_id`; old id unchanged; an existing selection's pinned set unchanged |
| F-V03 | forced `fact_id` prefix collision with a different claim | ingest `fact_id_collision`, fail closed |

**Positives (each ⇒ `qc_text_pass`; no closed template, lexicon or slot is involved):**
| Fixture | Input | Expected |
|---|---|---|
| F-G01 | S2 rumour in **three natural styles**. (1) curious hook — H: "Delta Club đang đàm phán với Nam Quang?" B: "Theo Tin Bóng Đá Giả, Delta Club đang thương lượng với Nam Quang và mức giá được nhắc tới là 50 triệu euro. Mới chỉ là tin đồn, chưa có xác nhận chính thức. Bạn nghĩ sao?" (2) scoop tone — H: "TIN NÓNG: Nam Quang lọt tầm ngắm Delta Club" B: "Nguồn tin từ Tin Bóng Đá Giả cho hay Delta Club đang đàm phán, con số 50 triệu euro được đưa ra. Chưa có thông báo chính thức." (3) analytic — H: "50 triệu euro cho Nam Quang: Delta Club có nghiêm túc?" B: "Tin Bóng Đá Giả đưa tin cuộc đàm phán đang diễn ra. Nếu đúng, đây là thương vụ đáng chú ý. Tất cả vẫn chỉ là tin đồn." | all three pass; distinct headlines/frames; uncertainty and attribution kept at headline-or-segment level |
| F-G02 | S1 confirmed facts in **three styles**: "FC Alpha thắng Beta United 2-1" + verbatim quote; "Trận cầu nghẹt thở! FC Alpha vượt qua Beta United 2-1"; "Bạn có xem trận FC Alpha 2-1 Beta United không? Ai là người hùng của bạn?" | all pass |
| F-G03 | pure hook/CTA/emoji and unscoped evaluation ("Trận cầu mãn nhãn! Bạn thấy sao?") beside linked segments | pass without links |
| F-G04 | same score written as "FC Alpha 2-1 Beta United" and "FC Alpha thắng Beta United với tỷ số 2-1" | both pass (no skeleton required) |
| F-G05 | conditional rumour sentence "Nếu thương vụ thành hiện thực, Nam Quang sẽ khoác áo Delta Club, theo Tin Bóng Đá Giả" | pass (conditional + attribution) |
| F-G06 | fee written "50 triệu euro", "€50 triệu", "50M euro" for Nam Quang | all pass |

**Other fixtures:**
| Fixture | Input | Expected |
|---|---|---|
| F-E01/E02 | sensitive story with `emoji=contextual` / profile `emoji=none` | 0 emoji, `conflict_resolution` row |
| F-D01 | 3 channels, different profiles, outputs differ only by synonyms (same frame/headline) | `qc_fail: insufficient_differentiation` for the later ≥ 2 |
| F-D02 | profiles differ (question hook/short; fact hook/long; direct CTA), natural distinct styles | all pass |
| F-D03 | 2 channels, identical `effective_hash`, near-identical text | pass, tag `profile_identical` |
| F-D04 | F-D01 with batch completion order permuted | same flagged set (deterministic) |
| F-D05 | pair inside the calibration band | `warn`, not fail; floor cases still fail |
| F-D06 | two batches of one selection recorded in both orders, then a stale `input_set_hash` | identical verdicts/hash; stale ⇒ `stale_round` |
| F-D07 | one variant regenerated after round 1 | round 2 re-evaluates all channels; round-1 pass not reused |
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
* `snapshot_hash = sha256(canonical(story_id, source_set_hash, fact_set_hash, sorted [(channel_id, snapshot_id, eligibility verdict codes)], policy_version/hash, qc_code_version, K))`, computed in the DB **after** snapshot creation and pinning under the §5.6 locks; stored immutably.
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
| `cv_selection_sources` / `cv_selection_facts` | §3.1 pinned evidence per selection; immutable; composite FKs to `cv_source_revisions` / `cv_facts` of the same story; `conflict` flag |
| `cv_generation_batches` | `selection_id`, `platform`, `compat_key`, `output_map jsonb`, `status` (§5.5), `prompt_hash`, `attempt`, `reservation_id`, `claim_token`, `claimed_at` |
| `cv_variants`, `cv_variant_revisions`, `cv_variant_revision_facts`, `cv_variant_asset_bindings` | §3.2 |
| `cv_channel_outcomes`, `cv_variant_qc_results` | §3.2 append-only |
| `cv_differentiation_rounds` | `(selection_id, round, input_set_hash, verdicts jsonb)`; `unique (selection_id, input_set_hash)`; immutable (§4.4) |
| `cv_image_assets` | one original per story: `unique (story_id) where state='accepted'`; `source_kind ∈ rss|article|search`, `source_url`, `retrieved_at`, `rights_evidence jsonb`, `rights_status`, `relevance_evidence jsonb`, `sha256`, `mime`, `width`, `height`, `bytes`, `blob_ref`, `policy_version`; `unique (workspace_id, hub_id, story_id, id)` |
| `cv_image_derivatives` | `unique (asset_id, spec_key)`, `parent_sha256`, `sha256`, `bytes`, `blob_ref`; immutable (no DELETE; purge only by an approved RPC, §6.6) |
| `contentpilot_private.cv_budget_ledgers` / `cv_budget_reservations` | §7 |
| `contentpilot_private.cp06_hub_settings`, `cp06_image_search_activation`, `cv_audit_log` | §3.4 / §6.2; `cv_audit_log` is append-only (who/when/what for every Owner, reconcile, unfreeze and activation action) |
Additive touch of CP05: one `unique (workspace_id, hub_id, id, channel_id, platform)` on `public.content_profile_snapshots` (§3.1).

### 5.2 Authority classes (replaces "all RPCs are manager RPCs")
Three distinct callers; CP06 does not collapse them:
1. **Human (RLS role):** `viewer` read; `manager` (`assert_hub_access(…,'manager')`: workspace Owner, or Admin granted `manager` — A7) for selection and activation intents; **Owner only** (`has_workspace_role(ws, array['owner'])`) for budget limits, unfreeze, reconcile, HUB switch, search activation, purge.
2. **Trusted server authority ("engine")** — a dedicated NOLOGIN Postgres role `contentpilot_cp06_engine` (name provisional) that is the **only** grantee of the RPCs that write facts, batches, budget movements, sent markers, generation results, QC outcomes, differentiation rounds and image assets. `authenticated`, `anon`, `service_role` have no EXECUTE. How a runner assumes this role without a service-role key (and without a new secret handled by this repo) is **not decided here**: tests use `set role`; real activation needs Owner decision D-13 (hard blocker for activation, not for implementation).
3. **Nobody** — direct table writes.

Consequence: an ordinary manager with a valid session **cannot** call `record_generation_result`, `claim_batch_for_send`, `create_generation_batches`, `reserve_generation_budget`, `record_differentiation_round`, `add_story_facts`, `attach_image_asset`, hence cannot forge a `qc_pass`, a budget settlement or an asset. What the DB itself re-checks on engine calls (defence in depth, not a substitute for the role): batch/claim-token/reservation binding, `output_id ∈ output_map`, fact ids pinned by the selection via FK, hard absolute caps, DB-recomputed `input_set_hash`, image binding present for `qc_pass`, no `qc_pass` after a failed rule row in the same payload. The QC *verdict* itself is engine-asserted (the DB cannot recompute TS rules); it is stored with `qc_code_version` and input hashes so it can be replayed in review.

### 5.3 RPC inventory (complete) [A]
Class = §3.4 (N new work, blocked when Off · S settlement/recovery · C Owner control · X risk-reducing · R read).
| RPC | Caller | Cl. | Writes | Key validations / transitions |
|---|---|---|---|---|
| `set_cp06_hub_enabled(ws,hub,bool)` | Owner | C | settings, audit | both directions; settings row `FOR UPDATE`; absent = Off |
| `set_generation_budget(ws,hub,period,limit,selection_cap?)` | Owner | S | ledger, audit | limit > 0; cannot lower below `consumed+reserved`; managers cannot call |
| `unfreeze_generation_ledger(ws,hub,period,note,ack_in_flight)` | Owner | S | ledger, audit | note required; refuses while `in_flight > 0` unless `ack_in_flight`; unfreezing never reserves or generates (reserve is class N) |
| `set_image_search_activation(ws,hub,provider,terms_ref,terms_verified_at,terms_version,allow_hosts,enabled)` | Owner | C | activation row, audit | enable needs non-null `terms_verified_at`; disable always allowed; absent = disabled; empty `allow_hosts` ⇒ search yields nothing (§6.2) |
| `create_canonical_story(ws,hub,project_id,identity,source,decision)` | engine | N | story, source revision | `project_id` ↔ `hubs` (§2.1); dedup reconciliation; `fact_id_collision` |
| `append_source_revision(story, source)` | engine | N | revision | immutable append; unique `(story,url,sha)` |
| `add_story_facts(story, source_revision, facts[], evidence[])` | engine | N | facts, evidence | closed enums; `claim_sha256` recomputed server-side; same claim ⇒ extra evidence only |
| `create_variant_selection(ws,hub,story,channel_ids[],policy,request_key)` | manager | N | selection, pinned sources/facts, snapshots (via `create_content_profile_snapshot`), `skipped` outcomes | §3.1 pinning, §4.8, §5.6 lock order; `unresolved` ⇒ reject; eligibility predicate |
| `create_generation_batches(selection, channel_ids?, reason ∈ initial/regenerate/retry)` | engine | N | batches `planned`, `output_map` | groups by `compat_key`, persists sorted `output_map`/`prompt_hash` before any call; enforces §4.3 attempt caps in the DB; skips terminal/ineligible channels; idempotent on `(selection, compat_key, attempt)` |
| `reserve_generation_budget(batch)` | engine | N | reservation | §7.2; `budget_exhausted`/`ledger_frozen` are results, not errors |
| `claim_batch_for_send(batch, claim_token)` | engine | N | batch `reserved→sent` | CAS (§7.4); 0 rows ⇒ caller must not send; refused when Off |
| `record_generation_result(batch, claim_token, usage, outputs)` | engine | S | revisions, links, outcomes, QC rows, settlement | **one transaction**; needs `sent` + matching token; idempotent on `(batch, output_id)`; §4.2 rules; **settle-only when the HUB is Off** (§3.4) |
| `record_generation_failure(batch, claim_token, kind ∈ {definitive, ambiguous}, usage?)` | engine | S | batch/reservation | §7.4 |
| `release_unclaimed_reservation(batch)` | engine or Owner | S | reservation `reserved→released` | only when `claim_token is null` (provably unsent) |
| `mark_stale_batches_ambiguous(ws,hub,older_than)` | engine or Owner | S | batches `sent→ambiguous` | rows with `claimed_at` older than the threshold (default 15 min [A]); **never resends**; idempotent; holds the reservation |
| `reconcile_generation_reservation(reservation, resolution, evidence_ref)` | **Owner only** | S | reservation, ledger, audit | §7.5 |
| `record_differentiation_round(selection, round, input_set_hash, verdicts[])` | engine | N | round verdicts, `qc_pass`/`qc_fail` outcomes | DB recomputes the hash; `stale_round` on mismatch (§4.4) |
| `attach_image_asset(story, …)` | engine | N | asset | §6.4; one accepted per story; story lock first |
| `create_image_derivative(asset, spec_key, …)` | engine | N | derivative | `parent_sha256 = asset.sha256`, recomputed |
| `invalidate_image_asset(asset, reason)` | manager | X | asset state, clears bound `active_revision`s in the same tx | outcomes → `skipped: no_image` |
| `activate_variant_revision(variant, revision)` | manager | N | `cv_variants.active_revision` | latest outcome = `qc_pass` with a current-set verdict, image binding present, `FOR UPDATE` on the variant row |
| `deactivate_variant_revision(variant, reason)` | manager | X | clears pointer, outcome row | always allowed |
| `get_active_variant`, `get_selection_status`, `get_budget_status` | viewer | R | — | read only |
| `purge_image_derivatives(…)` | Owner, **proposal only** | — | — | not implemented unless D-15 approves (§6.6) |
Server code validates with zod first; RPCs re-validate; errors map to fixed codes (no DB text leaks). No RPC writes `publish_deliveries`/`content_publish_requests`.

### 5.4 RLS tests required
Viewer reads; Member without HUB grant cannot; same-workspace **different HUB** denied (read, FK attach); cross-workspace denied; no INSERT/UPDATE/DELETE as `authenticated`/`anon`/`service_role`; `authenticated` manager calling an engine-only RPC ⇒ `42501`; non-owner calling Owner RPCs ⇒ `42501`; direct `update` on immutable tables raises; `anon` has no grants; **ownership negatives**: selection channel with another channel's snapshot ⇒ FK violation (same HUB); correct channel but wrong platform ⇒ FK violation; variant revision referencing another story's selection/revision/asset/fact ⇒ FK violation; a fact linked outside the selection's pinned set ⇒ FK violation. **Flag classes:** Off ⇒ class N RPCs `feature_disabled`, classes S/C/R/X succeed (§3.4); a settle-only result while Off stores usage and `discarded_hub_off` and no revision; a selection's pinned sources/facts are unchanged by a later `append_source_revision`; HUB A enabled does not enable HUB B.

### 5.5 State machines (allowed transitions; anything else raises)
* **Batch:** `planned → reserved` (`reserve_generation_budget`) · `planned → cancelled` (attempt cap/ineligible) · `reserved → sent` (CAS) · `reserved → released` (unclaimed only) · `sent → parsed | rejected | failed_definitive | ambiguous | discarded` (`discarded` = settled while the HUB is Off, §3.4) · `sent → ambiguous` also via `mark_stale_batches_ambiguous` · `parsed → done` · `ambiguous → reconciled_consumed | reconciled_released | reconciled_actual` (Owner) · `rejected`/`failed_definitive` allow a new *attempt row*, not a status change.
* **Reservation:** `reserved → settled_actual | released | ambiguous`; `ambiguous → reconciled_*`.
* **Variant outcomes:** `(none) → candidate → qc_text_pass | qc_fail`; `qc_text_pass → qc_pass` (differentiation verdict for the current set + image) or `→ qc_fail` (round verdict `insufficient_differentiation`); `qc_fail → (new revision) candidate`; `(none) → skipped(reason)`; `candidate/(none) → incomplete`; `incomplete → (new revision via bounded path) candidate`; `item_invalid` leaves the channel retryable via the bounded path. `skipped` for `channel_ineligible|facts_unresolved|profile_unresolvable|no_image|language_unsupported|story_unresolved` is terminal until a **new selection**; `skipped: budget_exhausted` and `incomplete` may resume under the same selection when budget/attempts allow. Outcome rows take the selection/variant row lock and a monotonic `seq`.
* **Image:** story image is resolved **first** (cheap, no tokens); no asset ⇒ every channel `skipped: no_image` before any reservation. `invalidate_image_asset` clears active pointers in the same tx.

### 5.6 Concurrency and lock order (reconciled with CP05) [A]
Verified CP05 behaviour [V]: `create_content_profile_snapshot` takes only the channel lock (L628) and does no row locks; `assign_channel_brand` takes the channel lock (L571) and then profile row locks ordered by id (L579–581); profile create / editorial-disable take `content_profiles:<hub>` (L393, L496) and (as read) no channel lock afterwards. **Implementation must re-grep every CP05 function for acquisition order before the migration is written and extend the deadlock test accordingly** — only the three above are verified here.

Global order inside any CP06 transaction: (0) the `cp06_hub_settings` row (`FOR SHARE` in gated RPCs, `FOR UPDATE` in `set_cp06_hub_enabled`); (1) `cv_story:<story_id>` advisory lock; (2) channel locks `content_profile_snapshots:<channel_id>` in **ascending `channel_id`** — acquired by calling the existing snapshot RPC per channel in that order, never re-keyed; (3) `(workspace, sha256)` IPL key for image attach (after the story lock); (4) the selection row lock (`FOR UPDATE`) for result recording, pinning and differentiation rounds, then variant row locks in ascending `channel_id`; (5) the budget ledger lock (§7.1). CP06 **never takes `content_profiles:<hub_id>`**, so it cannot form a cycle with CP05 profile RPCs, and never takes profile row locks. Advisory locks are `pg_advisory_xact_lock`, held to commit.
* **Test T-LOCK:** two concurrent `create_variant_selection` calls on overlapping channel sets in opposite input order, with `lock_timeout` set, both complete (no `40P01`) and produce the same snapshot ids for shared channels; plus the same pair racing an `assign_channel_brand` and a CP05 snapshot call on a shared channel; plus two selections of **different** stories sharing channels (order still by channel id); plus `record_generation_result` of two batches of one selection racing `record_differentiation_round` and `activate_variant_revision` (selection lock first, then variants by `channel_id`).
* Active variant: `FOR UPDATE` on the `cv_variants` row ⇒ exactly one active. Asset: `unique (story_id) where state='accepted'` + IPL key ⇒ one winner (mirrors `tests/db/concurrency/image_dedup.sh`). Budget: §7.

### 5.7 Idempotency and transactions
Natural keys make writes retry-safe. Generation path: **plan batches → reserve (tx1) → claim (tx2, CAS) → LLM call (no tx open) → record result + settle (tx3)**. A crash between tx2 and tx3 leaves `sent` ⇒ treated as ambiguous (§7.4, `mark_stale_batches_ambiguous`), never a silent duplicate, because tx3 is keyed by `(batch_id, output_id)` and the claim token.

### 5.8 Migration, data retention, rollback dependency
* Additive only (new tables/functions/role/index; no `alter`/`drop` of existing columns), one migration + `_down.sql` in `supabase/rollback/`, tested on the disposable DB only; **no production migration, no purge, no live call** (Owner/Vercel/Supabase operations stay manual). `src/types/database.ts` updated in the implementation PR, not now.
* **Retention.** CP06 implements **no automatic deletion**. Ledgers, reservations, outcomes, QC rows, facts and revisions are retained until the Owner approves a policy. Image retention numbers in §6.6 are proposals.
* **Rollback dependency.** `_down.sql` drops every `cv_*` object and therefore **destroys generated data and budget history**; it is for the disposable DB and for an Owner-approved rollback after a backup export. Once CP07/CP08 reference `cv_variant_revisions` (FK `on delete restrict`, H1), CP06 cannot be rolled back until those are rolled back first. Rolling back never touches CP04/CP05 objects except dropping the one added unique index.

---

## 6. Image chain (CR11–CR16)

### 6.1 Order and gate
`rss_media` (valid ⇒ **stop**) → `og_image`/`lead_image` of the original article (valid ⇒ **stop**) → **Internet search only if both produced no accepted image** (missing *or* rejected). The search provider is not constructed/invoked when an earlier step accepted (test: 0 calls on the double). `source_kind ∈ {rss, article, search}` stored (CR11/12/14). Search providers are tried in a fixed configured order (`commons`, then `openverse`) **only while the shared candidate/time budget remains**. No AI image, no AI image analysis, no paid image service.

### 6.2 ~~CR13: search adapter~~ — SUPERSEDED by Amendment A1 (removed from CP06; text kept for traceability)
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
2. **Activation (never in CP06):** per HUB, `contentpilot_private.cp06_image_search_activation (workspace_id, hub_id, provider_id, terms_ref, terms_verified_at, terms_version, approved_by, approved_at, allow_hosts text[])`, written only by the Owner-only RPC `set_image_search_activation` (§5.3), **absent = disabled** (and an empty allow-list ⇒ search never yields an image). Adapter construction refuses a provider with null `terms_verified_at`.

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
On settlement `consumed += actual` (always actual, never the reservation); `overrun = max(0, actual − reserved)` is added to `overrun_tokens`. The first settlement with `overrun > 0` sets `frozen = true`: no new reservation succeeds until the **Owner** calls `unfreeze_generation_ledger` (audited, with note; allowed while the HUB is Off, §3.4). In-flight calls at freeze time still settle and may add overrun; the invariant stated in reports is `consumed_actual = limit-governed reservations + overrun_tokens` with `overrun_tokens` shown separately, never netted. The race test asserts the provable forms only: `reserved + (consumed − overrun) ≤ limit` at all times and "no new reservation after freeze".

### 7.4 Sent marker, fencing, ambiguity, retry
* **Claim before call (CAS).** `claim_batch_for_send(batch, claim_token uuid)`: `UPDATE cv_generation_batches SET status='sent', claim_token=:t, claimed_at=now() WHERE id=:b AND status='reserved' AND claim_token IS NULL RETURNING id`; committed **before** the HTTP call. 0 rows ⇒ another caller owns it; this caller **must not send**. Settlement/failure RPCs require `status='sent'` **and** `claim_token = :t` (fencing): a stale or foreign caller cannot settle. Two callers sending the same reserved batch is therefore impossible by construction (exactly one CAS winner).
* **Release only when provably unsent.** Because the claim precedes any call, `claim_token is null` ⇒ no call was ever made ⇒ `release_unclaimed_reservation` is safe. After a claim, "unsent" can **never** be inferred automatically: a crash after claim, a timeout, a network drop or any 5xx ⇒ outcome **ambiguous** (set by `record_generation_failure` or, for a runner that died, by `mark_stale_batches_ambiguous`); the reservation stays held and is counted as consumed at its reserved amount for budgeting purposes (`usage_source = unknown`, never zero) until reconciled.
* **Retry classification.** *Safe retry* (new attempt row, new reservation, caps of §4.3): the previous call completed and was settled (whole-batch reject after a parsed response, `finish_reason=length`) or the provider returned a **definitive pre-generation error** (4xx validation/auth; any other code is ambiguous unless the provider documents it [U]). *Ambiguous* (timeout, dropped connection, 5xx after send, crash after claim, unparsed partial stream): **no automatic resend**, ever; only an Owner reconcile can unlock the reservation, and a new attempt may then be created explicitly.
* No SDK auto-retry (mirror `EditorProvider`); ≤1 call per attempt.

### 7.5 Reconcile (Owner-only, audited)
`reconcile_generation_reservation(reservation, resolution ∈ {consumed_estimated, consumed_actual(usage), released_confirmed_unsent}, evidence_ref)` — `has_workspace_role(ws,'owner')` only; a manager (even with HUB `manager`) cannot reconcile, change a limit, unfreeze or override a budget. Allowed while the HUB is Off (§3.4), so the Owner can settle existing usage without enabling generation. `released_confirmed_unsent` requires an Owner-supplied evidence reference (e.g. provider-side usage log checked manually); the DB stores it, it cannot verify it. Metrics `ambiguous_count/tokens`, `overrun_tokens`, `frozen` are read-model fields. No automatic TTL conversion exists in CP06; stated consequence: ambiguous reservations hold budget until the Owner reconciles.

### 7.6 Scenario estimates — **assumptions, not measurements**
Assumptions [A]: one story; K = 10; fixed prompt+claims input 1 200 tokens per call; +300 input per channel; 350 output per channel (claim-linked JSON segments are larger than bare captions); one compat group per platform (profiles differing in any hard constraint split groups — see worst-case column); regenerate excluded. **Token counts are guesses, not tokenizer output; reservation uses the §7.2 bound which is several × larger than these estimates, so the Owner limit must be sized on the bound, not on this table. No price is assumed.** Integer platform mix per scenario (Telegram/Discord/Facebook), chosen to sum exactly to N near 60/25/15 %:

| N | Mix T/D/F | Calls = Σ ceil(n_p/10) | Input tokens | Output tokens | Worst (1 call per channel) in / out |
|---|---|---|---|---|---|
| 1 | 1/0/0 | 1 | 1 500 | 350 | 1 500 / 350 |
| 10 | 6/2/2 | 1+1+1 = 3 | 6 600 | 3 500 | 15 000 / 3 500 |
| 90 | 54/23/13 | 6+3+2 = 11 | 40 200 | 31 500 | 135 000 / 31 500 |
| 250 | 150/63/37 | 15+7+4 = 26 | 106 200 | 87 500 | 375 000 / 87 500 |
| 500 | 300/125/75 | 30+13+8 = 51 | 211 200 | 175 000 | 750 000 / 175 000 |
Formulas: input = calls×1 200 + N×300; output = N×350; worst = N×1 500 in, N×350 out. Retry envelope: ceiling of §4.3 (`2×B + max(1, ceil(0.3·N))` calls), **not** "+30 %". Per **story**; S stories multiply linearly. Sizing inputs for Owner limits only — not measured capacity/cost, no claim about provider limits or wall-clock inside a Vercel function (batches are sequenced by a future runner [U]).

---

## 8. Acceptance traceability and tests

### 8.1 CP06 subset
| Req | Acceptance | CP06 test(s) | Expected |
|---|---|---|---|
| CR03 / AC03 | S×C eligible → exactly S·C variants, 1 active per pair | `T-DB-card`: S=3,C=4 fake LLM ⇒ 12 `cv_variants`; same `request_key` replay ⇒ still 12; new key ⇒ 12 variants with revision 2 | 12 rows, 0 duplicates; F-D01 fail / F-D02 pass |
| CR05 / AC05 | contextual emoji; compliance wins | F-E01/E02 + unit | 0 emoji sensitive; `conflict_resolution` row |
| CR06 / AC06 | profile layers, mandatory, editorial-off, system rules win | `T-SNAP-1`: later profile edit ⇒ variant keeps old snapshot; mandatory not overridable; editorial-off drops only editorial fields; `technicalLimit` still enforced; **`T-SNAP-2`**: same-HUB wrong-channel snapshot ⇒ FK violation; wrong platform ⇒ FK violation | exact |
| CR07 / AC07 | fact ids, reject unknown entity/number/relation/certainty | F-F01…F-F27, F-V01…F-V03; positives F-G01…F-G06 | codes as table |
| CR08 / AC08 | QC record per variant; fail not forwarded; bounded regenerate | `T-QC-rec`: every revision ≥1 QC row; `qc_fail` cannot activate; regenerate ≤ 2 and within the §4.3 cap | exact |
| CR11/12 / AC11/12 | order recorded in `source_kind` | `T-IMG-order` | `rss` before `article` |
| CR13 / AC13 | §8.2 | §8.2 | |
| CR14 / AC14 | no AI image | static test: no image-generation/vision import under `src/lib/variants/**`; `source_kind` CHECK | pass |
| CR15 / AC15 | 1 asset/story, derivative cache, cross-story blocked | `T-DB-asset`: 5 variants share 1 `asset_id`; same `(asset, spec)` ⇒ 1 derivative; story B → story A asset ⇒ FK violation | exact |
| CR16 / AC16 | `image_ai_calls = 0` separate | unit | exact |
| Parity | same cardinality/QC | `T-parity` | equal |
| Image gate | no valid asset ⇒ no active variant | `T-img-gate` | RPC `22023` |
| Ownership | no cross-story/channel references | `T-OWN`: revision with another story's selection / revision / asset / fact ⇒ FK violation | exact |
| Humanizer guidance / Unified QC | compact guidance in the existing call, fact rules win, no style gate | `T-STYLE`: F-H01…F-H10; guidance ≤ 300 tokens; static no-extra-LLM / no-upstream-code-import test; `NOTICE` present; small human rubric §2.6.6 (procedure only, no quality claim) | exact |
| D-14 flexible writing | natural prose passes, ungrounded facts fail | `T-FLEX`: F-G01…F-G06 pass with ≥ 3 distinct headlines/frames per story; every F-F* fails with its listed code and segment; a static test asserts the engine contains no mandatory sentence template or slot renderer | exact |
| Source/claim pin | selection pins revisions and facts | `T-PIN`: `append_source_revision`/`add_story_facts` after selection leave pinned sets and `snapshot_hash` unchanged; link to an unpinned fact ⇒ FK violation | exact |
| Flag classes | Off blocks only class N | `T-OFF`: class N ⇒ `feature_disabled`; S/C/R/X succeed; settle-only result stores `discarded_hub_off`, no revision; disable racing claim ⇒ claim-before-disable or refusal, never a call after refusal | exact |
| Round | no arrival-order dependence | `T-ROUND`: F-D04, F-D06, F-D07 | identical verdicts/hash; `stale_round` |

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
* Added concurrency/recovery cases: (9) `set_cp06_hub_enabled(false)` vs `claim_batch_for_send` (`T-OFF`); (10) results of two batches of one selection recorded in both orders ⇒ same `input_set_hash`/verdicts, stale hash rejected; (11) `mark_stale_batches_ambiguous` twice ⇒ idempotent, no resend, reservation held; (12) `unfreeze_generation_ledger` by a manager ⇒ `42501`, by the Owner with `in_flight > 0` and no ack ⇒ refused; (13) `create_generation_batches` called twice for the same selection/attempt ⇒ one batch set, caps enforced in the DB.
* Crash fixtures: crash after reserve before claim ⇒ `release_unclaimed_reservation` succeeds; crash after claim before call and crash after call before settle ⇒ `ambiguous`, not auto-releasable, not auto-resent; Owner reconcile releases/consumes; manager reconcile ⇒ `42501`.
* Overrun fixtures: provider usage > reservation ⇒ `consumed` charged actual, `overrun_tokens` recorded, ledger frozen, next reserve refused until Owner unfreeze; 3 in-flight calls all overrunning ⇒ all recorded (no claim of one-batch bound); unknown usage ⇒ counted at reservation, `usage_source=unknown`.
* Authority fixtures: manager session calling `record_generation_result` / `claim_batch_for_send` / `add_story_facts` / `attach_image_asset` / `set_generation_budget` ⇒ `42501`; flag Off ⇒ `feature_disabled` for class N only; HUB A enabled does not enable HUB B.
* Rollback: `tests/db/rollback/cp06_rollback.sh` applies migration + `_down.sql`, asserts CP04/CP05 objects and data unchanged (extend the `LAST_CP05` boundary pattern); dropped index restored state.
* Doubles inside tests only: `FakeLlm` (scripted, records requests, asserts no tools/secrets, counts calls), `FakeSearchProvider`, fake resolver/fetch. CI assertions `real_llm_calls = 0`, `real_search_calls = 0`, `real_network = 0`.
* Failure isolation: batch A ambiguous ⇒ batch B persisted and settled; one `qc_fail` ⇒ siblings `qc_text_pass`.
* `npm run check` and `npm run test:db` required for the implementation PR; **not run for this docs-only PR** (§11/Appendix A).

### 8.4 Later gates (listed, NOT CP06)
CP07: no duplicate claim by 2 workers, lease expiry → `outcome_unknown`, DLQ, backoff. CP08: stop → 0 *new* sends, approval exact-version/destination, quota atomic reserve, per-channel dedup, Auto/Semi delivery parity, `worker-*.test.ts` and `tests/db/9x` regression. CP09/CP10 as in the roadmap.

---

## 9. Implementation sequence (only after Owner `GO CP06 IMPLEMENTATION`)
1. Pure TS in `src/lib/variants/**`: claim model, source-side extractors, claim-linked output schema, deterministic claim-to-text checks C1–C11 with versioned detector lists, QC rules, batch mapper, set-based differentiation, derivation spec, budget bound calculator (no entrypoint) + unit tests with the §4.7 fixtures (adverse **and** positive).
2. Migration + `_down.sql` + `99h_cp06_*.sql` + concurrency + rollback scripts; types regenerate.
3. Image: guarded fetcher, rights-page verifier, relevance gates, **real `commons`/`openverse` adapters with offline fixtures** (needs the §6.2 verification task done first), asset/derivative RPCs.
4. Budget ledger/claim/reconcile/unfreeze/recovery RPCs + race/crash/overrun tests.
5. Boundary/static tests (no worker import, no AI-image API, no legacy SSRF-prone helper, no network); docs update.
6. Independent review; Owner gate. One commit per step; nothing touches CP07/08 code; no activation, no flag, no live call.

## 10. Risk register
| ID | Risk | L | I | Mitigation |
|---|---|---|---|---|
| R1 | Deterministic checks pass a semantically wrong or misleading sentence (limits §2.3.5) | M | H | Claim-linked checks incl. headline judged alone and certainty equal to the claim; limits stated; no "fact-checked" label; CP08 human approval stays a review gate (not a fact-check); reject-rate review |
| R2 | Fail-closed checks reject attractive but ambiguous factual wording (false positives; regenerate cost) | H | M | Failure scoped to the factual claim, never to creative prose; actionable style-neutral hints; detector lists extended under `qc_code_version`; reject rate by code measured; bounded regenerate |
| R3 | Prompt injection via source text | M | M | Data block, no tools/secrets, claim-linked output, post-validation |
| R4 | Image rights misjudged / provider-asserted licence wrong | M | H | Page-level rights evidence, approved set, empty allow-list default, activation only after verified terms |
| R5 | SSRF / rebinding | M | H | Connect-time guard on every CP06 path; legacy path unchanged + separate issue |
| R6 | DB bloat from bytea | M | M | 2 MB cap, derivative caps, `blob_ref`, measure before scale |
| R7 | Budget overrun with several in-flight calls; ambiguous reservations hold budget | M | M | Provable bound or no strict claim, aggregate overrun accounting + freeze, Owner reconcile |
| R8 | Accidental coupling to live FN12 | L | H | no import (static test), per-HUB Off, no entrypoint |
| R9 | Eligibility drift between selection and send | H | H | CP08 recheck (H2), stored credential_version/snapshot |
| R10 | Provider terms unknown / adapter built on unverified schema | H | M | Verification task first; activation Owner-gated; disabled by default |
| R11 | Thresholds mis-calibrated | H | M | Blocking floors are conservative constants; band warn-only; no quality claim |
| R12 | Engine authority mechanism undecided (no service-role) | M | H | D-13 blocks activation; tests use `set role`; managers cannot forge |
| R13 | A rumour is published as if confirmed, or attributed to the wrong party (reputation/legal) | M | H | Attribution and certainty enforced per claim and in the headline alone (C6, C8); no invented confirmation; sensitive-topic rules; CP08 approval |
| R14 | Differentiation verdict depends on batch arrival order | M | M | Set-based round bound to a DB-recomputed `input_set_hash`; stale rounds rejected (§4.4) |
| R16 | Humanizer-derived guidance flattens voice, weakens a hedge/fact, or is mistaken for a quality or authorship guarantee; upstream rules are English-calibrated | M | M | Compact selected rules, profile precedence, fact rules always win (F-H08), no style gate/score, small human rubric, no quality claim; the Claude Code plugin (Path 1) is never assumed in production |
| R15 | Off switch strands incurred usage or blocks the Owner | M | M | Class S/C/X RPCs stay available when Off (§3.4); settle-only results; Owner reconcile/unfreeze |

## 11. Owner decisions
**Resolved by the Owner:** **D-14** (editorial direction, approved): "Tin có thể chưa chính xác (dạng tin đồn) nhưng văn phong phải hấp dẫn nhé, cứ cho AI linh hoạt về văn phong, hook và cách dẫn dắt, nhưng khóa chặt dữ kiện, số liệu, tên cầu thủ, tỷ số" ⇒ flexible writing, locked facts (§2.3). It is not `GO CP06 IMPLEMENTATION`. **Resolved by verification (no Owner input):** D-1/D-12 HUB↔project is 1:1 `[V]` (`hub_registry.sql` L24–44); `eventKey` is project-free `[V]`.

**Hard blockers (each gates a specific step, not the design review):**
| ID | Decision | Gates | Recommended default |
|---|---|---|---|
| D-13 | How the engine runs as `contentpilot_cp06_engine` without service-role | any activation | decide before activation; implementation proceeds with tests |
| D-2 | ~~Real image-search provider~~ (REMOVED by Amendment A1; no longer a gate)  — was: real image-search provider + run the §6.2 verification task | §9 step 3 real adapter and any search activation | verify Commons first, Openverse second; none active until terms recorded |
| D-8 | Token limit per HUB/month (Dubai) and `selection_cap` | any generation | Owner sets; unset = refuse |

**Recommended defaults (adopted at GO unless the Owner overrides):** D-3 licence set CC0 + CC-BY + PDM only · D-4 differentiation targets 0.34/0.80 as warn band, floors blocking · D-5 no mirroring to `sports_image_evidence` · D-6 `health_status` informational · D-7 pg bytea, 2 MB originals · D-9 K = 10 · D-10 Vietnamese only · D-11 reject cross-story image reuse · D-15 no purge RPC until measured need · D-16 fact-detector lists seeded small and tuned on Owner-approved real rejections · Humanizer Path 1 (Claude Code skill/plugin) only as a separately authorized config-only task; Path 2 rule selection reviewed in the implementation PR (no Owner calibration decision; D-17 removed) · human-rubric reviewers named by the Owner at evaluation time, no quality claim until evaluated · **no second LLM / judge model / paid service in CP06** (separate approval of cost and calls if ever wanted).

## 12. Design decisions (summary)
Canonical key = project-free `eventKey` per HUB with follow-up identities; facts are bound claims with evidence occurrences and content-addressed ids, pinned per selection; **text is flexible editor prose whose factual segments are claim-linked and deterministically checked, failing closed per claim, never templated**; ownership enforced by composite FKs including channel **and** platform; per-HUB Off switch that blocks new work but never settlement, Owner control or risk reduction; engine-only RPCs for anything that could forge QC/budget; set-based, hash-bound differentiation rounds; claim-before-call CAS and no auto-resend of ambiguous calls; honest budget (bound or no claim, aggregate overrun + freeze, Owner reconcile); real search adapters shipped disabled, activation gated on verified terms; one connect-time-guarded fetcher for every CP06 image path; legacy FN12 untouched; writing quality = compact Humanizer-derived guidance in the one existing call (runtime Path 2) plus the existing Unified QC, with no style engine or gate; the Claude Code plugin (Path 1) is a separate, separately authorized dev-tooling task.

## 13. Explicit exclusions (restated)
UI redesign · manual Content Studio publish · AI Agent changes · new publisher · queue/leases (CP07) · delivery/approval/quota (CP08) · analytics UI · CP09–10 · production capacity/cost claims · production migration · purge · any real model/search/network call · secrets · flag enablement · service-role · second LLM/judge model.

---

## Appendix A — Document/link validation
Revision 3 changes only the text design (§2–§5, §7.6, §8–§11); it re-read **no** source file, so line citations are those validated in revision 2 (head `3b62a19`; unchanged files at checkpoint `8532926`): repo file paths cited in this file exist (`test -e`, see PR report); line citations were re-read from `hub_registry.sql` L1–44, `event-identity.ts` L297–366, `…cp05_content_profiles.sql` L21, L115–147, L393, L496, L561–644, `…cp04_1_roles_and_delivery_route.sql` L23–54, `image-acquisition.ts` L74/78/82/338, `image-budget.ts` L5–6, `safe-fetch.ts` L18. External URLs (§6.2) are **pointers, not fetched** ⇒ [U]. Platform URLs referenced indirectly come from `system-rules.ts` (CP05, not re-verified).

## Appendix B — Items not verified
Revision 5: both upstream repositories (observations are the Coordinator's, not re-checked here; Humanizer `SKILL.md` must be re-read at the pinned commit by the implementation task; Avoid-AI-Writing code not executed or fully security-reviewed, its privacy statement is an upstream claim); the Claude Code ≥ 2.1.142 requirement and plugin compatibility with the repo's pinned setup (Path 1); the real ≤ 300-token fit of the selected rules; invented-persona/eyewitness cue seeds.
Entity recall; Vietnamese detector seed lists (certainty/definitive cues, direction verbs, question presuppositions, scoped superlatives, event verbs), number-word/date parser coverage, alias/nickname coverage and anaphora handling; provider licence/terms/response schemas; provider tokenizer overhead and whether `max_output_tokens` is honoured; which provider status codes are definitive-unsent; the 15-minute stale-`sent` threshold; Facebook length limit and platform emoji policies; object-storage plan limits; `sharp` memory behaviour on the deploy runtime; issue #59; acquisition order of every CP05 function other than those cited in §5.6.

## Appendix C — Proposed file map (implementation, not created now)
`src/lib/variants/{claims,extract,segments,checks,qc,batch,differentiation,image-chain,safe-image-fetch,image-search/{provider,commons,openverse},rights-page,derive,budget}.ts` (+ tests + offline fixtures), `supabase/migrations/<ts>_cp06_variant_engine.sql`, `supabase/rollback/<ts>_cp06_variant_engine_down.sql`, `tests/db/99h_cp06_variants.sql`, `tests/db/concurrency/cp06_*.sh`, `tests/db/rollback/cp06_rollback.sh`.

## Appendix D — Review evidence
Round 1: `egm:egm-design` (findings 1–15) and `egm:egm-zoom-out` (findings 1–12) reviewed the first draft; accepted items were folded into this document. Round 2: Independent Design QC "REQUEST CHANGES" (9 findings) on head `3b62a19`; every finding is addressed in the normative sections above (1→§2.1/A11, 2→§2.2–2.3/§4.7, 3→§3.1–3.2/§5.6, 4→§6, 5→§4.2/§4.8/§3.2, 6→§4.4, 7→§7, 8→§5.2–5.3/§3.4/§5.8, 9→§11). Round 3: Owner editorial decision D-14 (flexible style, locked facts) applied to §2.2–§2.5 (§2.3 rewritten), §3.1–§3.4, §4.1–§4.7, §5.1–§5.6, §7.3–§7.6, §8–§11; no EGM agent was re-run for revision 3, and no independent fact-check or second-LLM review exists. The `/egm:egm-brainstorm`/`egm-draft` skills were not run. Reviewer output is model opinion, not verification; no EGM artifact files were written. Round 4: Owner GO HUMANIZER AUDIT (design only) on `ec8455f` added an Anti-Slop section (superseded). Round 5: Owner-approved Humanizer simplification on `129c63e` ⇒ §2.6 rewritten, §4.1 note, §4.6 rows, §8.1 `T-STYLE`, R16, §11 (D-17 removed), Appendix B. No agent re-run; no third-party code fetched or run; no source file re-read; no plugin/config/workflow change.

### Addendum (2026-12-12): D-13 partial, entity/outlet registry pinning

`publish_entity_registry` (Owner only) writes an immutable, versioned registry (entities `{id, kind, aliases}` + outlets, DB-computed sha256, no alias shared by two entities). `ingest_story_source` (13 args) pins it to each source revision (`cv_source_registries`); replay with another registry or a late pin is CP602. `get_generation_inputs` returns the registry pinned by the selection's sources and the result runner fails closed (usage settled as `batch_rejected`) unless exactly one resolves; names are never derived from claims. Engine role boundary verified on a disposable DB (NOLOGIN, noinherit, no memberships either way, no table writes, no service-role). **Still an activation gate:** how the runtime authenticates as `contentpilot_cp06_engine` (credential provisioning) is undecided, there is no production entrypoint; registry content is Owner-attested, not verified.

## Release closeout checklist (offline implementation; NOT activation approval)

Implemented offline, evidence = unit tests + mandatory PG17 CI (`CP06_REQUIRE_PG=1`):
- Image transport: `runImageCompletion` defaults to `createPinnedFetch` (https only, connect-time public-IP pinning, identity encoding, shared 90 s budget, per-instance) when no `fetch` is injected; tests inject doubles. A live TLS peer test does not exist.
- Retry cap allocation: `planRetries` plans in chunks of 10 per (platform, compat_key) so partial call-cap headroom authorises the chunks that fit; first `CP611` stops the pass; leftover channels are terminalised by `finalize_exhausted_channels` (`budget_exhausted`); a pass where the cap refuses everything reports `skipped` (blocked), never "nothing to retry". The DB remains the only cap authority.
- No concrete TLS/cache concurrency defect was found in `safe-image-fetch.ts` / `acquire.ts` (concurrent store is idempotent in the DB, covered by existing CP06 concurrency tests); not re-audited further.

Owner prerequisites before any activation (gates, not done here):
- D-8: configure `cp06_generation_config.selection_cap` and the owner-set generation budget per HUB (no default real budget exists; unset => generation refused).
- D-13: provision the least-privilege engine runtime identity/credentials (no service-role); verify role boundary on the real deployment.
- Source reuse-rights policy per source (host/CDN allowlist + explicit reuse authorisation) pinned at ingestion.
- Offline human evaluation of Vietnamese output quality, and TLS test against a real peer.

Backlog (non-blocking): DB types regeneration, fixture repeat-run hygiene, lead-selection ambiguity resolved per approved design (no new requirement).
