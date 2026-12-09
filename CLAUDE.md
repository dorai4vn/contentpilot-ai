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

## Claude Code plugins (cloud sessions + GitHub @claude)

Project plugins are declared in `.claude/settings.json` (commit-pinned marketplaces: ponytail, unslop@heydamir,
egm). In cloud sessions context-mode comes from the claude.ai account plugin sync — do not add a second copy; in the
GitHub `@claude` workflow all four are installed from the same pins by `.claude/cloud/github-prepare.sh`. Runtime,
health check and rollback: `docs/CLAUDE_CLOUD_PLUGINS.md`. Superpowers, Playwright and the existing skills stay as they are.

- **context-mode** — use `ctx_execute` / `ctx_batch` / `ctx_search` for long terminal, test, build and log output and
  for codebase searches that would print more than ~20 lines; print only the answer. It indexes output on disk with no
  secret filter, so never pass `.env*`, keys, tokens, cookies, `env`/`printenv` output or personal data through it or
  through any tool whose output it indexes; run `ctx_purge` (scope `session`) if that happens. If `ctx_doctor` fails
  on Node, run `bash .claude/cloud/setup.sh status` (cloud) — never change this repo's Node version to fix the
  plugin. In GitHub runs only `ctx_search`, `ctx_stats` and `ctx_doctor` are allowed: `ctx_execute`/`ctx_batch`
  would bypass the workflow's Bash allowlist, so use the allowed Bash commands there.
- **ponytail** — default to the simplest working change: reuse existing code, stdlib/framework first, no new
  dependency or abstraction unless required. It never overrides security, validation, tests, error handling, backups,
  migrations discipline or the QC steps in this file. It is not injected into `egm:*` reviewer agents.
- **unslop** (`unslop:unslop`, heydamir) — use for UI/UX, layout, typography, visual hierarchy and responsive polish.
  Pick one design skill per task: unslop for de-slopping/polishing existing screens, `gemini-frontend-design` for
  new screens; `frontend-design` only when neither fits. Keep branding, the design system, copy meaning and
  business logic unchanged.
- **Elephant-Goldfish (egm)** — for complex features, architecture, large refactors, PRDs and independent technical
  review: `/egm:egm-brainstorm`, `/egm:egm-draft`, `/egm:egm-review` (`/egm:egm-lite` for a quick pass). Not needed for
  small changes. EGM skills are slash commands only (not the Skill tool).
- EGM artifact directory: docs/egm
- A plugin check is PASS only with real command/tool output as evidence, never because a file or manifest exists.
