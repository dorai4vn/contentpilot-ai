# Engineering Quality Gate (EQG) v1.0 — Stage 2A

Status: **documentation + advisory scripts only; nothing here is wired into CI (Stage 2B adds an owner-applied patch, see below, NOT applied) or `npm run check`** (scripts are run by hand). No workflow, branch-protection, runtime or dependency change. Stage 2B (workflow wiring)
is a separate, owner-approved PR. Required checks (`Lint, typecheck, test, build`, `Migrations + RLS tests`, `Full gate`) are unchanged
and remain the only merge gate. Design basis: issue #174 (Stage 1 design + coordinator review).

Why: PR #173 E2E #43 failed late and avoidably — two HUB inserts for one project violate `hubs_workspace_project_key unique (workspace_id, project_id)`
(`supabase/migrations/20261206090000_hub_registry.sql`). A 1-second fixture check against the real schema catches that class.

## Flow (risk tiers T0–T3)

```mermaid
flowchart TD
  A[Task / issue] --> B{Risk tier}
  B -->|T0 docs, copy| C[Checklist only]
  B -->|T1 UI/app code, no schema| D[L0 lint + npm run check]
  B -->|T2 fixtures, E2E, SQL tests| E[Design review if nontrivial, then L0 lint + L2 fixture preflight + existing Fast / Focused E2E]
  B -->|T3 migration / RLS / RPC / security| F[Design review first + L2 + test:db + rollback script + existing Fast / Focused E2E]
  C --> G[Draft PR + evidence block]
  D --> G
  E --> G
  F --> G
  G --> H{Existing sequence: Fast gate, Focused E2E, then required Full gate on exact head SHA}
  H -->|green| I[Owner review / merge decision]
  H -->|red| J[Diagnose exact step log -> narrow fix -> rerun on NEW SHA]
  J --> G
```

| Tier | Examples | Before coding | Before push (minimum) | Before merge |
|---|---|---|---|---|
| T0 | docs, comments | one-line scope | `git diff --check` | required CI |
| T1 | UI/app code, no DB | scope + risk | `npm run check` | required CI |
| T2 | E2E/SQL fixtures, test-only | actual constraints of touched tables; design review + Mermaid/matrix when nontrivial (new schema deps, many tables, auth/RLS) | L0 lint, **L2 fixture preflight**, `npm run check` | required CI; focused E2E on changed slice |
| T3 | migration, RLS/ACL, RPC, auth, security | **design-first**: Mermaid flow/role map, schema deps, test matrix, reviewer sign-off | T2 + `npm run test:db` (disposable PG17) + rollback script | full gate; owner scope approval |

## Design-first (T3, and T2 when non-trivial)
List before coding: exact green base SHA; scope/risk; real dependencies (FK, unique, check, RLS/ACL, RPC, migrations + rollback, service boundaries);
a Mermaid flow/data/role map; a test matrix. A **separate** reviewer/coordinator approves the plan; implementation then follows its acceptance criteria.
Use `egm` (`/egm:egm-draft`, `/egm:egm-review`, `/egm:egm-lite`) only when installed and helpful; record real output. Small fixes: a concise checklist, no ceremony.

## Schema / fixture invariants (read these before writing a fixture)
Query the real schema, do not guess: `\d public.<table>` and `select conname, pg_get_constraintdef(oid) from pg_constraint where conrelid = 'public.<table>'::regclass`.

| Invariant | Source | Fixture rule |
|---|---|---|
| one HUB per `(workspace_id, project_id)` | `hubs_workspace_project_key` | every HUB gets its own `content_projects` row |
| channel `platform` / target shape / name checks | `social_channels_platform_check`, `_target_shape`, `_name_check` | use real platforms, valid `target_ref` |
| `hub_members`, `channel_group_members` FKs carry `workspace_id` + `hub_id` | FKs in the fixture (not re-verified in 2A) | pass the same ws/hub on every child row, as `ca-fixture.cjs` does |
| creator becomes owner automatically | `workspaces_add_creator_as_owner` | do not insert the owner membership again |
| API roles cannot write `hubs` directly | grants (`99c_hub_registry.sql`) | fixtures run as the DB owner with JWT claims (triggers need `auth.uid()`); RLS is a **separate** `set local role authenticated` check |

## Test matrix (fill what applies; mark the rest `n/a` with a reason)
| Case | Positive | Negative | Boundary | Authorization | Large data |
|---|---|---|---|---|---|
| Example (channel-automation) | valid base fixture | 2nd HUB same project => 23505; bad platform => 23514 | page edge 50/51 | owner/manager see rows, outsider 0 (real role) | 120-channel HUB |

## Evidence checklist (every PR; template `.github/PULL_REQUEST_TEMPLATE.md`)
Scope + tier; flow/matrix link (T2/T3); schema references; for each command: **exact command, exit code, key output, head SHA**; `UNRUN: <reason> / smallest valid CI alternative`;
residual risk; rollback. Evidence from another SHA is not proof. A browser preflight is not an E2E pass; an L0 `NO_FINDING` is not validation.

## Staged QC (existing tools only)
| Level | Command | Notes |
|---|---|---|
| L0 lint (advisory, <1 s) | `node scripts/eqg-fixture-lint.mjs <files>` | named files only; exit 1 only on `FAIL` (see below); `REVIEW` => run L2 |
| L0/L2 self-tests | `node --test scripts/eqg-fixture-lint.test.mjs` | not in `npm run check`; run by hand |
| L1 static | `E2E_PREFLIGHT_ONLY=1 bash scripts/e2e-local.sh <suite>` | allow-list + `node --check` |
| L1 app | `npm run check` | lint + typecheck + unit + build |
| L2 fixture | `EQG_PREFLIGHT_DISPOSABLE=1 EQG_PREFLIGHT_DB_URL=… node scripts/eqg-fixture-preflight.cjs` | real constraints + real `authenticated` role, no app/browser |
| L3 DB | `npm run test:db` (PG17) + `tests/db/rollback/*` | only when schema/RLS/RPC is relevant |
| L4 focused E2E | `npm run test:e2e:local -- <suite>` | changed slice only; required full gate before merge |

### L0 contract (`scripts/eqg-fixture-lint.mjs`)
Narrow heuristic, not a SQL parser. **FAIL** only for the provable case: two consecutive `insert into [public.]hubs` whose `workspace_id` and `project_id` are the **same plain
SQL string literals** with no reset (`delete from/truncate/rollback/commit/begin/drop/savepoint`), comment, branch/function keyword, `ON CONFLICT` or `NOT EXISTS` in or between them.
Identical **dynamic** expressions (e.g. the original `${q(project)}` case) are **REVIEW / REQUIRES L2**: the same text does not prove the same runtime value
(reassignment, function calls, branches, separate lifecycles). `REVIEW` also covers `select`-based, column-less or >1 MB input. **NO_FINDING** = this one rule found nothing; never "valid".

### L2 pilot (`scripts/eqg-fixture-preflight.cjs`)
Runs the single-source fixture `tests/e2e/lib/ca-fixture.cjs` (also used by `tests/e2e/channel-automation.cjs`, same SQL) on a **freshly created, already-migrated** disposable DB
(shim + migrations only; not on a DB that already ran `tests/db` tests). **One run per fresh DB**: a rerun is refused (the first run leaves a workspace). The script never creates or drops a DB.
Safety gates, all before any write: `EQG_PREFLIGHT_DISPOSABLE=1`; URI exactly `postgresql://[user[:pass]@]127.0.0.1|localhost|[::1][:port]/eqg_preflight_<name>` (no query string,
no `%`-encoding, no multi-host/socket/`hostaddr`/`service`/`dbname`); inherited `PG*` env scrubbed before `psql` (host/port/db/user/password come only from the validated URI);
server-reported `current_database()`, `inet_server_addr()` (loopback or none) and `current_user` must match; zero workspaces and zero non-fixture `auth.users`. Errors never print the URL or password.
Users are inserted into the **shim** `auth.users` (not claimed identical to real Supabase Auth), so no app/signup is needed. Proves: valid fixture; three invalid inserts, each required to fail with the
**exact** `SQLSTATE:constraint` (`23505:hubs_workspace_project_key`, `23503:hubs_project_fkey`, `23514:social_channels_platform_check`; any other failure or UNKNOWN = FAIL) and to leave no row; a
mutation (shared `fx.hub()` reusing a project) rejected by the real constraint; RLS under `set local role authenticated` (JWT claims alone would not prove RLS).

## Failure handling
Diagnose the exact failing step/log (`gh run view … --log | grep`), fix the narrow cause, rerun the relevant check on the **new** SHA. Never reuse another SHA as proof,
never skip/soften a test or gate, no catch-all waivers.

## Rollback and bypass controls
Stage 2A is additive: revert the PR (docs, two scripts, one fixture module, template). `tests/e2e/channel-automation.cjs` only moved its inserts into the shared module
(same SQL). Nothing is wired into CI, so no bypass exists or is needed; Stage 2B must keep required checks, trusted-base classification and owner-only labels,
run no untrusted PR code with secrets, and give no silent skip/PASS.

## What stays manual
Design approval, risk-tier choice, authorization/RLS test design, `UNRUN` justification, owner scope approval for risky changes, merge. A future advisory PR-body checker
may only check evidence **format** (never test proof/approval); not included in 2A.

## Porting to Mandarin AI
Copy this file's tiers, evidence checklist and invalid-fixture idea, but not the scripts verbatim: Mandarin AI is a pnpm monorepo with its own QC. Re-derive the invariants
list from its schema, keep its commands (`pnpm …`) as L1/L3, and rewrite L0/L2 against its tables. Keep the same rule: advisory L0, real-constraint L2 as the primary guard.

## Stage 2B: native PG17 L2 wrapper and owner-applied CI patch (NOT applied)
- `bash scripts/eqg-l2-run.sh`: non-root only; PG* env scrubbed first; explicit `EQG_PG_MAJOR` (default 17) / `EQG_PG_BIN`, version checked; private `mktemp` cluster,
  random loopback port with retry, socket in the cluster dir, explicit `-h/-p/-U/-d`, `timeout` per step; fresh `eqg_preflight_*` DB = shim + migrations only (no hooks,
  no `tests/db` suites, regular test DB untouched); runs `eqg-fixture-preflight.cjs`; the trap stops/removes only its own cluster dir. Exit 0 pass, 1 fixture failure,
  2 UNRUN (missing/other-version PG, root, no port). A run on another major prints `NOT PG17 evidence`.
- `bash scripts/eqg-l0-diff.sh <base> <head>`: advisory L0 over changed `tests/e2e|tests/db` files, NUL-safe, SHAs validated as hex, > 50 files => `REVIEW ... REQUIRES L2` (exit 2), no truncation.
- Tests (by hand): `EQG_PG_MAJOR=17 node --test scripts/eqg-l2-run.test.mjs` (UNRUN-skipped when that PG major is absent): positive, controlled shared-fixture mutation
  => `23505 hubs_workspace_project_key`, cleanup on pass and fail, hostile PG* env, L0 over-limit/odd filenames.
- Patch `docs/ops/patches/eqg-2b-ci.patch` touches only `database-fast` (advisory, draft PRs): L0 advisory (never fails the job, annotations only), then L2 after
  `setup-node` and before `npm ci`/fast suite (+~5-10 s vs the 2 s measured on PG18; PG17 CI cost UNMEASURED). It reuses the PG17 install already done in that job (no second provisioning), PR data
  only via `env:`, no secrets, no new permissions. Required jobs/classifier/labels/`Full gate` untouched. The Owner applies it: `git apply docs/ops/patches/eqg-2b-ci.patch`;
  revert: `git apply -R` (or revert the commit). The GitHub App cannot write workflows.
- Ordering: `database-fast` and the on-demand E2E are independent jobs; this patch does NOT make CI gate E2E on L2. The coordinator dispatches focused E2E only after L2 is green on the exact SHA.
