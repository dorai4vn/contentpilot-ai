# FN11-B2 — Database guard & image skip log (RSS No Image No Publish)

Migration: `supabase/migrations/20261128210000_rss_image_evidence_guard.sql` (additive, one transaction). **Not applied to production.**

## What the database now enforces
- RSS post = a row in `public.sports_news_items` with `post_id`. Manual (non-RSS) posts have no such row and are never affected.
- `contentpilot_private.sports_image_evidence(post_id, post_version, image_sha256, policy_version, …)`: written only by
  `attest_sports_image` (worker role, `can_run_news`). The SHA-256 is computed **by the database** from the stored bytes
  (`sports_news_items.image_base64` for v1, `sports_news_revision_photos` for later versions); the caller cannot supply it.
  Only `accept` exists as a decision (binary policy: no review state, no override).
- `contentpilot_private.rss_image_ok(post, version)`: true for non-RSS posts; for RSS posts only if evidence exists for that exact
  version AND its hash equals the hash of the bytes currently stored (changed/missing/undecodable bytes ⇒ false).
  Assessment/photo JSON metadata is never consulted.
- `claim_sports_auto_publish` (persistent and temporary Auto, retries): returns no row (before quota/slot logic, so no quota is
  consumed and no lease is created) when `rss_image_ok(post, 1)` is false.
- `claim_social_deliveries` (Semi/approved, retries of `failed`, legacy queued rows): excludes rows failing the guard. They stay
  `queued`/`failed` untouched (not deleted, no attempt consumed, not stuck in `sending`).
- No backfill: pre-migration images have no evidence, so legacy queued RSS rows are blocked until the worker re-attests an
  ACCEPTed image. This is deliberate (a legacy "pass" is not trusted).

## Skip log
`contentpilot_private.sports_image_skips` stores only structured codes (`no_image`, `image_invalid`, `image_qc_rejected`,
`image_evidence_missing`, `image_model_unavailable`, `image_timeout`, `image_policy_stale`) plus stage/ids; one row per
(post, version, destination, reason) (`on conflict do nothing`), 30-day retention purged opportunistically. No bytes/secrets.
Written by DB claims (`auto_claim`, `queue_claim`) and by the worker via `record_sports_image_skip` (`app_gate`).
Not readable by `authenticated`/`anon` (RLS on, no grants). FN10 Auto Post history is unchanged.

## Application changes
- `worker.ts`: after `record_sports_news_event_assessment`, an ACCEPTed photo is attested (`attest_sports_image`); failure leaves
  the post unclaimable. Approved-delivery gate also writes a skip record. `auto-delivery.ts` writes a skip record before returning.
- The application decode/crop/final gate (`requireRssImage`) is retained: the DB proves persisted ACCEPT evidence, not visual semantics.

## Ordering / rollback
- Apply after `20261128180000_*`. Deploy order: migration first, then app (an app without `attest_sports_image` calls simply
  gets no evidence ⇒ nothing is claimable: fail closed). App deployed before the migration: the RPC calls fail (ignored) and the old
  claim functions still run behind the app gate.
- Rollback: re-create the previous bodies of `claim_sports_auto_publish` (20261128150000) and `claim_social_deliveries`
  (20261128120000), then drop the two private tables and the helper functions/RPCs. Evidence/skip tables hold only hashes and codes.

## Test environment note
Local run used PostgreSQL 18.7 (no PG17.12 available in the runner); PG17.12 must be re-run in CI. `20_content_management.sql`
has one SQLSTATE assertion (23503 vs PG18's 23001) that is unrelated to this change.
