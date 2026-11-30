# IPL — Image Pipeline Lite (policy `ipl-1.0`)

Replaces the FN11 SigLIP pipeline ([history](fn11-image-pipeline.md)). Owner-approved scope (issue #61).

## What an accepted image means
Only: the bytes came from the **original article** on an allowlisted HTTPS host and passed deterministic checks. It is **not** AI/semantic image validation and **not** a copyright/licence/permission check.

## Acquisition order (`image-acquisition.ts`, stops at first accepted candidate, shared budget ≤5 candidates / 90 s)
1. RSS media/enclosure image — bytes are validated **before** the article HTML is requested (no page fetch when it passes).
2. The article's `og:image` (`og:image:secure_url` first).
3. The article's representative (lead) image.
No Wikimedia, no search provider, no `twitter:image`/JSON-LD, no third-party discovery. Missing/invalid/duplicate image ⇒ the story is stored as a draft **without evidence**: pending review, never claimed/auto-published/delivered, no text-only fallback.

## Deterministic checks (kept from FN11, model removed)
HTTPS-only, no port/credentials/IP literal, public DNS answers, manual redirects (≤3) re-checked per hop against the host allowlist (built-ins + `SPORTS_IMAGE_ALLOWED_HOSTS`), 8 s timeout, HTML ≤1 MB, image ≤5 MB, MIME + magic-byte signature + sharp format agreement, 400–8000 px sides, aspect ≤3:1, URL/alt logo/ad/placeholder/icon terms, flat single-colour placeholder (sharp channel stdev), title-vs-URL/alt age-group and entity conflicts, full Sharp decode + 1080×1080 crop proof.

## Evidence & de-duplication (migration `20261130200000_ipl_image_policy_dedup.sql`)
* Policies accepted by the database: legacy `fn11-a3e.1` (existing evidence stays valid, no rewrite/backfill) and `ipl-1.0`. Anything else fails closed. New code only ever writes `ipl-1.0`; metadata says `verification: "deterministic_checks"` with no model/score fields.
* `attest_sports_image` (worker role only, unchanged signature/grants) still recomputes the SHA-256 of the exact stored bytes for the exact version/workspace.
* For `ipl-1.0` it additionally refuses (returns `false`, logs `image_duplicate`, writes nothing) when **another post of the same workspace** holds evidence for the same bytes younger than 30 days and not archived. Serialised by `pg_advisory_xact_lock(workspace, sha256)`, so concurrent contenders yield exactly one winner. Same post/version retries are idempotent; other versions of the same post may reuse the bytes. Archiving the holder releases the bytes. Legacy attestations are not de-duplicated (code-rollback compatible), but legacy evidence counts as a holder.
* Skip reasons (distinct): `no_image`, `image_source_invalid`, `image_duplicate` (+ existing codes).

## Rollout / rollback
Migration first (additive; old code keeps working), then code. Code rollback needs no schema change (`fn11-a3e.1` stays valid). Schema rollback steps are in the migration header. Nothing is re-queued automatically.
