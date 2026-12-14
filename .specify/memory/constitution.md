# ContentPilot AI Constitution

`CLAUDE.md`, `AGENTS.md` and `docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md` stay authoritative. This file only
summarises the non-negotiables that every spec, plan and task list must respect. On conflict, those files win.

## Core Principles

### I. Security first (Auth / RLS)
Every page, Server Action and Route Handler calls `requireUser()` first. Data access uses the user-scoped
Supabase client so RLS applies. No service-role key to bypass RLS. Every new table has RLS + policies; `anon`
is revoked unless public. Input is validated with zod; errors are generic and never leak DB details.

### II. Human control of risky actions
Exact-version Human Approval, time-bounded Auto Publish and the emergency stop are preserved. A spec may not
weaken them. No live RSS fetch, social post, production migration or deploy without explicit owner authorization.

### III. Tests are never weakened
New behaviour ships with tests (unit, and `tests/db/` for schema/RLS). Never delete, skip or loosen a test to
make a change pass. `npm run check` passes before every commit; migration/RLS tests run on a disposable DB only.

### IV. Smallest correct change
Reuse existing code and patterns. No new dependency or abstraction unless required. Schema changes are new
timestamped migrations (never edit applied ones) plus `src/types/database.ts`.

### V. Product integrity
Premium Sports SaaS UI, desktop and mobile, Light/Dark/System. No fabricated KPIs or fake API/DB/auth responses.
Old Content Studio is preserved.

### VI. Milestone and integration discipline
Work only inside the owner-authorized milestone/issue. Start from green `main`; one PR per task; never merge,
auto-merge or push to `main`. Merge is not deploy is not activation. Workflow/security files are changed only by
an owner-approved independent PR.

### VII. Traceability
Each spec records its issue, PR and acceptance criteria; each acceptance criterion maps to a test or CI/QC
evidence before the feature is called done.

## Governance
Amending this constitution needs an owner-approved PR that states the reason. Specs live in `specs/NNN-name/`.
Process details: `docs/SPEC_KIT.md`.

**Version**: 1.0.0 | **Ratified**: 2026-12-13 | **Last Amended**: 2026-12-13
