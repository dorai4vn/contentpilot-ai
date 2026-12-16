# CI tiers — advisory fast lane (issue #141, PR #142)

Status: **proposal only, nothing is active.** `.github/workflows/ci.yml` is unchanged: the required checks
`Lint, typecheck, test, build` and `Migrations + RLS tests` keep running the **full** suite on every PR and push to `main`.

## Why the first proposal was withdrawn (QC of head 70bb843)

1. It ran `scripts/ci-classify.mjs` from the PR head, so a PR could rewrite the classifier that judges it (circular).
2. It reused the required check names while letting jobs be **skipped**. GitHub treats a skipped job as a passing required
   check, and a `ready_for_review` run on the same SHA can reuse that skipped "success". That weakens the gate.
3. It exempted `src/**` from DB testing.
4. Its "docs" tier checked nothing.

## Current design

| Piece | Rule |
|---|---|
| Required gate | `ci.yml` unchanged, always full, always runs. Never tiered, never skipped. |
| Fast lane | New advisory workflow `ci-fast.yml` ([proposal](../proposed/ci-fast-advisory.yml)) with **different check names**; never added to branch protection. |
| Classifier trust | Run from the **base** revision (`trusted/` checkout of `base.sha`); the PR head is only diffed as data. If the script is absent on base, crashes, or prints anything but `docs`/`full` → `full`. |
| Classifier input | Exact 40-hex `base`/`head`, both must be commits; `base` must equal `merge-base(base, head)` (base drift → `full`). |
| Diff parsing | `git diff --raw -z --no-renames --no-abbrev` (NUL-safe). Only statuses `A`/`M`/`D`; only modes `100644`/`000000` (symlink, exec-bit, gitlink, type change, rename/copy → `full`). Path must match a strict `*.md` allowlist under `docs/` or repo root. Malformed output, empty diff, any error → `full`. |
| `docs` tier | Advisory label. The only real check run for it is `git diff --check` (whitespace / conflict markers). It does **not** validate links, spelling or markdown lint. |
| Fast DB | `TEST_DB_MODE=fast bash scripts/test-db.sh`: real PG17, all migrations, **all** numbered RLS/security/core SQL suites, **all** concurrency suites. Skips only `tests/db/benchmark` and `tests/db/rollback`. |
| Default DB mode | `full` (also when unset). Any other value exits 2 before touching a database. |
| Parity | `scripts/test-db-modes.test.mjs` fails if a new `tests/db` entry is undeclared, if numbered SQL/migrations/concurrency are ever gated by mode, or if the skip set differs from the `full-only` inventory. |
| Tests | `scripts/*.test.mjs` (classifier adversarial tests + mode parity) run directly via `node --test "scripts/*.test.mjs"`; `package.json` is deliberately untouched (CP07 N-11 boundary). Wiring them into CI needs an Owner workflow edit (see below). |

Because the fast lane is advisory, it gives earlier feedback; it does **not** shorten the required full checks.

## Why no tiered *required* gate yet

A required check that is skipped counts as passing, and the App cannot read or change branch protection / rulesets. A safe
tiered gate needs one of these Owner-side designs:

- **A (recommended, no settings change):** keep full required checks as they are; use the fast lane only as advisory.
- **B:** make the required checks always run a small "gate" job that itself executes the full suite unless a trusted base-revision classifier
  returns `docs` for the exact head SHA, and posts a real result (never skipped). Needs Owner review of the required-check names/rulesets.
- **C (speeds full without bypass):** shard the full DB job (independent `tests/db` suites each on a fresh disposable PG17) and keep a single
  aggregator job under the existing required name. Not implemented: suites share one database state (migrations → ordered numbered SQL), so
  splitting needs a design review first.

## Manual application (Owner, after QC; the GitHub App cannot edit `.github/workflows`)

1. Review `docs/proposed/ci-fast-advisory.yml`, `scripts/ci-classify.mjs`, `scripts/test-db.sh`.
2. Merge this PR (Owner decision). `test-db.sh` default stays full, so the existing required check is unchanged.
3. Copy `docs/proposed/ci-fast-advisory.yml` to `.github/workflows/ci-fast.yml` in a separate Owner commit.
4. Do **not** add the `Fast - …` checks to branch protection. Confirm `ci.yml` required names still resolve to real (non-skipped) runs.

Rollback: delete `.github/workflows/ci-fast.yml`; nothing else depends on it.
