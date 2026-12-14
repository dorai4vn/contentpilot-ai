# GitHub Spec Kit — engineering standard (issue #125)

Infrastructure only, not a product milestone. `CLAUDE.md`/`AGENTS.md` and existing architecture stay authoritative;
Spec Kit adds lightweight specs on top. Upstream: https://github.com/github/spec-kit

## Pinned version

| Item | Value |
|---|---|
| Specify CLI | `1.5.0` (tag `v1.5.0`, commit `5e688358d1b016b4ea9ff0c06d463e0a526bdecf`, released 2026-12-09) |
| Installer | `uv` `0.13.15`, install from the immutable **commit**, not the tag |
| Integration | `claude` → skills in `.claude/skills/speckit-*` (invoke as `/speckit-<name>`) |
| Constitution | `.specify/memory/constitution.md` (project-specific, points to CLAUDE.md) |

Committed assets: `.specify/` (templates, scripts, workflow, constitution) and `.claude/skills/speckit-*`.
`.claude/settings.json`, CLAUDE.md, AGENTS.md were **not** touched by `specify init`.

## Install (ephemeral runner / cloud session only)

```bash
bash scripts/speckit-bootstrap.sh          # installs uv + pinned specify, then verifies
bash scripts/speckit-bootstrap.sh --check  # verify only
```

Needs Python 3.11+. Nothing is installed on production servers. The CLI is only needed to (re)initialise or
upgrade; the committed skills work in Claude without it.

## Feature flow (new features / milestones)

1. `/speckit-constitution` — once (already done; amend only via owner-approved PR).
2. `/speckit-specify` → creates `specs/NNN-name/spec.md`. Header must link the issue, and later the PR.
3. `/speckit-clarify` — when requirements are ambiguous.
4. `/speckit-plan` — must cite existing architecture (Auth/RLS, migrations, `src/lib/**`).
5. `/speckit-tasks`, then `/speckit-analyze` (consistency report).
6. `/speckit-implement`, then `/speckit-converge`; repeat until `Converged`.
7. Independent CI/QC (`npm run check`, `npm run test:db`, PR CI) — unchanged gates, never replaced by Spec Kit.

Acceptance traceability: in `spec.md` list acceptance criteria `AC-n`; in the PR body table each `AC-n` → test
file / CI run URL. Done = every AC has evidence.

**Bug fix:** no full flow. Reference the issue, add a regression test, optionally a 5-line `specs/NNN-fix/spec.md`.
**Urgent hotfix:** existing hotfix process unchanged; write the spec retroactively in the follow-up PR.
Existing specs/docs/approved decisions (e.g. `docs/*CP0x*`, design PRs) are not rewritten; migrate only when touched.

## Constraints

- Plain `git` workflow of this repo applies: Spec Kit's optional git/branch-creating extension is not used; branches
  are created by the Claude workflow per issue.
- No paid API, no secrets: Spec Kit skills run inside the existing Claude session.
- Specs contain no secrets or personal data.

## Upgrade / rollback

Upgrade: review upstream release notes, set `SPECKIT_VERSION`/`SPECKIT_COMMIT` in `scripts/speckit-bootstrap.sh`,
run it, then `specify init --here --force --integration claude`, review `git diff` (keep our constitution and
CLAUDE.md untouched), open a PR. Rollback: `git revert` that PR (assets and pin are in the same commit) and rerun
`bootstrap`. Full removal: delete `.specify/`, `.claude/skills/speckit-*`, `scripts/speckit-bootstrap.sh`, this doc.

## New-project checklist (Build App onboarding)

- [ ] Copy `scripts/speckit-bootstrap.sh` (pin kept), run it on the cloud runner.
- [ ] `specify init --here --integration claude` in the new repo; confirm CLAUDE.md/settings not overwritten.
- [ ] Run `/speckit-constitution` with the project's non-negotiables (security, tests, approvals, milestones).
- [ ] Create `specs/` and require issue/PR links + AC table per feature.
- [ ] Add the pointer to CLAUDE.md; commit constitution + assets in the onboarding PR.

## Runner wiring — handoff (not done here)

No workflow edit is needed: skills are committed, and the bootstrap runs on demand. Optional CI guard for the owner/
ChatGPT to propose in an independent PR (workflow edits are forbidden for this job): add a step
`bash scripts/speckit-bootstrap.sh --check` after `actions/setup-node` in `.github/workflows/ci.yml` (needs
`uv` — run the full bootstrap, ~20 s). Not required for merge.

## Verification evidence (cloud runner, 2026-12-13)

Fresh `uv tool uninstall` → `--check` fails (rc 1) → bootstrap installs `specify 1.5.0` from the pinned commit →
`--check` rc 0; `specify init` listed 9 skills (constitution, specify, clarify, plan, tasks, analyze, checklist,
implement, converge). This ran on the issue-#125 runner, i.e. the same kind of ephemeral runner as future jobs.
Fresh-session reproducibility is confirmed only after PR CI/next session re-runs it.
