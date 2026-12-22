<!-- BEGIN:nextjs-agent-rules -->

## This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->

## Engineering Quality Gate

Before coding or pushing fixtures/schema/E2E changes, follow `docs/ops/ENGINEERING_QUALITY_GATE.md` (risk tiers, fixture preflight, evidence/UNRUN).


## Agent dispatch and checkpoint continuation (mandatory)

Applies to the coordinator (ChatGPT) and coding agents (Claude/Codex).

- **New task:** dispatch from its Issue only after checking the latest green base, open PRs, scope, authority and existing checkpoints. A GitHub Issue-triggered Claude Action may create and authorize a new session-specific branch.
- **Existing checkpoint:** if no PR exists, open a Draft PR from the verified checkpoint branch; dispatch follow-ups and fixes on that PR, not the original Issue. Record the PR number, exact head branch and checkpoint SHA in the handoff.
- **Before dispatch:** verify the Action's trigger, expected branch/push authority, base/head ancestry, current agent activity and existing constraints. Do not combine a required push to an old branch with a trigger that authorizes a new branch, or require an action that the session cannot perform. Do not concurrently edit an active agent's branch.
- **Before edits or push:** the coding agent must verify its actual authorized branch and that it contains the checkpoint. A PR trigger is not proof by itself. If mismatched, report the actual and expected refs and checkpoint SHA; the coordinator must resolve routing or explicitly authorize a single replacement branch preserving ancestry. Never silently fork, force-push, bypass restrictions or discard prior work.
- **QC:** run cheap relevant checks before expensive CI; keep Draft until the reviewed workflow/test scope is ready. Do not launch repeated long runs to diagnose a preflight problem. Required gates, owner approvals, and exact-SHA evidence remain mandatory; UNRUN is not PASS.
- **Incident reference:** CP #176, Claude run 51007834886 stopped without changes because an Issue follow-up required the previous branch while the push guard authorized a new session branch. Draft PR #178 anchors continuation to the original checkpoint. Do not repeat this dispatch pattern.
