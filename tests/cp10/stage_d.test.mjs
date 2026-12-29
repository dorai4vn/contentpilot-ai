// Contract tests for the pure parts of tests/cp10/stage_d.mjs (no DB, no network).
import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { ACK } from "./lib.mjs";
import { ALL_RUNGS, RUNGS, checkCounts, combine, duplicateMocks, exitCode, expectedCounts, f8Problems, faultHubs, faultsSql, hubPlan, parseOutput, readbackProblems, rungSql } from "./stage_d.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));

test("rung table: 1/10/90/250/500 + 50-channel hot + faults + f8", () => {
  assert.deepEqual(ALL_RUNGS, ["r1", "r10", "r90", "r250", "r500", "r50_hot", "faults", "f8"]);
  assert.deepEqual(["r1", "r10", "r90", "r250", "r500"].map((r) => hubPlan(r).map((h) => h.channels)), [[1], [10], [30, 30, 30], [...Array(8).fill(30), 10], [...Array(16).fill(30), 20]]);
  for (const r of ["r1", "r10", "r90", "r250", "r500"]) for (const h of hubPlan(r)) assert.equal(h.fn12, h.channels); // FN12 never above the HUB size (<= 30 <= 120)
  assert.deepEqual(hubPlan("r50_hot"), [{ channels: 50, hubCap: 50, platformCap: 50, fn12: 120 }]);
  assert.throws(() => hubPlan("nope"));
});
test("expected counts: exact for every rung, hot included", () => {
  assert.deepEqual(expectedCounts("r90"), { hot: false, n: 90, sent: 90, held: 0, refused: 0, ledger: 90, attempts: 90, mock: 90 });
  assert.deepEqual(checkCounts("r10", { sent: 10, held: 0, refused: 0, ledger: 10, attempts: 10, mock: 10, n: 10 }), []);
  assert.ok(checkCounts("r10", { sent: 9, held: 1, refused: 0, ledger: 9, attempts: 10, mock: 9, n: 10 }).length >= 3);
  assert.deepEqual(checkCounts("r50_hot", { sent: 50, held: 0, refused: 0, ledger: 50, attempts: 50, mock: 50, n: 50 }), []);
  assert.ok(checkCounts("r50_hot", { sent: 30, held: 10, refused: 10, ledger: 30, attempts: 30, mock: 30, n: 50 }).some((x) => x.startsWith("sent:30!=50"))); // sending too few is FAIL
  assert.ok(checkCounts("r50_hot", { sent: 50, held: 0, refused: 0, ledger: 50, attempts: 50, mock: 51, n: 50 }).some((x) => x.startsWith("mock:")));
  // stuck queue inside the budget is FAIL, a spent budget stays UNRUN
  assert.equal(parseOutput("NOTICE:  STUCK_QUEUED").stuck, true);
  assert.equal(parseOutput("NOTICE:  BUDGET_EXCEEDED").stuck, false);
  // fault HUBs in first-item order (readback order); the no-cap HUB is flagged, its fixture params stay numeric
  const fh = faultHubs(10);
  assert.deepEqual([...fh.hubs1, fh.semi, fh.nocap, fh.w2].map((h) => [h.nBase, h.hubCap, !!h.nocap]), [[1, 10, false], [901, 1, false], [902, 1, true], [903, 1, false]]);
  assert.deepEqual(checkCounts("r1", null), ["counts_missing"]);
});
test("wave loop is guarded by queued state + wall-clock budget; READBACK is one parseable line per HUB", () => {
  const s = rungSql("r90", "auto", false);
  assert.equal([...s.matchAll(/31_wave_guard\.sql/g)].length, 100); // n + 10 guarded waves; the guard skips them once nothing is queued
  assert.match(s, /make_interval\(secs => 900\)/);
  assert.match(s, /32_budget\.sql/);
  const guard = readFileSync(join(HERE, "sql", "31_wave_guard.sql"), "utf8");
  assert.match(guard, /state = 'queued'/); assert.match(guard, /clock_timestamp\(\) > :'dl'/);
  assert.match(readFileSync(join(HERE, "sql", "41_readback.sql"), "utf8"), /for r in[\s\S]*raise notice 'READBACK %'/); // per-HUB notice, no json_agg
  const rb = (c) => `NOTICE:  READBACK {"channels":${c},"hubCap":${c},"platformCap":${c},"fn12Daily":${c},"channelDaily":1}`;
  const p = parseOutput([rb(30), rb(30), rb(30), "NOTICE:  BUDGET_EXCEEDED"].join("\n"));
  assert.equal(p.readbacks.length, 3); assert.equal(p.errors.length, 0); assert.equal(p.budget, true);
  assert.equal(parseOutput("NOTICE:  COUNTS sent=1 held=0 refused=0 ledger=1 attempts=1 mock=1 n=1").budget, false);
});
test("exit codes: UNRUN is never PASS; FAIL wins", () => {
  assert.equal(exitCode("PASS"), 0); assert.equal(exitCode("FAIL"), 1); assert.equal(exitCode("UNRUN"), 2); assert.equal(exitCode("anything"), 2);
  assert.equal(combine([]), "UNRUN"); assert.equal(combine(["PASS", "UNRUN"]), "UNRUN"); assert.equal(combine(["PASS", "FAIL", "UNRUN"]), "FAIL"); assert.equal(combine(["PASS", "PASS"]), "PASS");
});
test("parseOutput: checks, counts, mock ids, assertion failure", () => {
  const p = parseOutput([
    "psql:<stdin>:9: NOTICE:  ok - A1 something", "NOTICE:  COUNTS sent=1 held=0 refused=0 ledger=1 attempts=1 mock=1 n=1", "NOTICE:  MOCKED d1", "NOTICE:  MOCKED d1",
    "NOTICE:  PHASE a 100.5", "NOTICE:  PHASE b 130.5", 'NOTICE:  READBACK {"channels":1}', "psql:<stdin>:7: ERROR:  ASSERTION FAILED: F3 boom",
  ].join("\n"));
  assert.deepEqual(p.checks, [{ ok: true, name: "A1 something" }, { ok: false, name: "F3 boom" }]);
  assert.equal(p.counts.sent, 1); assert.equal(p.phases[1].t - p.phases[0].t, 30); assert.deepEqual(p.readbacks[0], { channels: 1 });
  assert.deepEqual(duplicateMocks(p.mocked), ["d1"]);
});
test("readbackProblems compares per HUB and detects drift", () => {
  const plan = hubPlan("r90");
  const ok = plan.map((h) => ({ channels: h.channels, hubCap: h.hubCap, platformCap: h.platformCap, fn12Daily: h.fn12, channelDaily: 1 }));
  assert.deepEqual(readbackProblems(plan, ok), []);
  assert.ok(readbackProblems(plan, [{ ...ok[0], hubCap: 31 }, ok[1], ok[2]])[0].startsWith("hub0:"));
  assert.ok(readbackProblems(plan, ok.slice(1))[0].startsWith("readback_hubs"));
});
test("generated scripts: real RPC path only, no forbidden DML, all includes exist", () => {
  const sql = readdirSync(join(HERE, "sql")).map((f) => [f, readFileSync(join(HERE, "sql", f), "utf8")]);
  assert.ok(sql.length >= 15);
  for (const [f, body] of sql) {
    assert.doesNotMatch(body, /session_replication_role|disable row level security|service_role'|alter table .* disable/i, f);
    // no DML on approval/attempt/lease/ledger/delivery rows
    assert.doesNotMatch(body, /\b(insert\s+into|update|delete\s+from)\s+(public\.)?(cp08_approvals|pq_deliveries|pq_delivery_attempts)\b|\b(insert\s+into|update|delete\s+from)\s+contentpilot_private\.(pq_leases|cp08_quota_ledger)\b/i, f);
  }
  for (const r of Object.keys(RUNGS)) for (const m of ["auto", "semi"]) {
    const s = rungSql(r, m, false);
    for (const inc of s.matchAll(/\\i (\S+)/g)) if (!inc[1].startsWith(":")) assert.ok(sql.some(([f]) => inc[1].endsWith(`/${f}`)), inc[1]);
  }
  assert.match(faultsSql(10, false), /60_faults\.sql/);
  assert.match(readFileSync(join(HERE, "sql", "60_faults.sql"), "utf8"), /lease_leased_s/);
});
test("CLI refuses a bad target with exit 2 (UNRUN) and never touches a DB", () => {
  const run = (env) => spawnSync(process.execPath, [join(HERE, "stage_d.mjs")], { env: { PATH: process.env.PATH, ...env }, encoding: "utf8" });
  let r = run({ RUNG: "r1" });
  assert.equal(r.status, 2); assert.match(r.stdout, /UNRUN refused target: ack_missing/); assert.match(r.stdout, /RESULT UNRUN rung=r1/);
  r = run({ RUNG: "r1", CP10_ACK: ACK, CP10_DB_HOST: "db.example.com", CP10_DB_NAME: "cp10_x" });
  assert.equal(r.status, 2); assert.match(r.stdout, /host_not_loopback/);
  r = run({ RUNG: "r1", CP10_ACK: ACK, CP10_DB_HOST: "/tmp", CP10_DB_NAME: "postgres" });
  assert.equal(r.status, 2); assert.match(r.stdout, /db_prefix_not_cp10/);
  r = run({ RUNG: "r1", CP10_ACK: ACK, CP10_DB_HOST: "/tmp", CP10_DB_NAME: "cp10_x", DATABASE_URL: "postgres://x" });
  assert.equal(r.status, 2); assert.match(r.stdout, /forbidden_env/);
  r = run({ RUNG: "bogus" });
  assert.equal(r.status, 2); assert.match(r.stdout, /RUNG must be one of/);
});

test("f8Problems: deferred (rate bucket) passes; stuck, unexplained refusal and lost sends fail", () => {
  const m = (k) => Array.from({ length: k }, (_, i) => `d${i}`);
  const c = (o) => ({ n: 10, sent: 9, held: 0, deferred: 1, stuck: 0, refused: 0, ledger: 9, attempts: 9, ...o });
  assert.deepEqual(f8Problems(c({}), m(9), []), []); // CI run 52474942871: 1 row N-RL deferred
  assert.deepEqual(f8Problems(c({ deferred: 0, stuck: 1 }), m(9), []), ["stuck:1"]);
  assert.deepEqual(f8Problems(c({ deferred: 0, refused: 1 }), m(9), []), ["unexplained_refused:1>0"]);
  assert.deepEqual(f8Problems(c({ deferred: 0, refused: 1 }), m(9), ["begin:55P03"]), []);
  assert.ok(f8Problems(c({}), m(8), []).includes("mocked!=sent:8!=9"));
  assert.ok(f8Problems(c({}), [...m(8), "d0"], []).includes("duplicate_send"));
  assert.ok(f8Problems(c({ attempts: 10 }), m(9), []).includes("attempts!=sent:10!=9"));
  assert.deepEqual(f8Problems(undefined, [], []), ["counts_missing"]);
});
