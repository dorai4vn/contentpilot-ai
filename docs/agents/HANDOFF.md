# HANDOFF (rolling — overwrite, do not append history)

Read first. Keep only the current state. Self-referential SHA is deliberately not recorded: use `git log -1` on the branch.

## Current milestone
CP07 Publishing Queue & Delivery Workers — **implementation, one branch / one draft PR** (issue #123; design PR #120 merged; hotfix #122 merged).
Baseline `main` b14675cda81eebd8b55ace944570fdeb7307d379 (CI 49112879224 2/2 PASS per owner). CP06 and CP07 stay **OFF**; no merge/deploy/activation.
Phases (design §12): (1) schema/RLS/Off/DENY stub/down/DB tests — **DONE, pending exact-head CI + coordinator QC**; (2) claim/lease/fence/expire/finish + concurrency; (3) rate/retry/jitter/DLQ/reconcile; (4) mock benchmark + `CP07_ACCEPTANCE.md`.

## Phase 1 delivered (migration `20261213090000_cp07_queue_schema.sql`, down `supabase/rollback/..._down.sql`)
- Tables: private `pq_hub_settings` (absent = Off), `pq_audit_log` (append-only), `pq_config` (+ `pq_config_cap` hard caps), `pq_delivery_workers`/`pq_generation_workers` (D-3, disjoint from each other and from `sports_news_workers`), `pq_rate_buckets`, `pq_fair_state`, `pq_dedup_tombstones` (immutable), `pq_leases`, `pq_attempt_fences`; public (RLS select for HUB viewers, no API write) `pq_generation_jobs`, `pq_deliveries` (column-level select, no `idempotency_key`), `pq_delivery_attempts`, `pq_dead_letters`.
- Real keys used: FK to `cv_variants_owner_key` (variant↔story↔channel), `cv_variant_revisions_scope_key`, `content_profile_snapshots_hub_channel_platform_key`, `cv_image_derivatives_scope_key`, `cv_generation_batches_scope_key` — all `on delete restrict`. The design's [U] about the variant↔story↔channel FK is resolved (owner key exists).
- Guards: delivery/job state-edge triggers (design §2.1/§1.2; held-only start; no edge out of `sent`/`reconciled_sent`/`cancelled`; generation `outcome_unknown` never back to `queued`), fence monotonic, attempts frozen once settled, idempotency key = sha256(ws|hub|story|channel|epoch).
- RPC surface (only): `public.set_pq_hub_enabled` (Owner, audited). Private: `pq_assert_enabled` (CP701), `can_run_delivery_worker`/`can_run_generation_worker`, `pq_send_authorization`/`pq_release_authorization` (DENY stubs `deny:cp08_not_installed`). No API role can execute any other pq function. No entrypoint, worker, cron, network, credential, service-role.
- Not in phase 1 (by design): claim/begin_send/finish/expire/heartbeat/enqueue/supersede/reconcile/cancel/requeue RPCs, `pq_release`, config setter, retention cleanup.
- Tests: `tests/db/99u_cp07_queue_schema.sql` (real CP06 pipeline fixture, A–I groups), `tests/db/rollback/cp07_rollback.sh` (catalog fingerprint equality, apply/down/apply, data identical, CP06 core down refused while CP07 exists). `cp04/05/06_rollback.sh` coverage loops skip ONLY the exact name `20261213090000_cp07_queue_schema` (owned by cp07 script; nothing else weakened).
- Fixture namespace fix (CI 49120980708 failed `99u:41` duplicate `auth.users` pkey): `99k_cp06_image_assets.sql` already owned prefix `c07` (ws `c0700000-…`, users `…0c0701-3`, emails `c07-n@`). CP07 fixtures moved to unique prefix `c7a` (ws `c7a00000-…`, users `…0c7a01-03/11-14`, token `…0c7aa1`, emails `c7a-…`); no ON CONFLICT, no assertion changes. Local PG18 filtered run (99h0+99k+99u+cp07_rollback, `CP06_REQUIRE_PG=1`) PASS, 193 `ok` lines; full PG17 suite NOT run locally — exact-head CI required.

## Local verification (PG 18 only; CI PG17 is authoritative)
- Local PG18: legacy `20_content_management.sql` fails on **main too** (RESTRICT reports SQLSTATE 23001 on PG18, 23503 on PG17), so the full suite cannot be run locally; `99h0` + `99u` ran green (130 `ok -` lines) and all four rollback scripts (cp04/05/06/07) passed. Full PG17 `CP06_REQUIRE_PG=1` proof = PR CI on the exact head.
- `npm run check` not applicable to phase 1 (no TS/app change); PR CI runs it.

## Plugin evidence
- ponytail: smallest additive schema; reused CP06 patterns (hub switch, audit, refuse_change, RLS loop). context-mode: design doc/test output read via `ctx_execute` with intent. egm/unslop/humanizer: not used (no new design surface/UI/prose); independent exact-head QC is the coordinator's.

## Next action and permissions
- Coordinator: exact-head QC + CI on the draft PR, then continue phase 2 on the **same branch/PR** (lock order N-H1 for every write RPC; class N gate via `pq_assert_enabled`; tests C-1..C-10, N-5, N-16).
- Forbidden without separate owner GO: merge/auto-merge, push to main, Production migration/deploy/activation, workflow/security/Vercel/Supabase changes, live RSS/social posts, real credentials/principals, service-role, CP08 scope.
