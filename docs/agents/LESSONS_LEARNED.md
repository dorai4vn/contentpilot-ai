# LESSONS LEARNED

Entry: symptom · cause (verified vs hypothesis) · fix (tested?) · evidence · status. Check for an existing entry before adding.

## L-01 — `cp06_result.sh` 2b fails with `stale_round` — **FIXED (test only, CP06.1 / issue #121)**
- Symptom: PR #120 CI run 49083716001 (head cfb470c), job 150984261208: `ASSERTION FAILED: round may only refuse cleanly, got: ERROR:  stale_round`; green on main run 49082205081.
- Verified cause: `record_differentiation_round` (`20261212140000_cp06_rights_final_gates.sql:62`) raises `stale_round` (CP617) when the set hash changed. psql default output is `ERROR:  stale_round` (no SQLSTATE), so the old allowlist (`CP620|selection_not_ready|CP617|Verdicts do not match`) never matched it. Reproduced the mismatch: old pattern on `ERROR:  stale_round` => 0 matches. It is the legitimate clean refusal when the racing settlement commits first (nothing written). No runtime defect; CP06 runtime/migrations untouched.
- Fix (test only): exact matcher on psql `VERBOSITY=verbose` first line (`ERROR:  CP620: selection_not_ready` or `ERROR:  CP617: stale_round`); `Verdicts do not match` and bare `CP617` dropped. Both orderings now forced deterministically (helper session holds the selection advisory lock, first session queues, then second, FIFO, then release): 2c round first => CP620, 2d result first => CP617 stale_round; each asserts settlement ok, one revision, no deadlock/timeout, refused round wrote nothing. 2e negative control: synthetic (CP614, deadlock, swapped code/message pairs, `stale_round_x`) and a real `CP617 Round out of order` are rejected. Fixture: 6 channels/batches, `max_in_flight=6` (default cap 4), ledger consumed 9000. All existing assertions kept.
- QC round 2 (harness only, `ordered()`): holder wait bounded (60s) with explicit readiness failure; private `mktemp -d` dir and unique `application_name` per run/session; lock checks match the exact selection key (`pg_locks` classid/objid/objsubid of `hashtextextended('cv_selection:<sel>',0)`, holder pid via application_name) instead of counting all advisory locks; DB polls bounded (statement_timeout 5s, 15s loops); holder exit status verified; EXIT trap always releases the holder, terminates only this run's sessions, reaps children, proves 0 lingering. `C69_FORCE_FAIL=1` is the negative test hook (fails after the holder starts). Local disposable PG18 (no PG17 binaries here; `CP06_REQUIRE_PG=1`, migrations + 99h0 fixture wrappers, `cp06_result.sh` only): normal run rc=0 with 2b/2c/2d/2e/3 ok; forced failure rc=1 with 0 lingering sessions, 0 advisory locks, 0 temp dirs. Full-suite PG17 proof = CI on the PR head.
- Evidence: PG17 disposable (`postgres:17`, `CP06_REQUIRE_PG=1`) `scripts/test-db.sh` passed with 2b/2c/2d/2e ok. Independent CI/QC on the exact PR head: see PR.

## L-02 — CP06 PG tests must not silently skip
- Verified: CI sets `CP06_REQUIRE_PG=1` with `postgres:17`. Source: `.github/workflows/ci.yml`. Status: closed (documented in RUNBOOK).

## L-03 — local PG18 vs CI PG17 differences (verified)
- PL/pgSQL: a `CASE ... WHEN ... THEN` inside `IF <expr> THEN` ends the expression at the first `THEN` (syntax error at end of input); compute it into a variable first (hit in `pq_config_guard`).
- `ON DELETE RESTRICT` violation is SQLSTATE 23503 on PG17 (CI) but 23001 on PG18: `tests/db/20_content_management.sql` fails locally on PG18 even on `main`. CP07 delete-restrict assertions accept both. Status: documented; CI PG17 is authoritative.

## L-04 — fixture ID namespace must be unique across the whole `tests/db` suite
- Suites share one DB and fixed IDs (`c0X…` workspace, `…0cXX0N` users, `cXX-n@example.test` emails). CP07 reused `c07` already used by `99k` → duplicate `auth.users_pkey` in CI. Before adding a suite: `grep` the new prefix across `tests/db`; used so far: c05–c0f, c30, c31, cd4, ce4, cf4, c7a (CP07). Never mask with ON CONFLICT.
