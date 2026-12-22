import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { listUnits, partition, buildRecord, gate, hashIds, SHARD_NAMES } from "./test-db-manifest.mjs";

const SHA = "a".repeat(40);
const all = listUnits("tests/db");
const parts = partition(all);
const rec = (s, o = {}) => ({ ...buildRecord({ shard: s, sha: SHA, rounds: 200, expected: parts[s], executed: parts[s] }), ...o });
const good = () => ({ expectedSha: SHA, all, results: { cp08p4: "success", cp07q: "success", rest: "success" }, records: Object.fromEntries(SHARD_NAMES.map((s) => [s, rec(s)])) });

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
  bad((g) => (g.records.rest.ids = g.records.rest.ids.slice(1)));            // missing test
  bad((g) => (g.records.rest.ids = [...g.records.rest.ids, "x/y.sh"]));       // unknown test
  bad((g) => (g.records.rest.ids = [...g.records.rest.ids, parts.rest[0]]));  // duplicate
  bad((g) => (g.records.cp07q.ids = parts.cp08p4));                           // wrong shard content
  bad((g) => (g.records.cp07q.shard = "rest"));
  bad((g) => (g.records.cp07q.hash = hashIds(["z"])));
  bad((g) => (g.records.cp07q.count = 9));
});
test("buildRecord rejects lowered rounds, bad sha, partial run", () => {
  const b = { shard: "rest", sha: SHA, rounds: 200, expected: parts.rest, executed: parts.rest };
  assert.throws(() => buildRecord({ ...b, rounds: 20 }), /rounds/);
  assert.throws(() => buildRecord({ ...b, sha: "x" }), /sha/);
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
  const env = { PATH: process.env.PATH, EXPECTED_SHA: SHA };
  for (const s of SHARD_NAMES) { env[`RESULT_${s.toUpperCase()}`] = "success"; env[`REC_${s.toUpperCase()}`] = JSON.stringify(rec(s)); }
  const run = (e) => spawnSync("node", ["scripts/test-db-manifest.mjs", "gate"], { env: e, encoding: "utf8" });
  assert.equal(run(env).status, 0);
  assert.equal(run({ ...env, REC_RSET: "" , REC_REST: "" }).status, 1);
  assert.equal(run({ ...env, RESULT_CP07Q: "cancelled" }).status, 1);
});
