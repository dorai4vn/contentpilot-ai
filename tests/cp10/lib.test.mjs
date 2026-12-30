import assert from "node:assert/strict";
import test from "node:test";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ACK, BASE_SHA, FP_KEYS, HUB_UNIQUE_COLS, RPCS, TRIGGER_KEY, accountBulk, capPlan, chunks, clockWindow, compareReadback, fingerprintDiff, makeBaseline, quotaCheckOk, redact, resolveTarget, rpcProblems, topology, validateBaseline } from "./lib.mjs";

// NOTE: every case here is a pure/static self-test with synthetic inputs. None of it is PG17 execution or evidence about a real database.
const okEnv = { CP10_ACK: ACK, CP10_DB_HOST: "127.0.0.1", CP10_DB_NAME: "cp10_pf1" };
const goodRow = (fn) => ({ args: RPCS[fn].args, ret: RPCS[fn].ret, secdef: true, cfg: ['search_path=""'], pub: false, anon: false, authenticated: RPCS[fn].acl === "authenticated", service_role: false });

test("topology: 250 = 8x30+10, 500 = 16x30+20, others rejected", () => {
  assert.deepEqual(topology(250), [...Array(8).fill(30), 10]);
  assert.deepEqual(topology(500), [...Array(16).fill(30), 20]);
  assert.throws(() => topology(100), /scale_not_allowed/);
  assert.equal(capPlan(500).every((c) => c.channels <= 30 && c.fn12Daily <= 120), true);
});
test("target guard: ack, loopback, prefix, port, transport, forbidden env", () => {
  assert.equal(resolveTarget(okEnv).transport, "tcp");
  assert.equal(resolveTarget({ ...okEnv, CP10_DB_HOST: "/tmp/cp10sock" }).transport, "socket");
  assert.throws(() => resolveTarget({ ...okEnv, CP10_DB_HOST: "/tmp/../etc" }), /host_not_loopback/);
  assert.throws(() => resolveTarget({ ...okEnv, CP10_ACK: "" }), /ack_missing/);
  assert.throws(() => resolveTarget({ ...okEnv, CP10_DB_HOST: "db.example.com" }), /host_not_loopback/);
  assert.throws(() => resolveTarget({ ...okEnv, CP10_DB_HOST: "localhost" }), /host_not_loopback/);
  assert.throws(() => resolveTarget({ ...okEnv, CP10_DB_NAME: "postgres" }), /db_prefix_not_cp10/);
  assert.throws(() => resolveTarget({ ...okEnv, CP10_DB_PORT: "5432.5" }), /bad_port/);
  assert.throws(() => resolveTarget({ ...okEnv, DATABASE_URL: "postgres://u:p@h/db" }), /forbidden_env:DATABASE_URL/);
  assert.throws(() => resolveTarget({ ...okEnv, PGPASSWORD: "x" }), /forbidden_env/);
});
test("clock boundaries: midnight guard, remaining <= 60 min, integer minutes only", () => {
  assert.equal(clockWindow(59).reason, "midnight_guard");
  assert.equal(clockWindow(60).ok, true);
  assert.equal(clockWindow(1380).reason, "insufficient_remaining"); // remaining = 60
  assert.equal(clockWindow(1381).reason, "midnight_guard"); // remaining = 59
  assert.throws(() => clockWindow(60.5), /bad_minutes/);
  assert.throws(() => clockWindow(1440), /bad_minutes/);
  assert.throws(() => clockWindow(NaN), /bad_minutes/);
});
test("rpcProblems: exact identity, missing, overloaded, return type, security, search_path, ACL", () => {
  const fn = "public.cp08_approve_bulk";
  assert.deepEqual(rpcProblems(fn, [goodRow(fn)]), []);
  assert.deepEqual(rpcProblems(fn, []), ["missing"]);
  assert.deepEqual(rpcProblems(fn, [goodRow(fn), goodRow(fn)]), ["overloaded"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), args: "p_items json" }]), ["args"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), ret: "json" }]), ["return_type"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), secdef: false }]), ["not_security_definer"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), cfg: null }]), ["search_path"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), anon: true }]), ["acl_anon"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), pub: true }]), ["acl_pub"]);
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), anon: null }]), ["acl_anon"]); // role missing fails closed
  assert.deepEqual(rpcProblems(fn, [{ ...goodRow(fn), authenticated: false }]), ["acl_authenticated"]);
  const priv = "contentpilot_private.cp08_quota_reserve";
  assert.deepEqual(rpcProblems(priv, [goodRow(priv)]), []);
  assert.deepEqual(rpcProblems(priv, [{ ...goodRow(priv), authenticated: true }]), ["acl_authenticated"]);
  assert.deepEqual(rpcProblems("public.nope", [goodRow(fn)]), ["unknown_fn"]);
});
test("product limits: daily_quota 0..120 and hubs_workspace_project_key columns", () => {
  assert.equal(quotaCheckOk("CHECK (((daily_quota >= 0) AND (daily_quota <= 120)))"), true);
  assert.equal(quotaCheckOk("CHECK (((daily_quota >= 0) AND (daily_quota <= 1200)))"), false);
  assert.equal(quotaCheckOk("CHECK (((daily_quota >= 1) AND (daily_quota <= 120)))"), false);
  assert.equal(quotaCheckOk(""), false);
  assert.equal(HUB_UNIQUE_COLS, "workspace_id,project_id");
});
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b", U = "00000000-0000-4000-8000-0000000000ff";
test("bulk accounting: exact per-item, order-independent, 'done' alone proves nothing", () => {
  const resp = { result: "done", items: [{ approval_id: B, result: "refused", reason: "not_pending" }, { approval_id: A, result: "approved" }] };
  const t = accountBulk(resp, [{ approval_id: A, result: "approved" }, { approval_id: B, result: "refused", reason: "not_pending" }]);
  assert.deepEqual([t.approved, t.refused, t.reasons, t.unexpected], [1, 1, { not_pending: 1 }, []]);
  assert.throws(() => accountBulk({ result: "done" }, []), /bulk_shape/);
  assert.throws(() => accountBulk({ result: "error", items: [] }, []), /bulk_shape/);
  assert.throws(() => accountBulk({ result: "done", items: [{ approval_id: A, result: "weird" }] }, []), /bulk_shape/);
});
test("bulk accounting: duplicate id => later occurrence refused invalid_item (real RPC), drift is flagged", () => {
  const resp = { result: "done", items: [{ approval_id: A, result: "approved" }, { approval_id: A, result: "refused", reason: "invalid_item" }] };
  const exp = [{ approval_id: A, result: "approved" }, { approval_id: A, result: "refused", reason: "invalid_item" }];
  assert.deepEqual(accountBulk(resp, exp).unexpected, []);
  // a duplicate must NOT overwrite the first result (old Map-based accounting did)
  assert.equal(accountBulk(resp, [{ approval_id: A, result: "approved" }, { approval_id: A, result: "approved" }]).unexpected.length > 0, true);
  assert.deepEqual(accountBulk({ result: "done", items: [{ approval_id: null, result: "refused", reason: "invalid_item" }] }, [{ approval_id: null, result: "refused", reason: "invalid_item" }]).unexpected, []);
});
test("bulk accounting: unknown, missing, extra and wrong-reason items are unexpected", () => {
  const exp = [{ approval_id: A, result: "approved" }];
  assert.equal(accountBulk({ result: "done", items: [] }, exp).unexpected.length >= 1, true); // missing
  assert.equal(accountBulk({ result: "done", items: [{ approval_id: A, result: "approved" }, { approval_id: U, result: "approved" }] }, exp).unexpected.length >= 2, true); // unknown + count
  assert.equal(accountBulk({ result: "done", items: [{ approval_id: A, result: "refused", reason: "error" }] }, exp).unexpected.length, 1);
  assert.equal(accountBulk({ result: "done", items: [{ approval_id: A, result: "refused", reason: "error" }] }, [{ approval_id: A, result: "refused", reason: "not_allowed" }]).unexpected.length, 1);
});
test("chunks: integer 1..50 only", () => {
  assert.equal(chunks(Array(120).fill(0)).length, 3);
  for (const bad of [0, 51, 1.5, NaN, "10", null]) assert.throws(() => chunks([1], bad), /chunk_size/);
});
test("baseline: strict envelope, pinned base, exact keys, no empty/missing values", () => {
  const fp = Object.fromEntries(FP_KEYS.map((k) => [k, `v-${k.length}`]));
  const env = { schema: 1, base: BASE_SHA, fp };
  assert.deepEqual(validateBaseline(JSON.parse(makeBaseline(fp))), fp);
  const bad = (o, re) => assert.throws(() => validateBaseline(o), re);
  bad(null, /not_object/); bad([], /not_object/); bad({ ...env, extra: 1 }, /envelope_keys/);
  bad({ ...env, schema: 2 }, /schema/); bad({ ...env, base: "deadbeef" }, /base_mismatch/);
  bad({ ...env, fp: { ...fp, unknown: "x" } }, /unknown_key:unknown/);
  const short = { ...fp }; delete short[TRIGGER_KEY]; bad({ ...env, fp: short }, /missing_key/);
  bad({ ...env, fp: { ...fp, [TRIGGER_KEY]: "" } }, /bad_value/);
  bad({ ...env, fp: { ...fp, [TRIGGER_KEY]: "missing" } }, /bad_value/);
  bad({ ...env, fp: { ...fp, [TRIGGER_KEY]: 5 } }, /bad_value/);
  assert.throws(() => makeBaseline({ ...fp, [TRIGGER_KEY]: "missing" }), /bad_value/); // a failed run can never produce a baseline
});
test("fingerprintDiff + readback + redaction", () => {
  assert.deepEqual(fingerprintDiff({ a: "1", b: "2" }, { a: "1", c: "3" }).sort(), ["b", "c"]);
  assert.throws(() => compareReadback({ x: 1 }, { x: 2 }), /readback_mismatch/);
  const r = redact("postgres://u:pw@h/db password=abc Bearer abc.def eyJhbGciOiJIUzI1NiJ9.payload.sig");
  assert.equal(/pw@|abc|payload/.test(r), false);
});
const run = (args, env) => spawnSync(process.execPath, ["tests/cp10/preflight.mjs", ...args], { env: { PATH: process.env.PATH, ...env }, encoding: "utf8", timeout: 20000 });
test("CLI (no DB reached): static exit 0; refusal/usage exit 2; bad baseline exit 1 and nothing written", () => {
  assert.equal(run(["--static"], {}).status, 0);
  assert.equal(run([], {}).status, 2); // no ACK
  assert.equal(run(["--write-baseline"], okEnv).status, 2); // missing value
  assert.equal(run(["--bogus"], okEnv).status, 2);
  assert.equal(run(["--baseline", "a", "--write-baseline", "b"], okEnv).status, 2);
  const leak = run([], { ...okEnv, DATABASE_URL: "postgres://u:SECRETPW@h/db" });
  assert.equal(leak.status, 2); assert.equal(/SECRETPW/.test(leak.stdout + leak.stderr), false);
  const bl = run(["--baseline", "/nonexistent/cp10-baseline.json"], okEnv);
  assert.equal(bl.status, 1); assert.match(bl.stdout, /baseline_unreadable/);
});
test("identity gate fail-closed (psql STUB, not PG17): wrong identity => exit 2, no product query, no baseline file", () => {
  const dir = mkdtempSync(join(tmpdir(), "cp10-stub-"));
  const log = join(dir, "log"), out = join(dir, "bl.json");
  writeFileSync(join(dir, "psql"), `#!/bin/sh\nfor a; do last="$a"; done\necho "$last" >> "${log}"\ncase "$last" in "show server_version_num") echo 160004;; *shobj_description*) echo cp10-disposable-fixture;; *inet_server_addr*) echo "";; *) echo 0;; esac\n`, { mode: 0o755 });
  const r = spawnSync(process.execPath, ["tests/cp10/preflight.mjs", "--write-baseline", out], { env: { PATH: `${dir}:${process.env.PATH}`, ...okEnv, CP10_DB_HOST: "/tmp/cp10sock" }, encoding: "utf8", timeout: 20000 });
  const queries = readFileSync(log, "utf8").trim().split("\n");
  rmSync(dir, { recursive: true });
  assert.equal(r.status, 2); assert.match(r.stdout, /FAIL identity:pg17/);
  assert.equal(queries.length, 3); assert.equal(queries.some((x) => /public\.|pg_proc/.test(x)), false);
  assert.equal(existsSync(out), false);
});
test("preflight Dubai clock query: ordinary schema-qualified date_part, no qualified EXTRACT keyword form (synthetic text check, not PG17)", () => {
  const src = readFileSync(new URL("./preflight.mjs", import.meta.url), "utf8");
  const line = src.split("\n").find((l) => l.includes("const mins ="));
  assert.ok(line);
  assert.equal(/extract\s*\(/i.test(src), false); // qualified EXTRACT(field FROM ...) is a parser error
  assert.match(line, /pg_catalog\.date_part\('hour', pg_catalog\.now\(\) at time zone 'Asia\/Dubai'\)\*60\+pg_catalog\.date_part\('minute', pg_catalog\.now\(\) at time zone 'Asia\/Dubai'\)\)::pg_catalog\.int4/);
  // same boundary arithmetic as the guard: hour*60+minute fed to clockWindow unchanged
  assert.equal(clockWindow(23 * 60 + 0).reason, "insufficient_remaining");
  assert.equal(clockWindow(1 * 60).ok, true);
});
test("preflight trigger query: every || operand is cast to text (run #2: \"char\" || unknown is a PG17 operator error; synthetic text check, not PG17)", () => {
  const src = readFileSync(new URL("./preflight.mjs", import.meta.url), "utf8");
  const line = src.split("\n").find((l) => l.includes("t.tgenabled"));
  assert.ok(line);
  assert.match(line, /t\.tgenabled::pg_catalog\.text\|\|':'\|\|fn\.nspname::pg_catalog\.text\|\|'\.'\|\|pf\.proname::pg_catalog\.text/);
  // no other uncast catalog-column concatenation anywhere in the harness SQL
  assert.equal(/\b[a-z]{1,3}\.(tg|rel|att|nsp|pro)\w+\|\|/.test(src.replace(/::pg_catalog\.text\|\|/g, "")), false);
});
