import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { MEASURED_PATH, traceProblems } from "./smoke.mjs";

// Static/synthetic self-tests only: no PG17 execution is claimed.
const ok = (mode) => MEASURED_PATH[mode].map(([step, role]) => ({ step, role, committed: step === "cp08_precall_check" ? true : undefined }));
test("both modes: canonical trace passes", () => { for (const m of ["auto", "semi"]) assert.deepEqual(traceProblems(m, ok(m)), []); });
test("auto has no approval step, semi has both", () => {
  assert.ok(!MEASURED_PATH.auto.some(([n]) => n.startsWith("cp08_re") || n === "cp08_approve"));
  assert.ok(MEASURED_PATH.semi.some(([n]) => n === "cp08_approve"));
});
test("mock without committed precall is refused", () => {
  const t = ok("auto"); t[t.findIndex((x) => x.step === "cp08_precall_check")].committed = false;
  assert.ok(traceProblems("auto", t).includes("mock_before_committed_precall"));
  const u = ok("semi").filter((x) => x.step !== "cp08_precall_check");
  assert.ok(traceProblems("semi", u).includes("mock_before_committed_precall"));
});
test("DML / unknown step, wrong role, duplicate mock, unknown mode are refused", () => {
  assert.ok(traceProblems("auto", [...ok("auto"), { step: "UPDATE cp08_approvals", role: "worker" }]).some((p) => p.startsWith("non_rpc_step")));
  const r = ok("semi"); r[1].role = "worker"; assert.ok(traceProblems("semi", r).includes("role:cp08_request_approval"));
  const d = ok("auto"); d.splice(5, 0, { step: "MOCK", role: "worker" }); assert.ok(traceProblems("auto", d).includes("duplicate_mock_call"));
  assert.deepEqual(traceProblems("x", []), ["unknown_mode"]);
});
test("static: smoke.mjs has no network/DB-driver import and no write SQL", () => {
  const s = readFileSync(new URL("./smoke.mjs", import.meta.url), "utf8").replace(/\/\/.*$/gm, "");
  assert.ok(!/from\s+"(node:)?(net|http|https|http2|dgram|tls|dns|child_process|worker_threads)"|from\s+"pg"|fetch\(|require\(/.test(s));
  assert.ok(!/\b(insert\s+into|update\s+\w+\s+set|delete\s+from)\b/i.test(s));
});
test("CLI without ACK is UNRUN (exit 2), env scrubbed", () => {
  const r = spawnSync("node", ["tests/cp10/smoke.mjs"], { env: { PATH: process.env.PATH }, encoding: "utf8" });
  assert.equal(r.status, 2); assert.match(r.stdout, /UNRUN/);
});
