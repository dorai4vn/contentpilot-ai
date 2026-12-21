# Engineering Quality Gate (EQG) v1.0 — Stage 2A

Status: **documentation + advisory scripts only.** No workflow, branch-protection, runtime or dependency change. Stage 2B (workflow wiring)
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
  B -->|T2 fixtures, E2E, SQL tests| E[L0 lint + L2 fixture preflight + focused E2E]
  B -->|T3 migration / RLS / RPC / security| F[Design review first + L2 + test:db + rollback script + focused E2E]
  C --> G[Draft PR + evidence block]
  D --> G
  E --> G
  F --> G
  G --> H{Required full CI on exact head SHA}
  H -->|green| I[Owner review / merge decision]
  H -->|red| J[Diagnose exact step log -> narrow fix -> rerun on NEW SHA]
  J --> G
```

| Tier | Examples | Before coding | Before push (minimum) | Before merge |
|---|---|---|---|---|
| T0 | docs, comments | one-line scope | `git diff --check` | required CI |
| T1 | UI/app code, no DB | scope + risk | `npm run check` | required CI |
| T2 | E2E/SQL fixtures, test-only | actual constraints of touched tables | L0 lint, **L2 fixture preflight**, `npm run check` | required CI; focused E2E on changed slice |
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
| L0 lint (advisory, <1 s) | `node scripts/eqg-fixture-lint.mjs <files>` | exit 1 only on `FAIL` (see below); `REVIEW` => run L2 |
| L1 static | `E2E_PREFLIGHT_ONLY=1 bash scripts/e2e-local.sh <suite>` | allow-list + `node --check` |
| L1 app | `npm run check` | lint + typecheck + unit + build |
| L2 fixture | `EQG_PREFLIGHT_DB_URL=… node scripts/eqg-fixture-preflight.cjs` | real constraints + real `authenticated` role, no app/browser |
| L3 DB | `npm run test:db` (PG17) + `tests/db/rollback/*` | only when schema/RLS/RPC is relevant |
| L4 focused E2E | `npm run test:e2e:local -- <suite>` | changed slice only; required full gate before merge |

### L0 contract (`scripts/eqg-fixture-lint.mjs`)
Not a SQL parser. **FAIL** only when two `insert into [public.]hubs` statements in one text have identical `workspace_id` and `project_id`
expressions with no `delete/truncate/rollback/commit/begin/drop/savepoint` or reassignment of that variable in between. **REVIEW / REQUIRES L2**
for dynamic, `select`-based, column-less, reset/reassigned, or >1 MB input. **NO_FINDING** = this one rule found nothing; never "valid".

### L2 pilot (`scripts/eqg-fixture-preflight.cjs`)
Runs the single-source fixture `tests/e2e/lib/ca-fixture.cjs` (also used by `tests/e2e/channel-automation.cjs`) on a **fresh, already-migrated, local** DB
(refuses non-local hosts and any DB that already has a workspace). Users go straight into the shim's `auth.users`, so no app/signup is needed; the
DB job already provisions the schema, so provisioning is reused, not repeated. Proves: valid fixture, three intentionally invalid inserts with exact SQLSTATE,
RLS under `set local role authenticated` (JWT claims alone would not prove RLS). Local URL form: `postgresql:///<db>?host=<socket dir>&port=<p>&user=postgres`.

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
