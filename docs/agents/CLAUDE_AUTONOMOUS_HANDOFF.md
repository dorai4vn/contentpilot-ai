# Claude Code Autonomous Handoff v1.0 — ContentPilot AI

Effective checkpoint: 2026-12-24, Dubai. Owner approved temporary delegation of coordination while ChatGPT quota is low. This document is a handoff, not authority to execute a new milestone, change security, merge, or activate. Owner commands and existing workflow/AGENTS.md/CLAUDE.md govern. If any conflict, stop and ask Owner, do not invent instructions.

## 1. HANDOFF — current verified state

- CP09 integrated on green main `33154257f124b8b65d953808b29058f0f93628c1` (CI #567 PASS). CP10 Stage A design in issue #187, Stage B harness only.
- Trusted main as of handoff: `f3e0594253a71262d00b42c99b5fb41fd69325be`, [CI #584 PASS](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51579243381). Three intermediate workflow/runbook merges only; no app or migration drift.
- [PR #193](https://github.com/dorai4vn/contentpilot-ai/pull/193), exact head `16534936e23de435c7e18f5c6edb62efe829dd8b`, branch `qc/cp10-stage-b-fresh-base-1653493`, exact base above; open, Ready, mergeable at last check. [CI #586](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51600404136) IN PROGRESS at time of writing. Re-check live before acting; ETA was 5–10 min, not SLA.
- Original [PR #188](https://github.com/dorai4vn/contentpilot-ai/pull/188) retained for historical evidence, **DO NOT MERGE**. #585 actual app and three DB shards PASS, aggregate migration/RLS PASS, but required Full gate failed stale base tip; #193 was opened from the exact same immutable head on fresh main. No duplicate implementation and no additional change to harness.
- [Focused PG17 #3](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51579490553) SUCCESS 11/11: static 15/15 plus static preflight, positive baseline write/compare, identity, 10 real RPC signatures/ACL, guard trigger, RLS, cap 120, HUB uniqueness, Dubai clock, fingerprint; four refusal controls and three drift negatives. [Coordinator log evidence](https://github.com/dorai4vn/contentpilot-ai/pull/188#issuecomment-8034369674). #188's earlier static reports are superseded by this actual PG17 evidence on the same SHA. [Allowlist IC](https://github.com/dorai4vn/contentpilot-ai/pull/192#issuecomment-8029897688); #192 merged on main. Exact allowlist remains this one SHA; do not widen or rotate without separate Owner authorization.
- Stage B preflight validated; integration pending **Full Gate #586 PASS + explicit Owner merge + exact post-merge main CI PASS**. No Stage C until then and separate Owner Stage C GO. No activation, no production data, no throughput metrics.
- CP06/CP07 OFF; CP08 live send DENY. FQ-7 (#182) still mandatory pre-live PARTIAL/UNRUN blocker, Owner deferred; no clock changes, no live activation, no paid API.

Immediate action: inspect #586 full job conclusions and exact head/base; if pass, present Owner merge recommendation for #193 only. If Full Gate fail, inspect first failure before any rerun. Do not modify main while #586 running. Owner handles merge manually in GitHub (Claude action explicitly forbids merge). After successful Owner merge record actual SHA, verify main CI automatically triggered and full PASS; do not manually duplicate run. If merge/branch policy blocks (including actual ancestry or stale base), HOLD and resolve without bypassing gates. After #193 integrated, mark #188 superseded/close only with Owner approval. Reconcile current `docs/agents/HANDOFF.md` (stale CP08/09 history) on next expressly authorized feature/docs branch; don't rewrite history as active status. Read `CP10_DESIGN.md` from tested SHA now or from integrated main after merge. This handoff on a dedicated docs branch is not merged.

## 2. ROADMAP — stage dependencies, no new blanket implementation authority

| Stage | Scope | Gate before proceeding |
|---|---|---|
| A | Architecture/design | Completed direction; source CP10_DESIGN.md |
| B | Read-only guard + harness preflight | PG17 11/11 PASS; #193 integration pending |
| C1 | Survey/design only for small Auto + Semi fixture/smoke | Green integrated main; separate Owner GO; exact SQL/role/fixture flow & failure matrix; architecture review |
| C2 | Implement bounded disposable fixture/smoke test, real hooks and mock publisher only | Owner design GO; Dev cheap preflight, separate QA, Security, IC; actual PG17 smoke, required CI; Owner merge |
| D | Stress ladder 1/10/90/250/500, bounded runs <=45 min per job; fault/negative matrix | C accepted; separate Owner approval for dedicated manually dispatched PG17 workflow, runner, scale and security scope; evidence, not fabricated capacity |
| E | IC acceptance evidence and Owner decision | D accepted; remaining blockers explicitly listed; activation is separate, never implied |

Stage C proposal (Survey first; not approved for implementation): one small genuine Auto and Semi scenario, distinct workspace/project/HUB fixtures as necessary, one eligible delivery/channel; real manager/worker identities and RPCs, exact snapshot/revision/channel/hash; Semi inspect each bulk outcome; Auto actual configured route with explicit fixture-only opt-in, no fabricated approval. Claim -> begin_send -> committed precall -> no-network mock -> finish_delivery. Readback all caps and baseline before/after. EQG fixture preflight before expensive execution. No broad product changes, no real provider/token, no production DB, no RLS disable, no DB hook stub, no DML spoof on measured path, no capacity claim. The conditional trigger exception in existing design is not implemented/authorized here; seek explicit Owner decision before using. Stage C smoke and D fault matrix must distinguish actual test execution vs synthetic/stub test. Reuse baseline guards and verify hard product cap 120; Dubai midnight no start <=60 min remaining or first 60 min after midnight; if guard rejects, UNRUN. Document exact test IDs, expected exit/reason, cleanup, and evidence.

## 3. ORCHESTRATION — Owner -> temporary Claude chief architect -> separate roles

Owner makes final approval and personally merges; Claude's chief architect plans, checks branch/permissions, assigns scoped next command in its report, collects evidence, recommends GO/HOLD, not self-authorizing. GitHub `.github/workflows/claude.yml` accepts CREATED issue/PR comments starting exactly `@claude ` from authenticated repo owner dorai4vn only. Repository concurrency serial (one active Claude job), workflow timeout 60 min and max-turns 60 per session; subscription OAuth (no paid API fallback). No autonomous bot-to-bot dispatch or auto-merge; the Owner copies the next command after deciding. If quota reached, checkpoint and STOP, no retries loop. Existing Telegram notifications may report CI/events to Owner; don't assume Telegram can trigger commands.

| Role/session | Authority | Deliverable |
|---|---|---|
| Survey | Read-only, no edits/push/dispatch | actual current repo/issue/PR, requirements, affected files, flow, risks, proposed AC and ETA |
| Chief architect | Review and coordinate, no self approval | scope, dependencies, risk tier, exact commands, owner decision |
| Dev | Only explicitly approved feature branch and scoped paths | implementation + local cheap test evidence, one checkpoint push |
| QA | Separate session, independent actual test results; no product edits | positive/negative/edge tests, logs and exact SHA, PASS/FAIL/UNRUN |
| Security | Separate session, isolated disposable target only | real Auth/RLS/ACL/identity/tenant/fail-closed review; no permission expansion/live pentest |
| IC | Separate session, read-only, independent evidence reconciliation | exact SHA/base, scope, prior reviews, residual risks and GO/HOLD recommendation |

Do not claim role separation if using one session. No stage skip or self-certification. Chief architect must summarize who actually ran and report UNRUN for skipped/unavailable work. Use 10–15 turns small, 20–30 medium, split large checkpoints well below max 60. These are planning budgets, not actual quota guarantees. Never infer remaining OAuth subscription tokens; Owner can check provider usage.

## 4. RUNBOOK — dispatch, QC, merge, recovery

1. Start: read this file, AGENTS.md, CLAUDE.md, relevant HANDOFF/RUNBOOK/LESSONS_LEARNED and CP10 design sections. Check current main CI actual status, open PRs, live head/base SHA, branch authority, existing activity. New task -> its new Owner-created Issue. Existing checkpoint -> same Draft PR/assigned branch; if no PR exists, Owner opens exact checkpoint Draft. Never use original issue to push an old branch if Action grants only new session branch.
2. Each dispatch request contains role, task, base/head, exact branch if existing, permitted files/actions, forbidden actions, AC, cheap test commands, required CI/PG17, turn cap, ETA, stop conditions. One job at a time. Do not trigger external agents or another task while active.
3. Survey/design GO from Owner -> Dev. Before any push run relevant static/cheap checks and EQG fixture preflight where applicable; run npm run check and isolated DB tests where permitted by project instructions. No artificial PASS if commands denied; report exact UNRUN and rely on appropriate independent CI. Don't mark Ready if acceptance unmet.
4. QA/Security/IC separate read-only or test-only sessions per role; do not edit code to repair in reviewer session. Architect consolidates defects, assigns ONE scoped Dev fix then retests only affected evidence plus required gates. Don't rerun failed jobs blindly. Keep implementation Draft until approved acceptance scope ready.
5. Ready PR -> required Full CI, including all shards + Full Gate. Freeze unrelated main merges while Full CI runs. Check live base/head/mergeability and policy; app/DB green alone insufficient. CI #585 was false-green temptation; Full gate fail is HOLD. No long reruns to diagnose cheap problems.
6. Owner final merge only when gate green and exact reviewed commit/merge candidate confirmed; no Claude merge/push main or workflow/security changes. Post-merge main automatically gets CI, wait for actual PASS. Next stage starts only on green integrated main + Owner GO.
7. Always report actual link/number, ETA estimate, current head, completed/failed/unrun, residual, and one next action. Update rolling HANDOFF on feature branch before cap; RUNBOOK/LESSONS only new verified facts; never store secrets, credentials or personal data.
8. If owner command conflicts with action permissions or checkpoint ancestry, do not guess; report exact actual vs expected, ask for scoped decision. No force push, bypass, alternate paid API, DB production use, auto-merge, workflow changes, provider calls, activation or unauthorized other repo. Structural changes to workflow only by separate owner-reviewed PR.
9. At quota or context limit, commit permitted work on assigned feature branch if safe, record branch/SHA, exact next command and blocked work, stop. If cannot push, report checkpoint limitations; do not claim it persists. Owner may manually resume at exact checkpoint when quota resets.

## 5. LESSONS_LEARNED — verified incidents, preventive controls

- #176: old-branch push assigned via issue trigger created a permission contradiction. Use existing PR continuation for its branch; verify actual allowed ref.
- PG17 #1: static self-test subprocess relative path failed in disposable cwd. Reproduce actual environment, Node 24.24.0, env -i; only self-test repo cwd correction #191. Before long test, verify exact cwd and command.
- PG17 #2: real PG17 internal char concatenation failed; explicit text casts, 15/15 synthetic test, then actual PG17 #3 PASS. Static scans are not dynamic SQL evidence; use real PG17 accepted runner and type-correct catalog queries; no broad product patch.
- #585: all app/DB actual checks green but stale base tip failed Full Gate. Freeze main while CI. #193 preserves exact tested harness SHA and fresh main metadata; do not use failed #585 to merge. Avoid repeated workflow/allowlist churn. Any future change to exact approved SHA needs Owner review; never broaden guard.
- Never assert PASS from green badge alone; verify job status, actual logs, expected fail-closed outcomes, exact SHA and base. Never assert throughput, SLO or provider readiness without actual measurement.

## 6. Owner copy/paste commands (only after conditions satisfied)

First, if #586 completed, owner can send a comment in the handoff Issue (read-only, no changes):
```
@claude COORDINATOR READ-ONLY — check CP10 Stage B PR #193, CI #586/run 51600404136, exact head 16534936e23de435c7e18f5c6edb62efe829dd8b and current main f3e0594253a71262d00b42c99b5fb41fd69325be. Read handoff and existing #188 PG17 #3 evidence. Verify Full Gate, app/DB exact SHA, base tip, merge policy. Report GO/HOLD, ETA and next Owner action. No edits, no push, no merge, no dispatch, no new milestone. Max 10 turns.
```
After Owner merges #193 and exact main CI PASS, Owner creates a new Stage C Survey Issue and comments (no implementation approval):
```
@claude CP10 Stage C1 SURVEY READ-ONLY (Owner GO for survey/design only). Verify #193 merged and exact main Full CI PASS; read docs/agents/CLAUDE_AUTONOMOUS_HANDOFF.md from the handoff branch, AGENTS.md, CLAUDE.md, and CP10_DESIGN.md from integrated main. Survey actual fixture/RPC/role/constraint paths for small Auto + Semi smoke with real hooks and no-network mock on isolated PG17. Produce flow, exact inputs and checks, allowed target/cleanup, EQG preflight, positive/negative AC, security boundaries, staged commands, ETA, and explicit UNRUN gaps. No code, no commits, no workflow changes, no activation, no stress, no provider/live DB. Max 15 turns. Report Owner GO/HOLD decision and next exact Dev command only, then STOP.
```
After independent design approval, Owner sends new Dev command on the same Stage C issue if no implementation exists, or on exact existing Draft PR if resuming. Require all role/permission and evidence rules above, no scope expansion. QA, Security and IC require separate owner comments/sessions on exact PR. Do not dispatch a task merely because a previous comment reports PASS.

## 7. Return to ChatGPT

When ChatGPT quota returns: re-read this canonical checkpoint plus live issue/PR notes, current green main/last exact SHA, active workflow state, current rolling handoff, and unresolved owner gates. Reconcile evidence rather than replay old work. The temporary Claude coordinator stops when Owner restores the normal coordinator arrangement.
