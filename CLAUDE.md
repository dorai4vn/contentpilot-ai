@AGENTS.md

# ContentPilot AI — guide for Claude / coding agents

Academic "Agentic App": Next.js 16 App Router + Supabase (Postgres, Auth, RLS), deployed on Vercel.
Final product must have: real login + Postgres backend, an AI agent doing real READ/CREATE/UPDATE on stored
data (M3), and risky agent actions gated by human approval or restricted permissions (M4).

## Language & Communication

- Luôn giao tiếp và báo cáo kết quả bằng tiếng Việt.
- Giải thích các bước thực hiện, lỗi phát sinh và hướng xử lý bằng tiếng Việt dễ hiểu.
- Giữ nguyên tiếng Anh đối với source code, tên biến, tên hàm, tên file, câu lệnh Terminal và thuật ngữ
  kỹ thuật cần thiết.
- Khi hoàn thành công việc, báo cáo ngắn gọn bằng tiếng Việt gồm: việc đã làm, kết quả kiểm tra, lỗi còn
  tồn tại và bước tiếp theo.
- Không tự động chuyển sang tiếng Anh trừ khi người dùng yêu cầu.

## Working environment

- Development happens in ephemeral Claude Code cloud sessions. Nothing on the local disk persists:
  **commit and push every finished change** to a feature branch. Never rely on local DBs or `.env.local`.
- Never commit secrets. `.env*` is git-ignored except `.env.example`. No credentials in code, tests or docs.

## Commands

- `npm run check` — lint + typecheck + unit tests + build (run before every commit).
- `npm run test:db` — migrations + RLS tests on a disposable Postgres (never a real project).
- `BASE_URL=… npm run test:e2e` — browser smoke test against a running app.
- Local Supabase: `SUPABASE_INTERNAL_IMAGE_REGISTRY=docker.io npx supabase start -x studio,imgproxy,storage-api,edge-runtime,logflare,vector,realtime,postgres-meta,supavisor,mailpit`
  (start `dockerd` first in a cloud session; ghcr.io blobs are blocked by the proxy there).

## Next.js 16 specifics (differs from older training data)

- `src/proxy.ts` replaces `middleware.ts` (export `proxy`, Node runtime).
- `cacheComponents` is deliberately **off** (`next.config.ts`): pages render at request time.
- `params` / `searchParams` / `cookies()` / `headers()` are async. Use generated `PageProps<"/route">` types.
- Read `node_modules/next/dist/docs/` before using unfamiliar APIs.

## Architecture rules

- Data access goes through `src/lib/**` (server-only). Pages/actions call `requireUser()` from
  `src/lib/auth/dal.ts` first — Server Actions and Route Handlers are public endpoints.
- Use `createClient()` from `src/lib/supabase/server.ts` (acts as the user, RLS applies).
  **Do not use the service-role key** to bypass RLS; if elevated access is ever needed, use a narrowly
  scoped `SECURITY DEFINER` SQL function with explicit checks, and document it.
- Schema changes = new timestamped file in `supabase/migrations/` (never edit applied migrations), update
  `src/types/database.ts`, and add assertions to `tests/db/`. Every new table: RLS enabled + policies +
  revoke from `anon` unless it must be public.
- Validate all input with zod (`src/lib/validation`). Return generic error messages; never leak DB errors.
- Redirect targets from user input go through `safeRedirectPath()`.
- Never fake API responses, DB access or auth. Test doubles are allowed only inside unit tests.

## Milestone discipline

- M1 (done): foundation. M2: content data model. M3: AI agent tools (READ/CREATE/UPDATE).
  M4: approval workflow for risky actions. Do not start a later milestone's features early.
- Do not claim deployment works until the live URL has been tested (`/api/health` + e2e smoke test).

## Claude Code plugins

context-mode, ponytail, unslop, egm, humanizer, taste-skill and apple-design are commit-pinned in `.claude/settings.json` and load in cloud sessions and
GitHub `@claude` runs. Setup, runtime, security, update and rollback: `docs/CLAUDE_CLOUD_PLUGINS.md`.

- **context-mode** — send long logs, test/build output and large searches through it; print only the answer. It
  indexes output with no secret filter: never route `.env*`, keys, tokens, cookies, env dumps or personal data
  through it or any tool whose output it indexes; if that happens, run `ctx_purge` (scope `project`).
- **ponytail** — simplest working change, reuse existing code, no new dependency or abstraction unless required;
  never at the cost of security, validation, tests, error handling, backups or QC.
- **unslop** — polish existing UI (layout, typography, hierarchy, responsive); `gemini-frontend-design` for new
  screens; one design skill per task; keep branding, design system and business logic.
- **taste-skill** — `taste-skill:design-taste-frontend` for landing pages / new relevant frontend only; not for existing
  screens (unslop); one design skill per task; review notes in `docs/CLAUDE_CLOUD_PLUGINS.md`.
- **apple-design** — `apple-design:apple-design` only when the owner asks for an Apple HIG review; one design skill per
  task; keep branding and design system.
- **egm** — `/egm:egm-brainstorm`, `/egm:egm-draft`, `/egm:egm-review`, `/egm:egm-lite` for complex features,
  architecture, large refactors, PRDs and independent review; not for small changes.
- **humanizer** — on demand, for prose only (never code or data); keep source facts and meaning; dev tool, not
  app runtime.
- EGM artifact directory: docs/egm
- Never change this repo's Node version to make a plugin work. A plugin check passes only with real output.

## Spec Kit

GitHub Spec Kit (pinned 1.5.0, Claude skills `/speckit-*`) for new features: `docs/SPEC_KIT.md`. CLAUDE.md stays authoritative;
bootstrap on a runner with `bash scripts/speckit-bootstrap.sh`.

## Cross-session memory (agents)

Read `docs/agents/HANDOFF.md` first (rolling state, next action, permissions), then only the relevant sections of
`docs/agents/RUNBOOK.md` (verified commands, cloud/PG setup, CI triage) and `docs/agents/LESSONS_LEARNED.md`.
- Start: read HANDOFF; recheck `main` and open PRs; do not repeat setup/debug already recorded.
- End / at each checkpoint: update HANDOFF (and RUNBOOK/LESSONS only for new verified facts, no duplicates), commit and push
  early (before the ~60-request/session cap). Never record secrets or personal data; never invent a self-referential SHA.

### Integration discipline (mandatory)

- Start every milestone from the latest **green** `main`. Before an owner-authorized merge: verify the branch contains/syncs `main`,
  full CI is green, and migration/RLS/regression for CP04/05/06/legacy pass. After merge: full CI on `main` at the actual merge SHA.
- Next milestone only on green integrated `main`. Separate identity/principal ≠ separate repo. Merge ≠ deploy ≠ activation.
- Never push to `main`; never merge without explicit owner approval.

### Engineering Quality Gate

Tiers T0–T3, schema-aware fixture preflight (`scripts/eqg-fixture-lint.mjs`, `scripts/eqg-fixture-preflight.cjs`) and the PR evidence checklist: `docs/ops/ENGINEERING_QUALITY_GATE.md`. Advisory only; required CI is unchanged.

### Plugin selection and evidence (mandatory per task)

Pick only the plugins the task needs; no irrelevant calls. Architecture/design/PRD review → **egm** agents (real `Agent`
invocation, record findings). Long logs/large files → **context-mode** (filtered, non-sensitive). Any code/docs change →
**ponytail** (smallest change). UI-only → **unslop**; prose-only → **humanizer**. Record in HANDOFF which plugin ran and the
result, or why it was unavailable. Never claim use without actual output.

## AI Design Stack

Read `DESIGN.md` before any UI/design work. Two project-local skills are curated adapters Claude may select when relevant: `/stringers` (research), `/liquid-glass` (approved glass component). Apple HIG review uses the plugin skill `apple-design:apple-design`. One design skill per task; in a staged redesign each stage counts as its own task. Existing design system remains the baseline; selective glass is allowed on an explicitly approved design scope, never automatically on routine feature work. Preserve functionality and do not install dependencies, enable MCP, merge or deploy without separate authorization. Report skill use only from actual evidence.
