# LESSONS LEARNED

Entry: symptom · cause (verified vs hypothesis) · fix (tested?) · evidence · status. Check for an existing entry before adding.

## L-01 — `cp06_result.sh` 2b fails with `stale_round` — **FIXED (test only, CP06.1 / issue #121)**
- Symptom: PR #120 CI run 49083716001 (head cfb470c), job 150984261208: `ASSERTION FAILED: round may only refuse cleanly, got: ERROR:  stale_round`; green on main run 49082205081.
- Verified cause: `record_differentiation_round` (`20261212140000_cp06_rights_final_gates.sql:62`) raises `stale_round` (CP617) when the set hash changed. psql default output is `ERROR:  stale_round` (no SQLSTATE), so the old allowlist (`CP620|selection_not_ready|CP617|Verdicts do not match`) never matched it. Reproduced the mismatch: old pattern on `ERROR:  stale_round` => 0 matches. It is the legitimate clean refusal when the racing settlement commits first (nothing written). No runtime defect; CP06 runtime/migrations untouched.
- Fix (test only): exact matcher on psql `VERBOSITY=verbose` first line (`ERROR:  CP620: selection_not_ready` or `ERROR:  CP617: stale_round`); `Verdicts do not match` and bare `CP617` dropped. Both orderings now forced deterministically (helper session holds the selection advisory lock, first session queues, then second, FIFO, then release): 2c round first => CP620, 2d result first => CP617 stale_round; each asserts settlement ok, one revision, no deadlock/timeout, refused round wrote nothing. 2e negative control: synthetic (CP614, deadlock, swapped code/message pairs, `stale_round_x`) and a real `CP617 Round out of order` are rejected. Fixture: 6 channels/batches, `max_in_flight=6` (default cap 4), ledger consumed 9000. All existing assertions kept.
- Evidence: PG17 disposable (`postgres:17`, `CP06_REQUIRE_PG=1`) `scripts/test-db.sh` passed with 2b/2c/2d/2e ok. Independent CI/QC on the exact PR head: see PR.

## L-02 — CP06 PG tests must not silently skip
- Verified: CI sets `CP06_REQUIRE_PG=1` with `postgres:17`. Source: `.github/workflows/ci.yml`. Status: closed (documented in RUNBOOK).
