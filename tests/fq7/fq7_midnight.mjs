#!/usr/bin/env node
// FQ-7 Dubai-midnight lock-wait harness (docs/architecture/FQ7_MIDNIGHT_DESIGN.md rev. 3, issue #182). Disposable PG17 only, psql only, real clock.
//   FQ7_MODE=rehearsal|live CP10_ACK=... CP10_DB_HOST=<socket dir> CP10_DB_NAME=cp10_x node tests/fq7/fq7_midnight.mjs
//   live: FQ7_B_UTC=2026-12-31T20:00:00Z (must be 20:00:00 UTC; the run waits until B-90 s, refuses when less than 5 min remain).
// Exit: 0 PASS (live) / REHEARSAL-PASS (rehearsal), 1 FAIL, 2 UNRUN. UNRUN is never PASS; a rehearsal is never FQ-7 PASS.
// The DB must already be migrated (same bootstrap as cp10-stage-d-pg17.yml). Product functions are only CALLED; their bodies are hashed before/after.
import { spawn, spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { redact, resolveTarget } from "../cp10/lib.mjs";
import { fixtureSql, ids } from "../cp10/stage_d.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const SQL = join(HERE, "..", "cp10", "sql");
const WRAPPERS = join(HERE, "..", "db", "99h0_cp06_legacy_fixture_wrappers.sql");
const MODE = process.env.FQ7_MODE ?? "";
const say = (m) => console.log(redact(String(m)));
const end = (v, why = "") => { say(`RESULT ${v}${why ? " " + why : ""}${MODE === "rehearsal" ? " NOT-A-MIDNIGHT-CROSSING" : ""}`); process.exit(v === "FAIL" ? 1 : v === "UNRUN" ? 2 : 0); };
if (!["rehearsal", "live"].includes(MODE)) end("UNRUN", "usage: FQ7_MODE=rehearsal|live");
if (/[\s'"\\]/.test(HERE)) end("UNRUN", "repo path must not contain spaces, quotes or backslashes");

let T;
try { T = resolveTarget(process.env); } catch (e) { end("UNRUN", `target refused: ${e.message}`); }
const env = (app) => ({ PATH: process.env.PATH, PGHOST: T.host, PGPORT: T.port, PGDATABASE: T.db, PGUSER: T.user, PGCONNECT_TIMEOUT: "5", PGAPPNAME: app,
  PGOPTIONS: "-c statement_timeout=120000 -c idle_in_transaction_session_timeout=120000" });
const ARGS = ["-X", "-q", "-At", "-F", "|", "-v", "ON_ERROR_STOP=0"];
const psql = (sql, app = "fq7_setup", stop = true) => {
  const r = spawnSync("psql", [...ARGS.slice(0, -1), `ON_ERROR_STOP=${stop ? 1 : 0}`], { input: sql, env: env(app), encoding: "utf8", maxBuffer: 64 << 20 });
  if (r.error) end("UNRUN", `psql: ${r.error.code}`);
  return { out: r.stdout, err: r.stderr, status: r.status };
};
const dubai = (ms) => new Date(ms + 4 * 3600e3).toISOString(); // Asia/Dubai has no DST: UTC+4
const dubaiDate = (ms) => dubai(ms).slice(0, 10);
const dubaiMin = (ms) => { const s = dubai(ms); return Number(s.slice(11, 13)) * 60 + Number(s.slice(14, 16)); };
const sleepUntil = (ms) => new Promise((r) => setTimeout(r, Math.max(0, ms - Date.now())));

// ---- clock: server time is the reference; host skew > 2 s => UNRUN ----
const srvMs = () => { const t0 = Date.now(); const o = psql("select (extract(epoch from clock_timestamp()) * 1000)::bigint;").out.trim(); return { srv: Number(o), host: (t0 + Date.now()) / 2 }; };
const c0 = srvMs();
if (!Number.isFinite(c0.srv)) end("UNRUN", "server clock unreadable");
const skew = c0.srv - c0.host;
if (Math.abs(skew) > 2000) end("UNRUN", `host/server clock skew ${skew} ms > 2000`);
const now = () => Date.now() + skew; // server-time estimate

// ---- boundary B ----
let B;
if (MODE === "live") {
  B = Date.parse(process.env.FQ7_B_UTC ?? "");
  if (!Number.isFinite(B) || new Date(B).toISOString().slice(11) !== "20:00:00.000Z") end("UNRUN", "FQ7_B_UTC must be YYYY-MM-DDT20:00:00Z");
  if (B - now() < 6 * 60e3) end("UNRUN", "less than 6 min before B: not ready in time");
  if (B - now() > 6 * 3600e3) end("UNRUN", "B more than 6 h ahead");
} else {
  B = Math.ceil((now() + 150e3) / 60e3) * 60e3; // next minute boundary >= 150 s ahead (setup fits before claim at B-70 s)
  if (dubaiMin(B) === 0 || dubaiMin(B) >= 1439) B += 2 * 60e3; // never a real crossing; window_end_min stays in 1..1440
}
const D = dubaiDate(B - 1500), D1 = dubaiDate(B + 1500);
if (MODE === "live" && D === D1) end("UNRUN", "live B is not a Dubai day boundary");
if (MODE === "rehearsal" && D !== D1) end("UNRUN", "rehearsal must not cross a Dubai day");
const bit = (ms) => 1 << ((new Date(ms + 4 * 3600e3).getUTCDay() + 6) % 7); // days_mask bit 0 = Monday
const maskD = bit(B - 1500), maskBoth = maskD | bit(B + 1500);
say(`FQ7 mode=${MODE} B=${new Date(B).toISOString()} (Dubai ${dubai(B).slice(0, 19)}) D=${D} D1=${D1} skew_ms=${skew}`);

// ---- cases: one workspace each (idx 41..48); n = idx*100 + k ----
// live: weekday masks. rehearsal: mask 127 and, for the "deny after B" cases, window_end_min = Dubai minute of B (end exclusive).
const endB = dubaiMin(B);
const C = {
  A: { idx: 41, ch: 2, mask: maskBoth, wend: 1440 },
  B: { idx: 42, ch: 1, mask: maskD, wend: 1440, rEnd: endB },
  C: { idx: 43, ch: 2, mask: maskBoth, wend: 1440 },
  R: { idx: 44, ch: 1, mask: maskBoth, wend: 1440, noSend: true },
  AB: { idx: 45, ch: 1, mask: maskBoth, wend: 1440 },
  K0: { idx: 46, ch: 1, mask: maskD, wend: 1440 },
  K1: { idx: 47, ch: 1, mask: maskD, wend: 1440, rEnd: endB },
  K2: { idx: 48, ch: 1, mask: maskBoth, wend: 1440 },
};
for (const c of Object.values(C)) { c.id = ids(c.idx); c.n = Array.from({ length: c.ch }, (_, k) => c.idx * 100 + k); if (MODE === "rehearsal") { c.mask = 127; if (c.rEnd) c.wend = c.rEnd; } }
function val0(out, tag) { return out.split("\n").find((l) => l.startsWith(tag + "|"))?.split("|")[1] ?? null; }
const FUNCS = ["public.pq_begin_send(uuid,uuid,bigint)", "contentpilot_private.cp08_authorize(uuid,boolean)", "contentpilot_private.cp08_quota_reserve(uuid,integer)",
  "public.pq_abort_before_call(uuid,uuid,bigint,text)", "public.set_sports_automation_mode(uuid,uuid,uuid,text,integer,integer,integer)", "public.set_sports_delivery_route(uuid,uuid,text,uuid)"];
const hashSql = `select string_agg(f || '=' || md5(pg_get_functiondef(f::regprocedure)), ' ' order by f) from unnest(array[${FUNCS.map((f) => `'${f}'`).join(",")}]) f;`;

// ---- preflight: PG 17.x and product function hashes BEFORE any fixture ----
const pre = psql(`select 'VER', current_setting('server_version_num');\nselect 'HASH', (${hashSql.slice(0, -1)});`, "fq7_pre");
const verNum = Number(val0(pre.out, "VER"));
const hash0 = val0(pre.out, "HASH") ?? "";
if (!(verNum >= 170000 && verNum < 180000)) end("UNRUN", `server_version_num ${verNum} is not 17.x`);
if (!/^(\S+=[0-9a-f]{32} ?){6}$/.test(hash0)) end("UNRUN", "product function hashes unreadable");
say(`PREFLIGHT pg=${verNum} functions_md5=${hash0}`);
if (MODE === "live") { say(`waiting until B-5 min for setup`); await sleepUntil(B - 300e3 - skew); }

// ---- setup: fixtures (CP10 SQL), per-channel config through the real setter, enqueue + release ----
const head = ["\\set ON_ERROR_STOP on", "\\o /dev/null", `\\set dir ${SQL}`, `\\i ${SQL}/00_helpers.sql`, `\\i ${WRAPPERS}`, "\\set pv 'cp05-2026-12-08'",
  "\\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'"].join("\n");
const L = [head];
for (const c of Object.values(C)) {
  const fx = fixtureSql({ idx: c.idx, mode: "auto", hubs: [{ channels: c.ch, hubCap: 10, platformCap: 10, fn12: 10, nBase: c.n[0] }] });
  L.push(fx.split("\n").filter((l) => !l.endsWith("/25_chanauto.sql") && !l.startsWith("select ch from items where n =")).join("\n"));
  const cfg = JSON.stringify({ participates: true, configured_mode: "auto", auto_persistent_opt_in: true, window_start_min: 0, window_end_min: c.wend, days_mask: c.mask, min_gap_minutes: 5, daily_quota: 1 });
  for (const n of c.n) L.push(`select ch from items where n = ${n} \\gset`, "set role authenticated; select pg_temp.as_user(:'owner');",
    `select pg_temp.ok(r ->> 'result' is distinct from 'conflict' and r ->> 'result' is not null, 'FQ7 config n=${n} ' || r::text) from (select public.cp08_set_channel_automation(:'ch', null, '${cfg}'::jsonb) r) x;`, "reset role;");
  if (c.noSend) L.push("set role authenticated; select pg_temp.as_user(:'owner'); select public.set_sports_automation_mode(:'ws', :'proj', :'dest', 'off', 10); reset role;");
  else for (const n of c.n) L.push(`\\set ws '${c.id.ws}'`, `\\set worker '${c.id.worker}'`, `\\set mgr '${c.id.mgr}'`, "\\set pmode auto", `\\set pn ${n}`, `\\i ${SQL}/45_up.sql`);
}
L.push("\\o", `select 'ITEM', n, ws, hub, proj, ch, coalesce(d::text, '-'), enq, rel from items order by n;`,
  `select 'DEST', i.ws, r.destination_id from (select distinct ws, proj from items) i join contentpilot_private.sports_delivery_routes r on (r.workspace_id, r.project_id) = (i.ws, i.proj);`,
  `select 'HASH2', (${hashSql.slice(0, -1)});`);
const t0 = Date.now();
const S = psql(L.join("\n"));
if (S.status !== 0) {
  say(S.err.split("\n").filter((l) => /ERROR|ASSERTION/.test(l)).slice(0, 5).join("\n"));
  if (/duplicate key/.test(S.err)) end("UNRUN", "database is not fresh (fixture ids already exist): use a newly migrated cp10_* database per run");
  end("FAIL", "setup failed");
}
const item = {}; const dest = {};
for (const l of S.out.split("\n")) {
  const f = l.split("|");
  if (f[0] === "ITEM") item[f[1]] = { n: Number(f[1]), ws: f[2], hub: f[3], proj: f[4], ch: f[5], d: f[6], enq: f[7], rel: f[8] };
  if (f[0] === "DEST") dest[f[1]] = f[2];
  if (f[0] === "HASH2" && f[1] !== hash0) end("FAIL", "product function bodies changed during setup");
}
for (const c of Object.values(C)) for (const n of c.n) if (!item[n] || (!c.noSend && item[n].d === "-")) end("FAIL", `setup item ${n} missing (${item[n]?.enq ?? "-"}/${item[n]?.rel ?? "-"})`);
say(`PASS setup in ${((Date.now() - t0) / 1000).toFixed(1)}s (${Object.keys(item).length} items, ${Object.keys(dest).length} routes)`);
if (now() > B - 75e3) end("UNRUN", "setup finished too late (needs B-75 s)");

// ---- expected advisory keys (signed bigint -> classid/objid as unsigned 32-bit) ----
const keyOf = (txt) => { const k = BigInt(psql(`select hashtextextended('${txt}', 0);`).out.trim()); const u = BigInt.asUintN(64, k); return `${u >> 32n}:${u & 0xffffffffn}:1:false`; };
const iA = item[C.A.n[1]], iB = item[C.B.n[0]];
const KEY_A = keyOf(`cp08_quota:${iA.ws}:${iA.proj}:${D}`), KEY_B = keyOf(`automation:${iB.ws}${iB.proj}`);

// ---- timed sessions ----
const asWorker = (c) => `set role authenticated;\nselect set_config('request.jwt.claim.sub', '${c.id.worker}', false) \\g /dev/null`;
const asOwner = (c) => `set role authenticated;\nselect set_config('request.jwt.claim.sub', '${c.id.owner}', false) \\g /dev/null`;
const live = []; // running children
function session(app) { // a psql reading stdin; resolves with its output when stdin is closed and it exits
  const p = spawn("psql", ARGS, { env: env(app), stdio: ["pipe", "pipe", "pipe"] });
  let out = "", err = ""; p.stdout.on("data", (b) => (out += b)); p.stderr.on("data", (b) => (err += b));
  const done = new Promise((r) => p.on("close", (code) => r({ app, out, err, code })));
  live.push(p);
  return { send: (s) => p.stdin.write(s + "\n"), close: () => p.stdin.end(), done };
}
const tsLine = (tag) => `select '${tag}', (extract(epoch from clock_timestamp()) * 1000)::bigint, (extract(epoch from statement_timestamp()) * 1000)::bigint, (extract(epoch from transaction_timestamp()) * 1000)::bigint, (clock_timestamp() at time zone 'Asia/Dubai')::text;`;
const beginSend = (c, it) => [tsLine("T0"), `select 'R', public.pq_begin_send('${it.d}', '${it.tok}', ${it.fence})::text;`, tsLine("T1")].join("\n");
async function at(ms, app, sql) { await sleepUntil(ms - skew); const s = session(app); s.send(sql); s.close(); return s.done; }
process.on("exit", () => { for (const p of live) try { p.kill("SIGKILL"); } catch { /* gone */ } });

// claim at B-70 s (lease 120 s), one worker per workspace
await sleepUntil(B - 70e3 - skew);
for (const c of Object.values(C)) {
  if (c.noSend) continue;
  const r = psql(`${asWorker(c)}\nselect 'CLAIM', e ->> 'delivery_id', e ->> 'lease_token', e ->> 'fence' from jsonb_array_elements(public.pq_claim_deliveries('${c.id.ws}', 10)) e;`, `fq7_claim_${c.idx}`);
  for (const l of r.out.split("\n")) { const f = l.split("|"); if (f[0] === "CLAIM") for (const n of c.n) if (item[n].d === f[1]) Object.assign(item[n], { tok: f[2], fence: f[3] }); }
  for (const n of c.n) if (!item[n].tok) end("UNRUN", `claim failed for item ${n} (${r.err.trim().slice(0, 120)})`);
}
say(`PASS claimed at ${dubai(now()).slice(11, 19)} Dubai`);

const runs = {};
const it = (k, j = 0) => item[C[k].n[j]];
// AB: reserve day D well before B; abort after B
runs.AB0 = await at(B - 65e3, "fq7_AB_send", `${asWorker(C.AB)}\n${beginSend(C.AB, it("AB"))}`);
const pK0 = at(B - 20e3, "fq7_K0", `${asWorker(C.K0)}\n${beginSend(C.K0, it("K0"))}`);
// holders A, C (begin_send kept open) and B (mode setter kept open), entered at B-5 s
await sleepUntil(B - 6e3 - skew);
const hA = session("fq7_A_h"), hC = session("fq7_C_h"), hB = session("fq7_B_h");
await sleepUntil(B - 5e3 - skew);
hA.send(`${asWorker(C.A)}\nbegin;\n${beginSend(C.A, it("A", 0))}`);
hC.send(`${asWorker(C.C)}\nbegin;\n${beginSend(C.C, it("C", 0))}`);
hB.send(`${asOwner(C.B)}\nbegin;\n${tsLine("T0")}\nselect 'R', public.set_sports_automation_mode('${iB.ws}', '${iB.proj}', '${dest[iB.ws]}', 'auto', 10);\n${tsLine("T1")}`);
// sampler B-3.5 s .. B+3 s, every 100 ms (stats snapshot cleared each loop)
const sampler = at(B - 3.5e3, "fq7_sampler", `do $$ declare t timestamptz := clock_timestamp() + interval '6.5 seconds'; r record; begin
while clock_timestamp() < t loop
  perform pg_stat_clear_snapshot();
  for r in select a.application_name app, a.pid, coalesce(a.wait_event_type, '-') wt, coalesce(a.wait_event, '-') we, pg_blocking_pids(a.pid)::text bp,
      coalesce((select string_agg(l.classid || ':' || l.objid || ':' || l.objsubid || ':' || l.granted, ',') from pg_locks l where l.pid = a.pid and l.locktype = 'advisory'), '-') lk
      from pg_stat_activity a where a.application_name like 'fq7\\_%' and a.application_name <> 'fq7_sampler' loop
    raise notice 'S|%|%|%|%|%|%|%', (extract(epoch from clock_timestamp()) * 1000)::bigint, r.app, r.pid, r.wt, r.we, r.bp, r.lk;
  end loop;
  perform pg_sleep(0.1);
end loop; end $$;`);
const PID_SQL = "select 'PID', pg_backend_pid();"; // printed by each holder for the proof
hA.send(PID_SQL); hB.send(PID_SQL); hC.send(PID_SQL);
const pR1 = at(B - 2e3, "fq7_R1", `${asOwner(C.R)}\n${tsLine("T0")}\nselect 'R', public.set_sports_delivery_route('${it("R").ws}', '${it("R").proj}', 'legacy', null);\nreset role;\nselect 'SETAT', (extract(epoch from updated_at) * 1000)::bigint, route from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = ('${it("R").ws}', '${it("R").proj}');`);
const pAw = at(B - 1.5e3, "fq7_A_w", `${asWorker(C.A)}\n${beginSend(C.A, it("A", 1))}`);
const pBw = at(B - 1.5e3, "fq7_B_w", `${asWorker(C.B)}\n${beginSend(C.B, it("B"))}`);
await sleepUntil(B + 500 - skew);
hA.send(`${tsLine("TC")}\ncommit;`); hA.close(); hB.send(`${tsLine("TC")}\ncommit;`); hB.close();
const pCw = at(B + 1e3, "fq7_C_w", `${asWorker(C.C)}\n${beginSend(C.C, it("C", 1))}`);
const pR2 = at(B + 2e3, "fq7_R2", `${asOwner(C.R)}\n${tsLine("T0")}\nselect 'R', public.set_sports_delivery_route('${it("R").ws}', '${it("R").proj}', 'dynamic', '${it("R").ch}');\nreset role;\nselect 'SETAT', (extract(epoch from updated_at) * 1000)::bigint, route from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = ('${it("R").ws}', '${it("R").proj}');`);
const pAB = at(B + 2e3, "fq7_AB_abort", `${asWorker(C.AB)}\n${tsLine("T0")}\nselect 'R', public.pq_abort_before_call('${it("AB").d}', '${it("AB").tok}', ${it("AB").fence}, 'not_scheduled')::text;\n${tsLine("T1")}`);
await sleepUntil(B + 3e3 - skew);
hC.send(`${tsLine("TC")}\ncommit;`); hC.close();
const pK1 = at(B + 5e3, "fq7_K1", `${asWorker(C.K1)}\n${beginSend(C.K1, it("K1"))}`);
const pK2 = at(B + 5e3, "fq7_K2", `${asWorker(C.K2)}\n${beginSend(C.K2, it("K2"))}`);
Object.assign(runs, { K0: await pK0, R1: await pR1, Aw: await pAw, Bw: await pBw, Cw: await pCw, R2: await pR2, AB: await pAB, K1: await pK1, K2: await pK2,
  Ah: await hA.done, Bh: await hB.done, Ch: await hC.done, S: await sampler });
if (now() > B + 120e3) end("UNRUN", "past B+120 s");

// ---- evidence ----
const rows = (o, tag) => o.out.split("\n").filter((l) => l.startsWith(tag + "|")).map((l) => l.split("|"));
const val = (o, tag) => rows(o, tag)[0]?.[1] ?? null;
const ts = (o, tag) => Number(rows(o, tag)[0]?.[1] ?? NaN);
for (const [k, o] of Object.entries(runs)) {
  if (k === "S") continue;
  say(`EVIDENCE ${k} T0=${val(o, "T0") ?? "-"} T1=${val(o, "T1") ?? "-"} TC=${val(o, "TC") ?? "-"} dubai0=${rows(o, "T0")[0]?.[4] ?? "-"} R=${(val(o, "R") ?? "-").slice(0, 160)}${o.err.trim() ? " ERR=" + o.err.trim().split("\n")[0].slice(0, 160) : ""}`);
}
// a lost database (connection refused, FATAL at connect) is an environment fault: UNRUN, never FAIL or PASS
const lost = Object.entries(runs).filter(([, o]) => /connection to server|could not connect|FATAL:/.test(o.err)).map(([k]) => k);
if (lost.length) end("UNRUN", `environment: database connection lost for ${lost.join(",")}`);
const samples = runs.S.err.split("\n").map((l) => l.replace(/^NOTICE:\s*/, "")).filter((l) => l.startsWith("S|")).map((l) => { const f = l.split("|"); return { t: Number(f[1]), app: f[2], pid: f[3], wt: f[4], we: f[5], bp: f[6], lk: f[7] }; });
say(`EVIDENCE sampler ${samples.length} samples`);
const proof = (w, h, key) => {
  const hp = val(runs[h], "PID");
  const hit = (s) => s.app === w && s.wt === "Lock" && s.lk.split(",").includes(key) && s.bp.replace(/[{}]/g, "").split(",").includes(hp);
  const p1 = samples.find((s) => s.t < B && hit(s)), p2 = samples.find((s) => s.t > B && hit(s) && s.pid === p1?.pid);
  if (p1) say(`EVIDENCE PROOF-1 ${w} pid=${p1.pid} t=B${p1.t - B}ms key=${key} holder=${hp}`);
  if (p2) say(`EVIDENCE PROOF-2 ${w} pid=${p2.pid} t=B+${p2.t - B}ms`);
  return Boolean(p1 && p2);
};
const ws = Object.values(C).map((c) => `'${c.id.ws}'`).join(",");
const E = psql(`select 'EV', d.id, d.state, coalesce(d.held_reason, '-'), coalesce((select string_agg(q.kind || '@' || q.dubai_day, ',' order by q.kind, q.dubai_day, q.scope_kind) from contentpilot_private.cp08_quota_events q where q.delivery_id = d.id), '-') from public.pq_deliveries d where d.workspace_id in (${ws});
select 'LEDGER', count(*) filter (where used < 0), count(*) filter (where dubai_day not in ('${D}', '${D1}')), coalesce(string_agg(distinct dubai_day::text, ','), '-') from contentpilot_private.cp08_quota_ledger where workspace_id in (${ws});
select 'LEDGER_AB', coalesce(sum(used), -1) from contentpilot_private.cp08_quota_ledger where workspace_id = '${C.AB.id.ws}' and dubai_day = '${D}';
select 'APPROVALS', count(*) from public.cp08_approvals where workspace_id in (${ws});
select 'HASH', (${hashSql.slice(0, -1)});`, "fq7_collect");
if (E.status !== 0 || !rows(E, "LEDGER").length) end("UNRUN", `environment: evidence query failed (${E.err.trim().split("\n")[0]?.slice(0, 120) ?? ""})`);
const ev = Object.fromEntries(rows(E, "EV").map((f) => [f[1], { state: f[2], held: f[3], q: f[4] }]));
const evOf = (k, j = 0) => ev[it(k, j).d] ?? { state: "-", held: "-", q: "-" };
const four = (day) => ["reserved", "reserved", "reserved", "reserved"].map((x) => `${x}@${day}`).join(",");
const res = (o) => { try { return JSON.parse(val(o, "R")); } catch { return null; } };
const checks = [], timed = []; // timed = depends on the waiter really crossing B; a timing miss makes the run UNRUN, not FAIL
const ok = (c, m, dep = false) => { (dep ? timed : checks).push(Boolean(c)); say(`${c ? "PASS" : dep ? "FAIL(timing-dependent)" : "FAIL"} ${m}`); };
const [lg] = rows(E, "LEDGER");

// A: waiter entered before B, released after B, wait < 3 s, PROOF; quota day per source (S4) is D
const aT0 = ts(runs.Aw, "T0"), aT1 = ts(runs.Aw, "T1");
const crossA = aT0 < B && aT1 > B;
ok(res(runs.Ah)?.result === "sending" && evOf("A", 0).q === four(D), `A holder A0 allowed, 4 reserved @${D} (${evOf("A", 0).q})`);
ok(res(runs.Aw)?.result === "sending", `A waiter A1 allowed after the wait (${val(runs.Aw, "R") ?? runs.Aw.err.trim().slice(0, 80)})`, true);
say(`FINDING S4: A1 reserved on ${evOf("A", 1).q} (entered ${dubai(aT0).slice(11, 23)} Dubai, returned ${dubai(aT1).slice(11, 23)} Dubai, waited ${aT1 - aT0} ms)`);
ok(evOf("A", 1).q === four(D), `A1 quota day matches CURRENT source S4 (day at entry = ${D}); a product fix of S4 would change this expectation`, true);
const pA = proof("fq7_A_w", "Ah", KEY_A);
// B: guard reads the clock after G3
const bT0 = ts(runs.Bw, "T0"), bT1 = ts(runs.Bw, "T1");
const crossB = bT0 < B && bT1 > B;
ok(res(runs.Bh) !== null || val(runs.Bh, "R") !== null, `B holder mode setter auto->auto returned (${val(runs.Bh, "R") ?? runs.Bh.err.trim().slice(0, 80)})`);
ok(res(runs.Bw)?.result === "held" && res(runs.Bw)?.reason === "not_scheduled" && evOf("B").q === "-", `B waiter held/not_scheduled, 0 quota events (${val(runs.Bw, "R") ?? runs.Bw.err.trim().slice(0, 80)})`, true);
const pB = proof("fq7_B_w", "Bh", KEY_B);
// C: entered after B, not blocked, new day
const cT0 = ts(runs.Cw, "T0"), cT1 = ts(runs.Cw, "T1");
ok(res(runs.Ch)?.result === "sending" && evOf("C", 0).q === four(D), `C holder C0 4 reserved @${D}`);
// rehearsal: D = D1, so C1 takes the SAME day key and must wait for the C0 holder (commit at B+3 s); live: new-day key, no wait (S5)
const cBlocked = samples.some((s) => s.app === "fq7_C_w" && s.wt === "Lock");
ok(cT0 > B && res(runs.Cw)?.result === "sending" && evOf("C", 1).q === four(D1) && (MODE === "live" ? cT1 - cT0 < 1000 && !cBlocked : cBlocked),
  `C waiter entered after B, ${MODE === "live" ? "not blocked" : "blocked on the same-day key (rehearsal)"} (${cT1 - cT0} ms, lock samples=${cBlocked}), 4 reserved @${D1} (${evOf("C", 1).q})`);
// R: route setter before/after B; set_at = entry clock, no day logic
const r1 = rows(runs.R1, "SETAT")[0], r2 = rows(runs.R2, "SETAT")[0];
ok(r1 && r2 && val(runs.R1, "R") !== null && val(runs.R2, "R") !== null && !runs.R1.err.trim() && !runs.R2.err.trim() && Number(r1[1]) < B && Number(r2[1]) > B && r1[2] === "legacy" && r2[2] === "dynamic", `R route setter ok on both sides, updated_at = entry clock (updated_at B${r1 ? Number(r1[1]) - B : "?"}ms -> legacy, B+${r2 ? Number(r2[1]) - B : "?"}ms -> dynamic)`);
// AB: abort after B releases the stored day only
ok(res(runs.AB0)?.result === "sending" && res(runs.AB)?.result === "aborted" && evOf("AB").q === `released_precall@${D},released_precall@${D},released_precall@${D},released_precall@${D},${four(D)}` && Number(val(E, "LEDGER_AB")) === 0,
  `AB abort after B released @${D} only, day-${D} used back to 0 (${evOf("AB").q})`);
// controls
ok(res(runs.K0)?.result === "sending" && evOf("K0").q === four(D), `K0 before B allowed @${D}`);
ok(res(runs.K1)?.result === "held" && res(runs.K1)?.reason === "not_scheduled" && evOf("K1").q === "-", `K1 after B held/not_scheduled (${val(runs.K1, "R")})`);
ok(res(runs.K2)?.result === "sending" && evOf("K2").q === four(D1), `K2 after B allowed @${D1} (${evOf("K2").q})`);
// invariants
ok(lg && lg[1] === "0" && lg[2] === "0", `ledger: no negative used, no day outside {${D}, ${D1}} (days ${lg?.[3]})`);
ok(val(E, "APPROVALS") === "0", "no approval rows (all Auto)");
ok(!Object.values(runs).some((o) => /stale_lease|CP710/.test(o.err)), "no stale lease");
ok(val(E, "HASH") === hash0 && hash0, "product function bodies unchanged (md5 before = after)");

const timingOk = crossA && crossB && pA && pB;
say(`TIMING A cross=${crossA} wait=${aT1 - aT0}ms proof=${pA}; B cross=${crossB} wait=${bT1 - bT0}ms proof=${pB}`);
if (checks.includes(false)) end("FAIL");
if (!timingOk) end("UNRUN", "harness timing: crossing or PROOF-1/2 missing");
if (timed.includes(false)) end("FAIL");
end(MODE === "live" ? "PASS" : "REHEARSAL-PASS");
