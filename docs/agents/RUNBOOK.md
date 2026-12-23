# RUNBOOK (verified facts only)

## Commands
- `npm run check` — lint + typecheck + unit tests + build. Node 24 / npm.
- `npm run test:db` — migrations + RLS + concurrency tests on a disposable Postgres.
- Never use a real project DB or `.env.local`; nothing on local disk persists — commit and push early.

## Postgres for DB tests
- CI uses service `postgres:17` (`.github/workflows/ci.yml`), `TEST_DATABASE_URL` to localhost:5432, and **`CP06_REQUIRE_PG=1` is mandatory**
  (without it CP06 PG tests may skip silently and give a false green). Use PG17 locally too.
- CP06 PG suites cover 4 adapters, rollback scripts in `supabase/rollback/`,
  and the no-duplicate-dispatch guarantee. Fixtures use **fixed IDs**; do not randomise them.

- Local PG18 only (no PG17 binaries): run a filtered copy of `scripts/test-db.sh` (tests loop limited to `99h0*` + the suite under test; rollback scripts unchanged). See LESSONS L-03 for the PG18 `20_content_management` difference.

## CI triage
1. `gh run list` / Actions are **repository-wide, including `main`** — compare the same job on main before blaming the branch.
2. Filter big logs, never dump them: `gh run view <run> --job <id> --log | grep -n "ASSERTION FAILED\|not ok\|FAIL"` then read ±30 lines.
3. Find the failing script/test with grep on the message; read the contract (migration) and the test allowlist.
4. Re-run to separate flake from deterministic failure before concluding; record unverified causes as hypotheses.
5. Bot-authored PRs: blocked commands are not bypassed; rely on independent PR CI and report the gap.

## Session hygiene
- ~60 requests per session cap: commit and push a checkpoint early.
- Use context-mode / filtering for long output. Never route `.env*`, keys, tokens, cookies or personal data through any tool.

## Integration discipline
- Start from latest green `main`. Before an owner-authorized merge: confirm `main` ancestry/sync, full CI, migration/RLS/regression for CP04/05/06/legacy.
- After merge: full CI on `main` at the actual merge SHA (not the PR head). Next milestone only on green integrated `main`.
- Separate identity/principal ≠ separate repo. Merge ≠ deploy ≠ activation. No direct push to `main`; no merge without explicit owner approval.

## Plugin selection and evidence
- Pinned in `.claude/settings.json` (context-mode, ponytail, unslop, egm, humanizer); details `docs/CLAUDE_CLOUD_PLUGINS.md`. Never change pins/config in a task.
- Check availability with a real call (`ctx_doctor`, listed `egm:*` agents), not by reading config.
- Choose per task: design/architecture review → `egm:egm-design` (+ `egm:egm-codebase-details` for code facts); big output → `ctx_execute` with `intent`; simplicity → ponytail; UI → unslop; prose → humanizer.
- Read-only EGM agents return findings in chat (no artifact file unless the skill writes one to `docs/egm`); copy ranked findings into HANDOFF/PR comment.
- Evidence = plugin, input scope, actual result (or unavailable reason). `ctx_doctor` WARN on version is not a failure; do not upgrade in-task.

## EQG fixture preflight (verified locally on PG18)
- Fresh DB: `psql … -f tests/db/00_supabase_shim.sql` then each `supabase/migrations/*.sql` (~4 s), then `EQG_PREFLIGHT_DISPOSABLE=1 EQG_PREFLIGHT_DB_URL=postgresql://postgres@127.0.0.1:<p>/eqg_preflight_<name> node scripts/eqg-fixture-preflight.cjs` (~1 s). DB name must be `eqg_preflight_*`, loopback TCP, no query string. One run per fresh DB (shim + migrations only; no `tests/db` hooks/tests, no data).
