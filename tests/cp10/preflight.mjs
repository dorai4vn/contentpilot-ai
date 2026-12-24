#!/usr/bin/env node
// CP10 Stage B preflight. READ-ONLY (default_transaction_read_only=on), psql only, no network beyond loopback, no writes, no fixtures.
//   node tests/cp10/preflight.mjs --static            # no DB: topology/caps plan + signature table (exit 0)
//   CP10_ACK=... CP10_DB_HOST=127.0.0.1 CP10_DB_NAME=cp10_x node tests/cp10/preflight.mjs [--baseline f.json] [--write-baseline f.json]
// Exit: 0 PASS, 1 FAIL, 2 UNRUN (no psql/PG17/refused target/clock window). UNRUN is never PASS.
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { HUB_UNIQUE_COLS, RPCS, SCALES, TRIGGER_KEY, capPlan, clockWindow, fingerprintDiff, makeBaseline, quotaCheckOk, redact, resolveTarget, rpcProblems, validateBaseline } from "./lib.mjs";

const end = (code, msg) => { console.log(redact(msg)); process.exit(code); };
const argv = process.argv.slice(2);
const FLAGS = ["--static", "--baseline", "--write-baseline"];
// value flags need a non-flag value; unknown args, repeated or combined baseline flags are usage errors (UNRUN, nothing touched)
const val = (n) => { const i = argv.indexOf(n); if (i < 0) return undefined; const v = argv[i + 1]; if (!v || v.startsWith("--")) end(2, `UNRUN usage: ${n} needs a file`); return v; };
for (const a of argv) if (a.startsWith("--") && !FLAGS.includes(a)) end(2, `UNRUN usage: unknown flag ${a}`);
if (argv.includes("--baseline") && argv.includes("--write-baseline")) end(2, "UNRUN usage: use --baseline OR --write-baseline, not both");
const baselineFile = val("--baseline"), writeFile = val("--write-baseline");

if (argv.includes("--static")) {
  for (const n of SCALES) console.log(`scale ${n}: ${JSON.stringify(capPlan(n).map((c) => c.channels))}`);
  console.log(`rpc signatures: ${Object.keys(RPCS).length}`);
  end(0, "STATIC OK (no DB touched)");
}

let t;
try { t = resolveTarget(process.env); } catch (e) { end(2, `UNRUN refused target: ${e.message}`); }
// baseline file is validated BEFORE any DB access: a malformed/unknown/stale baseline is a FAIL, never silently skipped
let baseline;
if (baselineFile) {
  try { baseline = validateBaseline(JSON.parse(readFileSync(baselineFile, "utf8"))); } catch (e) { end(1, `FAIL ${e.message.startsWith("baseline_invalid") ? e.message : "baseline_unreadable"}`); }
}
const env = { PATH: process.env.PATH, PGHOST: t.host, PGPORT: t.port, PGDATABASE: t.db, PGUSER: t.user, PGCONNECT_TIMEOUT: "5", PGAPPNAME: "cp10-preflight",
  // pg_catalog-only search_path + every catalog/product name below is schema-qualified
  PGOPTIONS: "-c default_transaction_read_only=on -c statement_timeout=10000 -c lock_timeout=2000 -c idle_in_transaction_session_timeout=15000 -c search_path=pg_catalog" };
const q = (sql) => {
  const r = spawnSync("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-c", sql], { env, encoding: "utf8", timeout: 20000 });
  if (r.error) end(2, `UNRUN psql unavailable: ${r.error.code}`);
  if (r.status !== 0) end(1, `FAIL query: ${(r.stderr || "").split("\n")[0]}`);
  return r.stdout.trim();
};
const fails = [];
const check = (name, ok, detail = "") => { console.log(`${ok ? "PASS" : "FAIL"} ${name}${detail ? " " + detail : ""}`); if (!ok) fails.push(name); };

// 1. disposable identity GATE. Any failure stops here (exit 2 = refused target, UNRUN): no product catalog query, no baseline write.
//    transport=${t.transport}: a socket path has no server address; TCP must be a loopback address. Neither is a substitute for the database comment.
const idFails = [];
const idCheck = (name, ok) => { console.log(`${ok ? "PASS" : "FAIL"} identity:${name}`); if (!ok) idFails.push(name); };
idCheck("pg17", /^17\d{4}$/.test(q("show server_version_num")));
idCheck("db_comment", q("select coalesce(pg_catalog.shobj_description(oid,'pg_database'),'') from pg_catalog.pg_database where datname=pg_catalog.current_database()") === "cp10-disposable-fixture");
const addr = q("select coalesce(pg_catalog.host(pg_catalog.inet_server_addr()),'')");
idCheck(`server_addr_${t.transport}`, t.transport === "socket" ? addr === "" : ["127.0.0.1", "::1"].includes(addr));
if (idFails.length) end(2, `UNRUN identity gate failed (${idFails.join(",")}): refusing to query product catalogs; nothing written`);
// fresh-scope marker is a product-table read, so it runs only after the identity gate
check("no_cp10_fixture_rows_yet", q("select count(*) from public.workspaces where name like 'cp10-%'") === "0", "(fresh scope)");

// 2. installed CP08/CP07 identities, security, search_path, ACL + definition/ACL fingerprint (NO stub: must be the migrated functions)
const fp = {};
for (const fn of Object.keys(RPCS)) {
  const [s, n] = fn.split(".");
  const rows = JSON.parse(q(`select coalesce(pg_catalog.json_agg(pg_catalog.json_build_object('args',pg_catalog.pg_get_function_arguments(p.oid),'ret',pg_catalog.pg_get_function_result(p.oid),'secdef',p.prosecdef,'cfg',p.proconfig,
    'def',pg_catalog.md5(pg_catalog.pg_get_functiondef(p.oid)||coalesce(p.proacl::pg_catalog.text,'')),
    'pub',exists(select 1 from pg_catalog.aclexplode(coalesce(p.proacl,pg_catalog.acldefault('f',p.proowner))) a where a.grantee=0 and a.privilege_type='EXECUTE'),
    'anon',(select pg_catalog.has_function_privilege(r.oid,p.oid,'execute') from pg_catalog.pg_roles r where r.rolname='anon'),
    'authenticated',(select pg_catalog.has_function_privilege(r.oid,p.oid,'execute') from pg_catalog.pg_roles r where r.rolname='authenticated'),
    'service_role',(select pg_catalog.has_function_privilege(r.oid,p.oid,'execute') from pg_catalog.pg_roles r where r.rolname='service_role'))),'[]')::pg_catalog.text
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='${s}' and p.proname='${n}'`));
  const bad = rpcProblems(fn, rows);
  check(`rpc ${fn}`, bad.length === 0, bad.join(","));
  fp[fn] = bad.length === 0 ? rows[0].def : "missing";
}
const trg = q(`select t.tgenabled::pg_catalog.text||':'||fn.nspname::pg_catalog.text||'.'||pf.proname::pg_catalog.text from pg_catalog.pg_trigger t join pg_catalog.pg_class c on c.oid=t.tgrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace
  join pg_catalog.pg_proc pf on pf.oid=t.tgfoid join pg_catalog.pg_namespace fn on fn.oid=pf.pronamespace
  where n.nspname='public' and c.relname='social_channels' and t.tgname='social_channels_enabled_guard' and not t.tgisinternal`);
fp[TRIGGER_KEY] = trg || "missing";
check("guard_trigger_enabled", trg === "O:contentpilot_private.guard_channel_enabled");
const rls = q(`select pg_catalog.count(*) from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and c.relrowsecurity
  and c.relname in ('social_channels','cp08_approvals','pq_deliveries','cp08_channel_automation')`);
check("rls_enabled_core_tables", rls === "4");

// 3. real product limits (read, never lifted)
check("fn12_cap_120", quotaCheckOk(q(`select coalesce(pg_catalog.string_agg(pg_catalog.pg_get_constraintdef(c.oid),' ; '),'') from pg_catalog.pg_constraint c join pg_catalog.pg_class t on t.oid=c.conrelid join pg_catalog.pg_namespace n on n.oid=t.relnamespace
  where n.nspname='public' and t.relname='cp08_channel_automation' and c.contype='c' and pg_catalog.pg_get_constraintdef(c.oid) like '%daily_quota%'`)));
check("hubs_workspace_project_key", q(`select coalesce(pg_catalog.string_agg(a.attname::pg_catalog.text,',' order by k.ord),'') from pg_catalog.pg_constraint c join pg_catalog.pg_class t on t.oid=c.conrelid join pg_catalog.pg_namespace n on n.oid=t.relnamespace
  cross join lateral pg_catalog.unnest(c.conkey) with ordinality k(attnum,ord) join pg_catalog.pg_attribute a on a.attrelid=c.conrelid and a.attnum=k.attnum
  where n.nspname='public' and t.relname='hubs' and c.conname='hubs_workspace_project_key' and c.contype='u'`) === HUB_UNIQUE_COLS);

// 4. Dubai clock window (server time, no clock change)
const mins = Number(q("select (pg_catalog.date_part('hour', pg_catalog.now() at time zone 'Asia/Dubai')*60+pg_catalog.date_part('minute', pg_catalog.now() at time zone 'Asia/Dubai'))::pg_catalog.int4"));
const cw = clockWindow(mins);
if (!cw.ok) end(2, `UNRUN clock ${cw.reason}: ${cw.remaining} min to Dubai midnight`);
check("dubai_clock_window", true, `remaining=${cw.remaining}min`);

// 5. baseline. Stage semantics: --write-baseline = BEFORE any fixture setup (this stage has none); --baseline = AFTER setup/measurement, must equal.
//    Written only when EVERY check above passed; 'wx' never overwrites an existing file; a partial file is never produced on failure.
if (baseline) { const d = fingerprintDiff(baseline, fp); check("fingerprint_matches_baseline", d.length === 0, d.join(",")); }
if (fails.length) end(1, `FAIL ${fails.join(",")}`);
if (writeFile) {
  try { writeFileSync(writeFile, makeBaseline(fp), { flag: "wx" }); } catch (e) { end(1, `FAIL baseline_not_written:${e.code ?? e.message}`); }
}
end(0, "PREFLIGHT PASS (read-only; fixtures/measurement UNRUN)");
