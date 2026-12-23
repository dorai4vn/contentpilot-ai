// node --test tests/cp10/lib.test.mjs   (no PG needed; DB preflight is a separate QA run, never inferred from these)
import test from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { ACK, accountBulk, capPlan, chunks, clockWindow, compareReadback, fingerprintDiff, redact, resolveTarget, topology } from "./lib.mjs";

const good = { CP10_ACK: ACK, CP10_DB_HOST: "127.0.0.1", CP10_DB_NAME: "cp10_a1", PATH: "/bin" };
test("topology exact", () => {
  assert.deepEqual(topology(1), [1]); assert.deepEqual(topology(10), [10]); assert.deepEqual(topology(90), [30, 30, 30]);
  const t250 = topology(250); assert.equal(t250.length, 9); assert.equal(t250.at(-1), 10); assert.equal(t250.reduce((a, b) => a + b), 250);
  const t500 = topology(500); assert.equal(t500.length, 17); assert.equal(t500.at(-1), 20);
  assert.throws(() => topology(100), /scale_not_allowed/);
});
test("caps: channel daily 1, others = channel count 1..30, legacy 0", () => {
  for (const p of capPlan(500)) { assert.equal(p.channelDaily, 1); assert.ok(p.fn12Daily >= 1 && p.fn12Daily <= 30); assert.equal(p.hubCap, p.channels); assert.equal(p.legacyClaims, 0); }
});
test("target guard", () => {
  assert.equal(resolveTarget(good).db, "cp10_a1");
  for (const [k, v, re] of [["CP10_ACK", "x", /ack_missing/], ["CP10_DB_HOST", "db.example.com", /host_not_loopback/], ["CP10_DB_HOST", "10.0.0.5", /host_not_loopback/],
    ["CP10_DB_NAME", "postgres", /db_prefix/], ["CP10_DB_NAME", "cp10_x;drop", /db_prefix/], ["CP10_DB_PORT", "99999", /bad_port/]])
    assert.throws(() => resolveTarget({ ...good, [k]: v }), re);
  for (const k of ["DATABASE_URL", "TEST_DATABASE_URL", "PGHOST", "PGSERVICE", "SUPABASE_DB_URL", "POSTGRES_URL"]) assert.throws(() => resolveTarget({ ...good, [k]: "x" }), /forbidden_env/);
  assert.equal(resolveTarget({ ...good, PGCONNECT_TIMEOUT: "5" }).db, "cp10_a1");
});
test("clock window", () => {
  assert.equal(clockWindow(59).ok, false); assert.equal(clockWindow(60).ok, true); assert.equal(clockWindow(720).ok, true);
  assert.throws(() => clockWindow(1440), /bad_minutes/);
});
test("clock: remaining must exceed 60 and guard blocks last hour", () => {
  assert.equal(clockWindow(1380).reason, "insufficient_remaining"); assert.equal(clockWindow(1379).ok, true); assert.equal(clockWindow(30).reason, "midnight_guard");
});
test("bulk accounting is per item, top-level done is not enough", () => {
  const resp = { result: "done", items: [{ approval_id: "a", result: "approved" }, { approval_id: "b", result: "refused", reason: "binding_mismatch" }] };
  assert.equal(accountBulk(resp, [{ approval_id: "a", result: "approved" }, { approval_id: "b", result: "refused", reason: "binding_mismatch" }]).unexpected.length, 0);
  assert.equal(accountBulk(resp, [{ approval_id: "a", result: "approved" }, { approval_id: "b", result: "approved" }]).unexpected.length, 1); // positive case would fail
  assert.equal(accountBulk(resp, [{ approval_id: "a", result: "approved" }, { approval_id: "b", result: "refused", reason: "error" }]).unexpected.length, 1); // generic reason mismatch
  assert.equal(accountBulk(resp, [{ approval_id: "a", result: "approved" }]).unexpected.length, 1); // count mismatch
  assert.throws(() => accountBulk({ result: "refused" }, []), /bulk_shape/);
});
test("chunks <=50", () => {
  assert.deepEqual(chunks(Array(120).fill(0)).map((c) => c.length), [50, 50, 20]);
  assert.throws(() => chunks([1], 51), /chunk_size/);
});
test("readback mismatch + fingerprint diff + redact", () => {
  assert.throws(() => compareReadback({ a: 1 }, { a: 2 }), /readback_mismatch/);
  assert.equal(compareReadback({ a: 1 }, { a: 1 }), true);
  assert.deepEqual(fingerprintDiff({ f: "1", g: "2" }, { f: "1", g: "3" }), ["g"]);
  assert.ok(!redact("postgres://u:pw@h/db password=abc").includes("pw@"));
});
test("static: harness has no network/process-spawn beyond psql, no write SQL", () => {
  const dir = import.meta.dirname;
  for (const f of readdirSync(dir).filter((n) => /^(lib|preflight)\.mjs$/.test(n))) {
    const s = readFileSync(`${dir}/${f}`, "utf8");
    assert.doesNotMatch(s, /\b(fetch|XMLHttpRequest|WebSocket)\(|node:(http|https|net|dgram|tls)|from "(http|https|net|pg)"/, f);
    assert.doesNotMatch(s, /\b(insert into|update public|delete from|alter table|disable trigger|drop )/i, f);
  }
});
test("preflight CLI: --static exit 0; no ACK => UNRUN exit 2; forbidden env => 2", () => {
  const run = (args, env) => spawnSync("node", [`${import.meta.dirname}/preflight.mjs`, ...args], { encoding: "utf8", env: { ...env, PATH: process.env.PATH } });
  assert.equal(run(["--static"], {}).status, 0);
  assert.equal(run([], {}).status, 2);
  const r = run([], { ...good, DATABASE_URL: "postgres://u:secretpw@prod/db" });
  assert.equal(r.status, 2); assert.doesNotMatch(r.stdout + r.stderr, /secretpw/);
  assert.equal(run([], { ...good, CP10_DB_HOST: "evil.example.com" }).status, 2);
});
