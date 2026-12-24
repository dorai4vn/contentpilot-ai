# CP10 Stage B — focused PG17 preflight workflow (runbook, issue #189)

Workflow: `.github/workflows/cp10-preflight-pg17.yml` (applied by Coordinator to dedicated Draft PR #190; not active on main until Owner-approved merge). Reviewed proposal retained in commit `83d982df06e4e71a8b6ea0113b9d6e5a6c2759ee`; active YAML is identical from `name:` onward. No merge without Owner. PR #188 stays Draft.

## Controls
- `workflow_dispatch` only, from `refs/heads/main`; actor + triggering actor `dorai4vn`, actor id `359064900`; checked in job `if` and re-checked in step 1.
- Inputs `pr_number` + 40-hex `sha` pass through `env` only; `sha` must be in `APPROVED_SHAS` (initially `d570b5d98bffbb1fd7f2fc409601e9fd54cae551`). Live `gh api` check BEFORE any checkout: open, base `main`, same-repo head, head SHA == input.
- Token: built-in `GITHUB_TOKEN`, `contents: read` + `pull-requests: read`, only in step 1; no repo secrets; `persist-credentials: false`; no caches; actions pinned to SHAs from `ci.yml`; GitHub-hosted runner; `timeout-minutes: 15`; no cancel.
- **Step order (S1)**: 1 metadata -> 2 trusted checkout (`ref: github.sha`) -> 3 setup-node -> 4 sudo/apt signed PGDG PG17 (last privileged step) -> 5 PR checkout (no code runs) -> 6 SHA/`diff -r` verification with trusted tools -> 7 final step, the only one that runs PR code. No sudo and no trusted action after step 7 except the runner's built-in post-job cleanup.
- PR code (`tests/cp10/*`) runs only via `env -i` with absolute `node` and `/usr/lib/postgresql/17/bin` in `PATH`, `HOME` in a 0700 temp dir; no `GITHUB_*`, token or credentials. **`env -i` is not a sandbox** (same-user, runner has sudo): the controls are the exact approved SHA, same-repo/live-head check and the ephemeral runner.
- Shim + migrations come from trusted main; `diff` fails if the PR's differ. The RPC under test (`public.cp08_request_approval(uuid, integer)`) is hardcoded and grepped in the trusted migration, never imported from PR code (S2).
- Output of ALL PR code (self-tests, static, preflight) is printed between `::stop-commands::<fresh 128-bit random>` and its resume token, so it cannot issue workflow commands; it never goes to the summary (S3).
- Cluster: fresh `initdb`, socket only (`listen_addresses=''`, socket dir 0700, `unix_socket_permissions=0700`), no tunnel/remote DB, trusted `psql`/`initdb`/`pg_ctl` also under `env -i`. Bootstrap = `scripts/test-db.sh` (schema reset, shim, all migrations, no `before_*` hooks) in the same database `cp10_pf1`.
- Final step has NO `-e` (`shell: bash --noprofile --norc {0}`): every setup command (mktemp, mkdir, initdb, pg_ctl, psql, migrations, marker, clone/mutation/drop, sha256sum, cleanup) is checked with `die` (exit 1, summary FAIL). Expected negative exits are captured, not trapped. Cleanup failure turns a green run red.

## Test matrix (11 cases; `UNRUN` != PASS; PASS requires 11/11)
Each case: exact exit code AND a required anchored line AND every `FAIL`/`not ok` line must be in the allowed set. The first failed case stops the run (no later cases, no baseline hash).
| Case | DB | Exit | Required line / allowed FAIL lines |
|---|---|---|---|
| static `lib.test.mjs` (TAP) | none | 0 | `# fail 0` |
| `preflight.mjs --static` | none | 0 | `STATIC OK (no DB touched)` |
| positive `--write-baseline` | `cp10_pf1` | 0 | `PREFLIGHT PASS (read-only; fixtures/measurement UNRUN)`, no FAIL line; file non-empty |
| positive `--baseline` | `cp10_pf1` | 0 | same |
| write over existing baseline | `cp10_pf1` | 1 | `FAIL baseline_not_written:EEXIST` only; sha256 unchanged |
| malformed baseline `{"bad":1}` | `cp10_pf1` | 1 | `FAIL baseline_invalid:envelope_keys` only |
| wrong marker | `cp10_pf_nomark` | 2 | BOTH `FAIL identity:db_comment` (only allowed FAIL line) AND `UNRUN identity gate failed (db_comment): refusing to query product catalogs; nothing written`; no file written |
| forbidden env `PGPASSWORD=dummy` | `cp10_pf1` | 2 | `UNRUN refused target: forbidden_env:PGPASSWORD`; no file written |
| trigger disabled | clone, proof `tgenabled='D'` | 1 | `FAIL guard_trigger_enabled` only |
| RLS off on `cp08_approvals` | clone, proof `relrowsecurity=f` | 1 | `FAIL rls_enabled_core_tables` only |
| `grant execute ... cp08_request_approval(uuid, integer) to public` | clone, proof PUBLIC EXECUTE in `proacl` | 1 | exactly `FAIL rpc public.cp08_request_approval acl_pub,acl_anon,acl_service_role` (PUBLIC implies anon/service_role; authenticated is wanted true; `lib.mjs` `rpcProblems` order) and summary line `FAIL rpc public.cp08_request_approval` only |

Negatives run without `--baseline` so exactly one check fails (no second fingerprint line). Each mutation applies only to a throwaway clone (`TEMPLATE cp10_pf1`) and is proven by a catalog query before the harness runs; a failed clone/mutation/proof/drop is a setup FAIL, never a negative PASS.
Dubai clock guard (harness): exit 2 with `UNRUN clock midnight_guard|insufficient_remaining: N min to Dubai midnight` -> job exit 78 (UNRUN, red). No bypass.
Summary logs every case exit, verified/trusted SHAs and RESULT; no credentials.

## Static checks done (Claude session)
YAML parse, step order, `bash -n`, `shellcheck` (only SC2329 info for the trap function), and a stub run of the helpers (stop-commands wrapping, verdict, cleanup). `actionlint` not available. Workflow NOT executed; PG17 NOT provisioned.

## Not covered / UNRUN
Fixtures, stress, measurement, production, activation; PG16 refusal; real concurrency. The workflow itself has NOT been executed (needs main + dispatch).

## Review notes
- Coordinator verified the exact two-file harness correction `a0ffbc5b` → `d570b5d`: schema-qualified ordinary `date_part` replaces special `EXTRACT` syntax; Dubai clock guard unchanged, one synthetic regression added (Dev #999: 14/14 self-tests, lint/static PASS). Previous transcript expectations are unchanged; actual PG17 remains UNRUN.
- Harness `ACK` string is read from `tests/cp10/lib.mjs` at `d570b5d`; if it changes, update the workflow.
- If `main` advances with new migrations, the `diff -r` guard fails by design: re-approve a rebased SHA.

Offline check (synthetic transcripts, NOT PG17 evidence): `verdict()` was run against synthetic outputs derived from harness `a0ffbc5b` `preflight.mjs`/`lib.mjs` for positive, static, EEXIST, malformed, wrong marker, forbidden env, ACL/trigger/RLS and unexpected-line/wrong-exit cases; accept/reject results matched.

IC #1001 closure: the required ACL detail is still exact; the allowlist admits only that line and the no-suffix summary line. Coordinator ran the actual Bash `verdict()` against five synthetic transcripts: correct pair accepted; summary-only, extra failure, wrong exit and wrong ACL rejected (5/5). YAML parse passed. Real PG17 remains UNRUN.

## Focused run #1 — cwd correction
Run https://github.com/dorai4vn/contentpilot-ai/actions/runs/51536015583 (PR #188 head `d570b5d`) successfully provisioned PG17 and verified PR metadata, but stopped before cluster creation: 12/14 static self-tests passed. Tests 12 and 13 invoke `tests/cp10/preflight.mjs` relative to repo root; the runner executed them from `$WORK`. Reproduced locally with exact reviewed files, Node v24.24.0 and `env -i`: repo-root 14/14 exit 0, disposable cwd 12/14 exit 1. Coordinator patched the runner to set repo cwd only for the self-test (other calls still use disposable cwd); extracted actual patched helper under sanitized env now passes 14/14, static preflight exit 0 from disposable cwd, YAML parse and all shell syntax checks pass. No guard, permissions, harness SHA or DB behavior changes. Actual PG17 preflight remains UNRUN until a fresh focused run.
