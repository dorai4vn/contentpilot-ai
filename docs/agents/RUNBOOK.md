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

## CI triage
1. `gh run list` / Actions are **repository-wide, including `main`** — compare the same job on main before blaming the branch.
2. Filter big logs, never dump them: `gh run view <run> --job <id> --log | grep -n "ASSERTION FAILED\|not ok\|FAIL"` then read ±30 lines.
3. Find the failing script/test with grep on the message; read the contract (migration) and the test allowlist.
4. Re-run to separate flake from deterministic failure before concluding; record unverified causes as hypotheses.
5. Bot-authored PRs: blocked commands are not bypassed; rely on independent PR CI and report the gap.

## Session hygiene
- ~60 requests per session cap: commit and push a checkpoint early.
- Use context-mode / filtering for long output. Never route `.env*`, keys, tokens, cookies or personal data through any tool.
