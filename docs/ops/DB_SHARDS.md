# Full DB suite shards (issue #176) — owner-applied, NOT active

Status: code merged-ready as a Draft; the workflow change is `docs/ops/patches/ci-db-shards.patch` (the App cannot edit `.github/workflows`).
Apply: `git apply docs/ops/patches/ci-db-shards.patch`. Revert (fallback to sequential full suite): revert that one workflow commit; `scripts/test-db.sh` default `TEST_DB_SHARD=all` is unchanged.

- Shards (3 named jobs, own runner, own private PG17 cluster, own logs): A `cp08p4` = `concurrency/cp08_phase4_authorization.sh`; B `cp07q` = `concurrency/cp07_queue.sh`; C `rest` = every other concurrency script + `benchmark/cp07_bench.sh` + all `rollback/*.sh` (original order).
- Prefix (shim, migrations + hooks, `[1-9]*.sql`) is deliberately repeated in every shard. Coverage set = the 33 units on disk (`node scripts/test-db-manifest.mjs list all`), each exactly once; never hard-coded, new files fall into `rest`.
- Shard mode requires full mode and 200 rounds; invalid shard / fast+shard / lowered rounds exit 2. Evidence (`sha`, `count`, `hash`, ids) is written only after the shard passed and returned as a job output (no artifact, no overwrite).
- Aggregator `Migrations + RLS tests` (`needs` the 3 jobs, `always()`) runs `test-db-manifest.mjs gate`: all 3 results `success`, exact head SHA, rounds 200, exact id sets, count/hash; then sets `full_ran`. Full Gate unchanged.
- Status: baseline sequential ~52 min (#526/#529 logs); ~27 min is an ESTIMATE. Equivalence vs #533/#534 sequential logs (test-ID + `ok -` multiset, 200 rounds) is UNRUN until a real CI run; cross-script data dependency in `rest` (after removing cp07_queue/cp08p4) is unproven.
- Risk: the aggregator runs the PR's own manifest script (like shard jobs run the PR's tests); Full Gate/branch protection unchanged. Runner-minutes rise (~3 prefix rebuilds + 3 PG installs).

## Integrity rules (checkpoint 2)
- Inventory is explicit: every unit in `tests/db/{concurrency,benchmark,rollback}` must be listed in `NAMED`/`REST` of `scripts/test-db-manifest.mjs`. Unknown/new/renamed/removed/symlinked units and any non-`.sh` file other than audited `HELPERS` fail closed (counts are derived from disk, not hard-coded).
- Evidence: an ID is recorded only after its unit passed; the temp log is removed on exit; sharded mode rejects an external `TEST_DATABASE_URL` (each shard needs its own throwaway cluster), fast mode and `CP07_RACE_ROUNDS!=200`.
- Record binds PR head SHA (`HEAD_SHA`) and the actual checkout (`git rev-parse HEAD` must equal `CHECKOUT_SHA`=`github.sha`, the default PR merge checkout); the gate re-checks both (`EXPECTED_SHA`, `EXPECTED_CHECKOUT_SHA`).
- Fixture dependency review (static only, runtime UNRUN): cp07q/cp08p4/rest have no cross-script `bash`/`source`; `tests/db/lib` is not used by `.sh` units; scratch databases exist only in rollback units (rest); temp dirs are keyed by per-run id. Other units mention `cp07_queue.sh` only in comments; cp08_phase0_dr5 sets its own hub state. No direct cross-unit state dependency found; residual risk: implicit reliance on rows left by earlier sequential units cannot be excluded without the first real PG17 full run.
- PG17 equivalence and timing: UNRUN.
