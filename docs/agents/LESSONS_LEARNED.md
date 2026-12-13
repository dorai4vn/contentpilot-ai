# LESSONS LEARNED

Entry: symptom · cause (verified vs hypothesis) · fix (tested?) · evidence · status. Check for an existing entry before adding.

## L-01 — `cp06_result.sh` 2b fails with `stale_round` — **OPEN**
- Symptom: PR #120 CI run 49083716001 (head cfb470c), job "Migrations + RLS tests" (150984261208):
  `ASSERTION FAILED: round may only refuse cleanly, got: ERROR:  stale_round`. The same suite was green on main run 49082205081 (30d1b71). The PR changes only docs.
- Verified (read-only): the assertion is `tests/db/concurrency/cp06_result.sh:122`; its allowlist is `CP620|selection_not_ready|CP617|Verdicts do not match`.
  `record_differentiation_round` (`supabase/migrations/20261212140000_cp06_rights_final_gates.sql:62`) raises `stale_round` with errcode CP617 when the set hash differs.
  psql prints only the message (`ERROR:  stale_round`), not the SQLSTATE, so the `CP617` alternative never matches and `stale_round` is not in the list.
- Hypothesis (NOT verified by re-run): the racing settlement (`rec 3`) commits a revision between `H0` being read and the round's hash check, so the hash legitimately changes and the refusal is a clean one; timing makes it intermittent (passed on main).
- Fix: not applied. Likely add `stale_round` to the allowlist (the refusal is clean, nothing written) — needs owner approval in a CP06 task; must not weaken the other assertions (settlement intact, no deadlock, one revision).
- Open gaps: no re-run done; flake rate unknown; not confirmed that the test was green deterministically on main.

## L-02 — CP06 PG tests must not silently skip
- Verified: CI sets `CP06_REQUIRE_PG=1` with `postgres:17`. Source: `.github/workflows/ci.yml`. Status: closed (documented in RUNBOOK).
