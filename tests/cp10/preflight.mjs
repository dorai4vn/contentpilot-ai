#!/usr/bin/env node
// CP10 Stage B preflight. READ-ONLY (default_transaction_read_only=on), psql only, no network beyond loopback, no writes, no fixtures.
//   node tests/cp10/preflight.mjs --static            # no DB: topology/caps plan + signature table (exit 0)
//   CP10_ACK=... CP10_DB_HOST=127.0.0.1 CP10_DB_NAME=cp10_x node tests/cp10/preflight.mjs [--baseline f.json] [--write-baseline f.json]
// Exit: 0 PASS, 1 FAIL, 2 UNRUN (no psql/PG17/refused target/clock window). UNRUN is never PASS.
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { RPCS, SCALES, capPlan, clockWindow, fingerprintDiff, redact, resolveTarget } from "./lib.mjs";

const arg = (n) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : undefined; };
const end = (code, msg) => { console.log(redact(msg)); process.exit(code); };

if (process.argv.includes("--static")) {
  for (const n of SCALES) console.log(`scale ${n}: ${JSON.stringify(capPlan(n).map((c) => c.channels))}`);
  console.log(`rpc signatures: ${Object.keys(RPCS).length}`);
  end(0, "STATIC OK (no DB touched)");
}

let t;
try { t = resolveTarget(process.env); } catch (e) { end(2, `UNRUN refused target: ${e.message}`); }
const env = { PATH: process.env.PATH, PGHOST: t.host, PGPORT: t.port, PGDATABASE: t.db, PGUSER: t.user, PGCONNECT_TIMEOUT: "5", PGAPPNAME: "cp10-preflight",
  PGOPTIONS: "-c default_transaction_read_only=on -c statement_timeout=10000 -c lock_timeout=2000 -c idle_in_transaction_session_timeout=15000" };
const q = (sql) => {
  const r = spawnSync("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-c", sql], { env, encoding: "utf8", timeout: 20000 });
  if (r.error) end(2, `UNRUN psql unavailable: ${r.error.code}`);
  if (r.status !== 0) end(1, `FAIL query: ${(r.stderr || "").split("\n")[0]}`);
  return r.stdout.trim();
};
const fails = [];
const check = (name, ok, detail = "") => { console.log(`${ok ? "PASS" : "FAIL"} ${name}${detail ? " " + detail : ""}`); if (!ok) fails.push(name); };

// 1. disposable identity: PG17, operator-set database comment, loopback server address, fresh scope marker
check("pg17", q("show server_version_num").startsWith("17"));
check("db_identity_comment", q(`select coalesce(shobj_description(oid,'pg_database'),'') from pg_database where datname=current_database()`) === "cp10-disposable-fixture");
check("loopback_server", ["", "127.0.0.1", "::1"].includes(q("select coalesce(host(inet_server_addr()),'')")));
check("no_cp10_fixture_rows_yet", q("select count(*) from public.workspaces where name like 'cp10-%'") === "0", "(fresh scope)");

// 2. installed CP08/CP07 signatures + ACL/definition fingerprint (NO stub: must be the migrated functions)
const fp = {};
for (const [fn, args] of Object.entries(RPCS)) {
  const [s, n] = fn.split(".");
  const row = q(`select pg_get_function_identity_arguments(p.oid)||'|'||md5(pg_get_functiondef(p.oid)||coalesce(p.proacl::text,'')) from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='${s}' and p.proname='${n}'`).split("\n");
  check(`signature ${fn}`, row.length === 1 && row[0].split("|")[0] === args, row.length > 1 ? "(overloaded)" : "");
  fp[fn] = row[0]?.split("|")[1] ?? "missing";
}
fp["trigger:social_channels_enabled_guard"] = q("select tgenabled from pg_trigger where tgname='social_channels_enabled_guard' and not tgisinternal") || "missing";
check("guard_trigger_enabled", fp["trigger:social_channels_enabled_guard"] === "O");
const rls = q("select count(*) from pg_class where relname in ('social_channels','cp08_approvals','pq_deliveries','cp08_channel_automation') and relrowsecurity");
check("rls_enabled_core_tables", rls === "4");

// 3. real product limits (read, never lifted)
check("fn12_cap_120", /120/.test(q("select pg_get_constraintdef(c.oid) from pg_constraint c join pg_class t on t.oid=c.conrelid where t.relname='cp08_channel_automation' and pg_get_constraintdef(c.oid) like '%daily_quota%'")));
check("hub_unique_ws_project", q("select count(*) from pg_constraint c join pg_class t on t.oid=c.conrelid where t.relname='hub_registry' and c.contype='u'") !== "0");

// 4. Dubai clock window (server time, no clock change)
const mins = Number(q("select (extract(hour from now() at time zone 'Asia/Dubai')*60+extract(minute from now() at time zone 'Asia/Dubai'))::int"));
const cw = clockWindow(mins);
if (!cw.ok) end(2, `UNRUN clock ${cw.reason}: ${cw.remaining} min to Dubai midnight`);
check("dubai_clock_window", true, `remaining=${cw.remaining}min`);

// 5. baseline compare (before/after setup + measurement)
if (arg("--write-baseline")) writeFileSync(arg("--write-baseline"), JSON.stringify(fp, null, 1));
if (arg("--baseline")) { const d = fingerprintDiff(JSON.parse(readFileSync(arg("--baseline"), "utf8")), fp); check("fingerprint_matches_baseline", d.length === 0, d.join(",")); }
end(fails.length ? 1 : 0, fails.length ? `FAIL ${fails.join(",")}` : "PREFLIGHT PASS (read-only; fixtures/measurement UNRUN)");
