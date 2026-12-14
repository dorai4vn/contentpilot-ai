# HANDOFF (rolling — overwrite, do not append history)

Read first. Keep only the current state. Self-referential SHA is deliberately not recorded: use `git log -1` on the branch.

## Current milestone
CP07 Publishing Queue & Delivery Workers — **design only** (draft PR #120, issue #119). No code/migration/workflow.
CP06 stays **OFF** (#118). No merge, deploy or activation without owner GO.

## Prior code reference (CP06, #117)
- Merged: PR #117, branch `claude/issue-116-20261210-1741`, merge commit `30d1b718ce75da8cdae019d1d4c569e4340234fd` on `main`.
- Verified CI on main: https://github.com/dorai4vn/contentpilot-ai/actions/runs/49082205081 (success).
- Design PR branch `claude/issue-119-20261213-0744`; final-QC input head `eed3aaaffabe4bbbe3366051faa2947672bc4bc1` (CI 49084662984, both jobs PASS per owner).

## Done
- CP07 design doc + A1 CR13 correction; agent memory files + CLAUDE.md pointer/plugin routine.
- Final consolidated design pass: D-3 **closed** (owner-approved: dedicated delivery identity, private registry, distinct principal, least-privilege, no service-role, no credential provisioning). §3.3 findings are now normative (N-H1 lock order for all RPCs, N-ID, N-LS private `pq_leases`, N-ZB, N-RL, N-TB tombstone+lock), §2.1 full transition table, §3.0 per-RPC principal table, composite FKs (attempts/DLQ/supersede), ACs N-12..N-18, C-3b/C-8/C-9/C-10.
- Key rule (N-ZB): local timeout/lease expiry never proves non-delivery nor fences a paused zombie; `outcome_unknown` stays held; requeue only with positive conclusive evidence + no outstanding sender (or verified provider idempotency/fencing, currently [U]=absent), else `needs_manual`. CP08 must not add timeout auto-retry.

- Consistency pass (input head `64c128a`, CI 49086002577 2/2 PASS per owner): N-H1 claim = unlocked candidate read → settings → variants → buckets → deliveries `SKIP LOCKED` last (tokens only for locked rows); classifier: TLS/reset ⇒ `unknown`, only connect-fail retries, 429 retries only if `provider_429_rejects` (default off, [U]); N-ZB(c) = `E AND (S OR F)`, manager assertion is not E; sent tombstone never deleted for same-epoch resend (repost = new epoch, audit kept). CLAUDE.md/RUNBOOK integration-discipline rule added.

## Plugin evidence (this checkpoint)
- Consistency pass: docs-only edits by ponytail (minimal). egm/context-mode not re-run this pass (no new design surface; contradictions were owner-supplied and fixed in place). A Bash-run edit script was denied by the auto-mode classifier; edits done via Edit tool instead.
- egm: `egm:egm-design` real run on final doc: 0 blocker, 6 major, 2 minor → all applied (lock-order contradiction, tombstone race, variant↔story↔channel binding, per-RPC principal, `late_report` needs lease_token hash, pre-live classifier limited to 429/connect-fail; plus dead/needs_manual edge, XOR DLQ, generation-job AC).
- ponytail: docs-only, minimal edits. context-mode: doc read via offset/limit. humanizer/unslop: not used (no prose-polish/UI task).

## Remaining / open
- CP06.1 hotfix (issue #121, test+docs only, draft PR): `cp06_result.sh` 2b matcher made exact + both race orderings forced + negative control (LESSONS L-01). QC round 2 hardened `ordered()` harness (bounded waits, exact selection-lock checks, EXIT-trap cleanup; see L-01). Needs exact-head independent QC + green CI; owner authorizes coordinator merge; then verify CI on actual main SHA and resume CP07 from green main. Plugins: ponytail (minimal change), context-mode (filtered output). egm/unslop/humanizer not used (test/docs only).
- Design verdict: no known design blocker remains. Unverified [U] gates remain for activation (provider rate limits, idempotency/lookup, worker runtime, principal provisioning, delivery-worker credential-read RPC, `cv_variants` unique for variant↔story↔channel FK).
- Needs independent coordinator QC, then owner GO for implement step (1).

## Next action and permissions
- Allowed in design PR: docs only. Forbidden: merge, auto-merge, push to main, Production, workflow/security/Vercel/Supabase changes, live RSS, social posts.

## Spec Kit (issue #125, infra PR)
- Spec Kit 1.5.0 pinned (commit 5e68835…), Claude skills + `.specify/` committed; see `docs/SPEC_KIT.md`, `scripts/speckit-bootstrap.sh`. Gate checked: main b14675c CI run 49112879224 2/2 PASS. Plugins: ponytail only. No workflow edits.
