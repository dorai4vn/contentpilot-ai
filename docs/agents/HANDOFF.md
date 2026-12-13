# HANDOFF (rolling — overwrite, do not append history)

Read first. Keep only the current state. Self-referential SHA is deliberately not recorded: use `git log -1` on the branch.

## Current milestone
CP07 Publishing Queue & Delivery Workers — **design only** (draft PR #120, issue #119). No code/migration/workflow.
CP06 stays **OFF** (#118). No merge, deploy or activation without owner GO.

## Prior code reference (CP06, #117)
- Merged: PR #117, branch `claude/issue-116-20261210-1741`, merge commit `30d1b718ce75da8cdae019d1d4c569e4340234fd` on `main`.
- Verified CI on main: https://github.com/dorai4vn/contentpilot-ai/actions/runs/49082205081 (success).
- Design PR base head (before this handoff commit): `cfb470c02fa3152c15ef39bcadf115873ca95829`, branch `claude/issue-119-20261213-0744`.

## Done
- CP07 design doc + A1 CR13 correction (`docs/architecture/CP07_...md`, product docs).
- Agent memory files (this folder) + CLAUDE.md pointer.

## Plugin evidence (this checkpoint)
- context-mode: `ctx_doctor` real run, v2.2.7 all PASS (only update WARN); `ctx_execute` used to filter 35 KB design doc/migrations.
- egm: `egm:egm-codebase-details` real run (read-only, findings in chat) → fixed in §1.3 (no `variant_revision_id` column; FK is `(workspace_id,hub_id,variant_id,revision)`) and §5.2/D-3 (`can_run_news` is an identity table check, dedicated function needs own private table + distinct auth user). `egm:egm-design` real run: 4 blockers (H1 chỉ kiểm lúc enqueue; định danh/grant D-3 mâu thuẫn; `lease_token` lộ qua RLS select; zombie gửi sau hết lease) + 5 major → added as CP07 §3.3 (requirements, not yet implemented; major items need explicit state-transition table at implement time). Reviewer did not read PRODUCT_ROADMAP.md.
- ponytail: docs-only minimal edits. unslop/humanizer: not used (no UI/prose task).

## Remaining / open
- OPEN: PR #120 CI run 49083716001 DB job fails in `tests/db/concurrency/cp06_result.sh` step 2b (see LESSONS L-01). Not fixed in this design PR.
- Independent coordinator QC of CP07 design, then owner GO.

## Next action and permissions
- Owner decides how to fix L-01 (separate CP06 task; design PR must not touch CP06 code or weaken tests).
- Allowed in design PR: docs only. Forbidden: merge, auto-merge, push to main, Production, workflow/security/Vercel/Supabase changes, live RSS, social posts.
