# CI tiers — tiered CI proposal (issue #141, PR #142)

Status: **proposal only, nothing is active.** `.github/workflows/ci.yml` is unchanged: required checks keep running the **full** suite.

## Why the first proposal was withdrawn (QC of head 70bb843)

1. It ran `scripts/ci-classify.mjs` from the PR head, so a PR could rewrite the classifier that judges it (circular).
2. It reused the required check names while letting jobs be **skipped**. GitHub treats a skipped job as a passing required
   check, and a `ready_for_review` run on the same SHA can reuse that skipped "success". That weakens the gate.
3. It exempted `src/**` from DB testing.
4. Its "docs" tier checked nothing.

## Current design (v3, owner request after head fb4be07)

Only classifier/DB-mode scripts are active in this PR. The workflow is a **replacement for `ci.yml`**, proposed in
[`docs/proposed/ci-tiered.yml`](../proposed/ci-tiered.yml) (not a second always-on workflow). Required names stay the same.

| Situation | What runs | Required result |
|---|---|---|
| Draft PR, code | `app` (full, incl. `node --test scripts/*.test.mjs`) + advisory `Fast - Migrations + RLS` (PG17, `TEST_DB_MODE=fast`) | `Migrations + RLS tests` **fails fast "full pending"**; `Full gate` fails. Cannot merge. |
| Draft PR, docs-only (trusted base classifier) | `app` + advisory `git diff --check`; **no DB job** | same: required checks non-success until ready |
| PR ready for review / `synchronize` while ready | `app` + **full** `Migrations + RLS tests` (`TEST_DB_MODE=full`) + `Full gate` | green only on full evidence for exact head |
| Push to `main` | same as ready, `classify` forced `full` | full |

`Full gate` always runs (never skipped) and is green only if: `app` and `database` results are `success`; the `database` job's `full_ran`
output (set only after the explicit full run) is `true`; and, via live API, the PR is open, **non-draft**, head SHA equals this run's head,
base SHA equals this run's base **and** the current base-branch tip (base drift => fail, re-run). Same-SHA draft→ready race: the draft run's
checks are red by design; the `ready_for_review` run produces new full results and a re-checked gate; a re-run of a stale draft run stays red,
a stale "ready" run after `converted_to_draft` fails the live draft check. No labels, no `pull_request_target`, no secrets, no skipped job counts.

Fast mode (verified by `scripts/test-db-modes.test.mjs`): same migrations, **all** numbered SQL (RLS/security/core), **all** concurrency suites,
CP07 race rounds 20 instead of 200. Skipped only: CP07 benchmark + destructive rollback regressions. Default and explicit `full` unchanged; any other value exits 2.

### Measurements (honest)

- Fast, disposable `postgres:17` Docker container on a cloud sandbox VM (not the Actions runner), bounded run: **358 s** wall clock,
  exit 0, 0 `BENCH_RESULT`, 56 suites ran, benchmark+rollback skipped. (An earlier run on a non-5432 port failed CP07 N-8 because the
  log scan finds the container by published port 5432; that is a test-harness requirement, not a fast-mode bug.)
- Full: **not re-run locally** (as instructed). Last accepted CI evidence: DB job 153437492592 ≈ 44m14s, 13 `BENCH_RESULT`. No saving figure for
  the Actions runner is claimed for fast mode; measure it on the first draft run after activation.
- Docs-only drafts skip the DB job entirely. The final ready/push run is always full, so total merge latency is unchanged (~44 min); the gain is
  fast feedback during drafts.

### Not covered (honest limits)

- The workflow file itself can be edited by a PR (same as today with `ci.yml`). Mitigate by Owner steps below (code-owner review of `.github/`).
- `docs` tier checks whitespace/conflict markers only; no link/spell/markdown lint.
- Required-check semantics for multiple check runs on one SHA could not be verified (branch protection returned 403). Required checks stay red on
  drafts and the gate re-verifies live; confirm the behavior on the first PR after activation.

## Owner-only activation (App cannot edit `.github/workflows` or settings)

Order:
1. QC this PR; Owner GO; merge (scripts/docs only; `test-db.sh` default stays full, `ci.yml` untouched).
2. Owner opens a **separate PR** that replaces `.github/workflows/ci.yml` with `docs/proposed/ci-tiered.yml` (copy verbatim). Its own run uses the new file
   (base has the classifier by then). Required names are unchanged, so nothing deadlocks as "Expected".
3. On that PR, mark ready; confirm `Lint, typecheck, test, build`, `Migrations + RLS tests` (full, ~44 min) and `Full gate` are green and real; confirm a draft
   push shows `Migrations + RLS tests` red "full pending" and advisory fast jobs.
4. Settings → Branches (or Rules → Rulesets) → required status checks: **add `Full gate`**, source **GitHub Actions** (only selectable after it ran once);
   keep the two existing names. Optionally add `.github/` to CODEOWNERS with "Require review from Code Owners". Do not enable "bypass" for admins/apps.
5. Merge the activation PR (Owner).

Rollback (order matters): remove `Full gate` from required checks **first**, then revert the activation PR (restores the old `ci.yml`). Reverting first would
leave a required check that never reports.

## Alternative: isolated parallel full shards (no tiering)

If tiering is rejected: split `tests/db` into shards, each on its own fresh PG17 service container, plus one aggregator job named `Migrations + RLS tests`
that `needs` all shards and is green only if every shard succeeded. Each shard must apply all migrations and shards must not share DB state; numbered SQL
suites share one database today, so it needs a design review and a coverage-parity test (union of shards == full inventory). Not implemented.
