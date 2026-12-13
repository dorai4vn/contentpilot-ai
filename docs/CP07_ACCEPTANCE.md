# CP07 Publishing Queue & Delivery Workers — acceptance checklist (DRAFT)

Status: **draft for independent coordinator QC. No acceptance is claimed.** CP06 and CP07 stay OFF (no hub is enabled in any real
environment); no merge, deploy, activation, live provider call, credential or service-role use. CP08 (`pq_send_authorization`) and
provider evidence E/F are fail-closed stubs, so no real send is possible.

Evidence rule: "CI" below means the PG17.12 job with `CP06_REQUIRE_PG=1` on the exact PR head. Local PG runs are not available in the
cloud session that wrote this file; read the exact-head CI log, not this table, as proof.

## Design area -> implementation -> test

| Area | Object | Test (file / section) |
|---|---|---|
| Off switch, Owner-only, audited, class N gate | `set_pq_hub_enabled`, `pq_assert_enabled` (CP701) | 99u A; concurrency 3a/3b |
| Schema, RLS, D-3 principals, immutability | tables `pq_*`, guards, `can_run_*_worker` | 99u A-I |
| Enqueue, exact back-pressure 200/channel 2000/hub | `pq_enqueue_delivery` (workspace advisory lock first) | 99v B; concurrency 1, 1c (199+2 distinct stories), 2 |
| Claim, lease, fence, heartbeat, expiry | `pq_claim_deliveries`, `pq_heartbeat`, `pq_expire_leases` | 99v C-K; concurrency 4, 4d, 5 |
| Rate buckets (channel/bot/platform), no overdraw, no double debit | inside claim | 99v R1-R4; concurrency 4c, 4e |
| Fair scheduling, aging, shortlist starvation | inside claim, `pq_fair_state` | 99v R5-R7b; concurrency 4f (3 sessions, p_limit=1, adversarial uuid) |
| begin_send / finish / classifier / jitter / DLQ | `pq_begin_send` (CP08 DENY stub), `pq_finish_delivery` | 99v K, N; concurrency 3b, 4, 4b |
| Cancel vs begin_send (N-16) | `pq_cancel` | 99v L; concurrency 4b (6 rounds, both orders) |
| Generation envelope (separate principal, CP06 owns settlement) | `pq_*_generation` | 99v M |
| Reconcile `E AND (S OR F)`, fail-closed | `pq_reconcile_delivery`, stubs `pq_provider_*` | 99v R, S |
| needs_manual 24h (from `unknown_since`), DLQ requeue, retention/tombstones | `pq_sweep_needs_manual`, `pq_requeue_dead`, `pq_retention_cleanup` | 99w; concurrency 5b, 5c |
| Unresolved sender evidence preserved | audit `pq_unresolved_sender`, open attempts kept | 99v S |
| Harness hygiene (unique names, reap, forced failure) | `cp07_queue.sh` trap + step 6 | concurrency 6 |
| Mock-only benchmark | `cp07_queue.sh` step 7 (120 deliveries, no network) | concurrency 7 (rate informational) |
| Exact grants, rollback ownership | allowlists; `cp04-07_rollback.sh` | 20_content_management, 99u B5, 99v A0, rollbacks |

## Known gaps / not claimed
- CP08 send authorization, real provider adapters, provider rate numbers (channel 2 burst/1 per 3 s, bot 5/5 s, platform 8/4 s are
  provisional [U]) and E/F verification do not exist: reconcile `requeue` is always refused today.
- `connect_failed` is a worker observation (trust boundary = the dedicated worker principal); it cannot be verified by the DB.
- Shortlist bound of 500 rows: leasable rows beyond the 500 oldest *leasable* ones wait until older ones are served.
- Benchmark figures are informational (disposable CI Postgres, single session, mock deliveries); no throughput SLO is asserted.
- Independent coordinator QC and owner GO are still required before any merge; activation is a separate decision.
