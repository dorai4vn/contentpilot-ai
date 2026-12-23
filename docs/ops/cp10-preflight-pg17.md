# CP10 Stage B — focused PG17 preflight workflow (runbook, issue #189)

Artifact: `docs/ops/cp10-preflight-pg17.proposed.yml` (review-only; **not** under `.github/workflows`; the Claude workflow forbids editing workflows).
Coordinator/Owner apply it separately as `.github/workflows/cp10-preflight-pg17.yml` on a dedicated branch/PR. No merge without Owner. PR #188 stays Draft.

## Controls
- `workflow_dispatch` only, must run from `refs/heads/main`; actor, triggering actor `dorai4vn`, actor id `359064900`; checked in job `if` and re-checked in step 1.
- Inputs `pr_number` + 40-hex `sha` are passed through `env` only (never interpolated into shell); `sha` must be in `APPROVED_SHAS` (initially only `a0ffbc5b0834d5c44ade886ef53c636d56bd769d`; reuse = reviewed edit of that list).
- Live `gh api repos/<repo>/pulls/<n>` check BEFORE any checkout: open, base `main`, same-repo head, head SHA == input.
- Token: built-in `GITHUB_TOKEN`, `contents: read` + `pull-requests: read`; no repo secrets; `persist-credentials: false`; no caches; actions pinned to SHAs already used in `ci.yml`; GitHub-hosted runner; `timeout-minutes: 15`; concurrency group, no cancel.
- Two checkouts: `trusted/` (main: shim + migrations) and `pr/` (exact SHA: `tests/cp10`). `diff` fails if the PR's migrations/shim differ from main. Only the PR's `tests/cp10` harness is executed (same-repo PR, no secrets, token not passed to it: harness runs under `env -i`).
- PG17 via official PGDG apt (same as `rollback-focused.yml`), absolute `/usr/lib/postgresql/17/bin`, fresh `initdb` in `mktemp -d`, Unix socket only (`listen_addresses=''`), no DB env inherited, `trap` cleanup (also on failure).
- Same database `cp10_pf1` gets the shim, all migrations (same loop as `scripts/test-db.sh`, without `before_*` hooks = no fixtures) and the preflight.

## Test matrix (expected exit; `UNRUN` ≠ PASS)
| Case | DB | Expect |
|---|---|---|
| static self-test (`lib.test.mjs`, `--static`) | none | 0 |
| positive `--write-baseline` then `--baseline` | `cp10_pf1` | 0, 0 |
| write over existing baseline | `cp10_pf1` | 1 `baseline_not_written`, file hash unchanged |
| malformed baseline | `cp10_pf1` | 1 `baseline_invalid` |
| wrong disposable marker (empty DB, no comment) | `cp10_pf_nomark` | 2, no baseline file (no PG16 needed) |
| forbidden env (`PGPASSWORD=dummy`) | `cp10_pf1` | 2 `forbidden_env`, no baseline file |
| negative trigger disabled / RLS off / ACL grant to PUBLIC | fresh clone `TEMPLATE cp10_pf1`, dropped after each | 1 + named failing check |

Each case needs the exit code **and** the message to match, so a wrong-reason exit is a FAIL.
Dubai clock guard is the harness's own; if invalid the run stops as **UNRUN** (job exit 78, red, summary says UNRUN). FAIL = exit 1. Both are red; only a full PASS is green.
Step summary logs every command exit and the verified/trusted SHAs. No credentials are printed.

## Not covered / UNRUN
Fixtures, stress, measurement, production, activation; PG16 refusal; real concurrency. Static checks done in the Claude session: YAML parse + `bash -n` + `shellcheck` only. The workflow itself has NOT been executed (needs main + dispatch).

## Review notes
- Harness `ACK` string is read from `tests/cp10/lib.mjs` at `a0ffbc5`; if it changes, update the workflow.
- If `main` advances with new migrations, the `diff -r` guard fails by design: re-approve a rebased SHA.
