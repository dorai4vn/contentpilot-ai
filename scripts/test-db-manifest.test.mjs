import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cpSync, mkdtempSync, rmSync, symlinkSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { listUnits, partition, buildRecord, gate, hashIds, SHARD_NAMES } from "./test-db-manifest.mjs";

const SHA = "a".repeat(40);
const CO = "c".repeat(40);
const all = listUnits("tests/db");
const parts = partition(all);
const rec = (s, o = {}) => ({ ...buildRecord({ shard: s, sha: SHA, checkout: CO, expectedCheckout: CO, rounds: 200, expected: parts[s], executed: parts[s] }), ...o });
const good = () => ({ expectedSha: SHA, expectedCheckout: CO, all, results: { cp08p4: "success", cp07q: "success", rest: "success" }, records: Object.fromEntries(SHARD_NAMES.map((s) => [s, rec(s)])) });

test("partition: disk units split exactly once; slow units isolated; benchmark+rollback in rest", () => {
  assert.deepEqual(parts.cp08p4, ["concurrency/cp08_phase4_authorization.sh"]);
  assert.deepEqual(parts.cp07q, ["concurrency/cp07_queue.sh"]);
  assert.equal(parts.cp08p4.length + parts.cp07q.length + parts.rest.length, all.length);
  assert.ok(parts.rest.includes("benchmark/cp07_bench.sh") && parts.rest.some((i) => i.startsWith("rollback/")));
});
test("partition rejects unknown named unit and duplicates", () => {
  assert.throws(() => partition(all.filter((i) => i !== "concurrency/cp07_queue.sh")), /named unit missing/);
  assert.throws(() => partition([...all, all[0]]), /duplicate/);
});
test("gate accepts exact good input", () => assert.equal(gate(good()), all.length));
test("gate fails closed", () => {
  const bad = (f) => { const g = good(); f(g); assert.throws(() => gate(g)); };
  for (const v of ["failure", "cancelled", "skipped", "", undefined]) bad((g) => (g.results.rest = v));
  bad((g) => (g.records.cp07q = undefined));
  bad((g) => (g.records.cp07q = {}));
  bad((g) => (g.records.cp08p4.sha = "b".repeat(40)));
  bad((g) => (g.expectedSha = "short"));
  bad((g) => (g.records.cp08p4.rounds = 20));
  bad((g) => (g.records.rest.checkout = "d".repeat(40)));                     // wrong tested checkout
  bad((g) => (g.expectedCheckout = "d".repeat(40)));
  bad((g) => delete g.records.cp07q.checkout);
  bad((g) => (g.records.rest.ids = g.records.rest.ids.slice(1)));            // missing test
  bad((g) => (g.records.rest.ids = [...g.records.rest.ids, "x/y.sh"]));       // unknown test
  bad((g) => (g.records.rest.ids = [...g.records.rest.ids, parts.rest[0]]));  // duplicate
  bad((g) => (g.records.cp07q.ids = parts.cp08p4));                           // wrong shard content
  bad((g) => (g.records.cp07q.shard = "rest"));
  bad((g) => (g.records.cp07q.hash = hashIds(["z"])));
  bad((g) => (g.records.cp07q.count = 9));
});
test("buildRecord rejects lowered rounds, bad sha, partial run", () => {
  const b = { shard: "rest", sha: SHA, checkout: CO, expectedCheckout: CO, rounds: 200, expected: parts.rest, executed: parts.rest };
  assert.throws(() => buildRecord({ ...b, rounds: 20 }), /rounds/);
  assert.throws(() => buildRecord({ ...b, sha: "x" }), /sha/);
  assert.throws(() => buildRecord({ ...b, checkout: "d".repeat(40) }), /checkout/);
  assert.throws(() => buildRecord({ ...b, executed: parts.rest.slice(1) }), /missing/);
});
test("test-db.sh: invalid shard / fast+shard / lowered rounds fail closed before any database", () => {
  const run = (env) => spawnSync("bash", ["scripts/test-db.sh"], { env: { PATH: process.env.PATH, TEST_DATABASE_URL: "postgresql://127.0.0.1:1/none", ...env }, encoding: "utf8" });
  for (const env of [{ TEST_DB_SHARD: "bogus" }, { TEST_DB_SHARD: "ALL" }, { TEST_DB_SHARD: "rest", TEST_DB_MODE: "fast" }, { TEST_DB_SHARD: "cp07q", CP07_RACE_ROUNDS: "20" }]) {
    const r = run(env);
    assert.equal(r.status, 2, JSON.stringify(env));
  }
});
test("CLI list prints the partition", () => {
  const r = spawnSync("node", ["scripts/test-db-manifest.mjs", "list", "cp07q"], { encoding: "utf8" });
  assert.equal(r.stdout.trim(), "concurrency/cp07_queue.sh");
  assert.equal(spawnSync("node", ["scripts/test-db-manifest.mjs", "list", "nope"]).status, 1);
});
test("CLI gate: good env passes; empty/cancelled output fails", () => {
  const env = { PATH: process.env.PATH, EXPECTED_SHA: SHA, EXPECTED_CHECKOUT_SHA: CO };
  for (const s of SHARD_NAMES) { env[`RESULT_${s.toUpperCase()}`] = "success"; env[`REC_${s.toUpperCase()}`] = JSON.stringify(rec(s)); }
  const run = (e) => spawnSync("node", ["scripts/test-db-manifest.mjs", "gate"], { env: e, encoding: "utf8" });
  assert.equal(run(env).status, 0);
  assert.equal(run({ ...env, REC_RSET: "" , REC_REST: "" }).status, 1);
  assert.equal(run({ ...env, EXPECTED_CHECKOUT_SHA: "d".repeat(40) }).status, 1);
  assert.equal(run({ ...env, RESULT_CP07Q: "cancelled" }).status, 1);
});

test("test-db.sh: sharded mode rejects an external TEST_DATABASE_URL before touching any database", () => {
  const r = spawnSync("bash", ["scripts/test-db.sh"], { env: { PATH: process.env.PATH, TEST_DB_SHARD: "rest", TEST_DATABASE_URL: "postgresql://127.0.0.1:1/none" }, encoding: "utf8" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /own throwaway cluster/);
});
test("listUnits: fail-closed inventory on a temp copy of tests/db", () => {
  const fresh = () => { const d = mkdtempSync(join(tmpdir(), "tdb-")); cpSync("tests/db", d, { recursive: true }); return d; };
  const check = (mut, re) => { const d = fresh(); try { mut(d); assert.throws(() => partition(listUnits(d)), re); } finally { rmSync(d, { recursive: true, force: true }); } };
  const d0 = fresh();
  try { assert.deepEqual(partition(listUnits(d0)), parts); } finally { rmSync(d0, { recursive: true, force: true }); }
  check((d) => writeFileSync(join(d, "benchmark/new_bench.sh"), "#!/bin/bash\n"), /unassigned/);   // new benchmark must not vanish
  check((d) => writeFileSync(join(d, "concurrency/new_race.sh"), "#!/bin/bash\n"), /unassigned/);
  check((d) => writeFileSync(join(d, "rollback/cp99_rollback.sh"), "#!/bin/bash\n"), /unassigned/);
  check((d) => writeFileSync(join(d, "benchmark/stray.py"), ""), /unexpected file/);                 // only the audited helper may be non-.sh
  check((d) => { unlinkSync(join(d, "rollback/cp04_rollback.sh")); symlinkSync("cp05_rollback.sh", join(d, "rollback/cp04_rollback.sh")); }, /not a regular file/);
  check((d) => { unlinkSync(join(d, "benchmark/cp07_bench.sh")); symlinkSync("../concurrency/cp07_queue.sh", join(d, "benchmark/cp07_bench.sh")); }, /not a regular file/);
  check((d) => unlinkSync(join(d, "concurrency/route_claim.sh")), /assigned unit.*missing/);          // omitted/removed/renamed assigned unit
  check((d) => unlinkSync(join(d, "concurrency/cp07_queue.sh")), /named unit missing/);
});
