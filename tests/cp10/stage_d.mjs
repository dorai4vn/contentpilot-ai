#!/usr/bin/env node
// CP10 Stage D harness (docs/architecture/CP10_DESIGN.md section 11). Disposable PG17 only, psql only, no network, no secrets, no new dependency.
//   CP10_ACK=... CP10_DB_HOST=<socket dir> CP10_DB_NAME=cp10_x RUNG=r1|r10|r90|r250|r500|r50_hot|faults|f8 node tests/cp10/stage_d.mjs
// Exit: 0 PASS, 1 FAIL, 2 UNRUN (refused target / no psql / clock window / preflight refusal). UNRUN is never PASS.
// The DB must already be migrated and carry the comment 'cp10-disposable-fixture' (checked by tests/cp10/preflight.mjs, run first).
import { spawn, spawnSync } from "node:child_process";
import { mkdtempSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { compareReadback, capPlan, redact, resolveTarget } from "./lib.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const SQL = join(HERE, "sql");
// psql \i takes an unquoted path: refuse checkouts whose path would split it
if (/[\s'"\\]/.test(HERE)) { console.log("UNRUN usage: repo path must not contain spaces, quotes or backslashes"); process.exit(2); }
const WRAPPERS = join(HERE, "..", "db", "99h0_cp06_legacy_fixture_wrappers.sql"); // test-only cp06_test.* helpers (read-only include; same as every CP06/CP10 fixture)
export const EXIT = { PASS: 0, FAIL: 1, UNRUN: 2 };
export const exitCode = (s) => EXIT[s] ?? EXIT.UNRUN; // anything unknown is UNRUN, never PASS
export const combine = (st) => (st.includes("FAIL") ? "FAIL" : st.length === 0 || st.includes("UNRUN") ? "UNRUN" : "PASS");
export const HOT_FN12 = 120;
const WAVE_BUDGET_S = Number(process.env.CP10_WAVE_BUDGET_S ?? 900); // wall-clock budget per mode; exceeded => UNRUN
export const RUNGS = { r1: { n: 1 }, r10: { n: 10 }, r90: { n: 90 }, r250: { n: 250 }, r500: { n: 500 }, r50_hot: { n: 50, hot: true } };
export const OTHER = ["faults", "f8"];
export const ALL_RUNGS = [...Object.keys(RUNGS), ...OTHER];

/** Per-HUB plan. Normal rungs = capPlan (topology and caps exactly as section 2). Hot = one HUB with 50 channels (default per-HUB channel cap, MULTI_CHANNEL_ROUTE_DESIGN section 6); HUB/platform cap 50, FN12 stays 120. */
export function hubPlan(rung) {
  const r = RUNGS[rung];
  if (!r) throw new Error(`unknown_rung:${rung}`);
  if (r.hot) return [{ channels: r.n, hubCap: r.n, platformCap: r.n, fn12: HOT_FN12 }];
  return capPlan(r.n).map((p) => ({ channels: p.channels, hubCap: p.hubCap, platformCap: p.platformCap, fn12: p.fn12Daily }));
}
/** Exact expectation per mode (section 11.1). Hot too: its 50 channels sit at/below every cap, so all 50 must send. */
export function expectedCounts(rung) {
  const r = RUNGS[rung];
  if (!r) throw new Error(`unknown_rung:${rung}`);
  return { hot: !!r.hot, n: r.n, sent: r.n, held: 0, refused: 0, ledger: r.n, attempts: r.n, mock: r.n };
}
/** Problems of one COUNTS record against the expectation; [] = PASS. */
export function checkCounts(rung, c) {
  const e = expectedCounts(rung), bad = [];
  if (!c) return ["counts_missing"];
  for (const k of ["sent", "held", "refused", "ledger", "attempts", "mock"]) if (c[k] !== e[k]) bad.push(`${k}:${c[k]}!=${e[k]}`);
  if (c.mock > c.n) bad.push("duplicate_send"); // never more mock calls than deliveries
  return bad;
}
/** Parse the psql stderr stream (RAISE NOTICE + errors) into structured evidence. Pure. */
export function parseOutput(text) {
  const o = { budget: false, stuck: false, checks: [], counts: null, f8: null, readbacks: [], mocked: [], typed: [], reasons: [], infos: [], phases: [], errors: [] };
  const num = (s) => Object.fromEntries([...s.matchAll(/(\w+)=(-?\d+)/g)].map((m) => [m[1], Number(m[2])]));
  for (const line of String(text).split("\n")) {
    const mm = /NOTICE:\s+(.*)$/.exec(line);
    if (mm) {
      const m = mm[1];
      if (m.startsWith("ok - ")) o.checks.push({ ok: true, name: m.slice(5) });
      else if (m.startsWith("COUNTS ")) o.counts = num(m);
      else if (m.startsWith("F8COUNTS ")) o.f8 = num(m);
      else if (m.startsWith("BUDGET_EXCEEDED")) o.budget = true;
      else if (m.startsWith("STUCK_QUEUED")) o.stuck = true;
      else if (m.startsWith("READBACK ")) { try { o.readbacks.push(JSON.parse(m.slice(9))); } catch { o.errors.push("readback_unparsable"); } }
      else if (m.startsWith("MOCKED ")) o.mocked.push(m.slice(7).trim());
      else if (m.startsWith("TYPED ")) o.typed.push(m.slice(6).trim());
      else if (m.startsWith("REASON ")) o.reasons.push(m.slice(7));
      else if (m.startsWith("INFO ")) o.infos.push(m.slice(5));
      else if (m.startsWith("PHASE ")) { const p = /^PHASE (\S+) ([\d.]+)/.exec(m); if (p) o.phases.push({ name: p[1], t: Number(p[2]) }); }
      continue;
    }
    const em = /ERROR:\s+(.*)$/.exec(line);
    if (em) { const m = em[1]; if (m.startsWith("ASSERTION FAILED: ")) o.checks.push({ ok: false, name: m.slice(18) }); else o.errors.push(m); }
  }
  return o;
}
/** Duplicate-send detector over MOCKED delivery ids. */
export const duplicateMocks = (ids) => ids.filter((x, i) => ids.indexOf(x) !== i);
/** Readback problems: planned per HUB (creation order) vs what the DB reports. */
// F8 verdict from the reconcile counts (73_f8_count.sql) and the sessions' MOCKED/TYPED notices
export function f8Problems(f, mocked, typed) {
  const bad = [];
  if (duplicateMocks(mocked).length) bad.push("duplicate_send");
  if (!f) return [...bad, "counts_missing"];
  if (f.sent + f.held + f.deferred + f.stuck + f.refused !== f.n) bad.push("accounting");
  if (mocked.length !== f.sent) bad.push(`mocked!=sent:${mocked.length}!=${f.sent}`); // MOCK always succeeds: a call without a sent row (or the reverse) is a lost/extra send
  if (f.attempts !== f.sent) bad.push(`attempts!=sent:${f.attempts}!=${f.sent}`);
  if (f.ledger !== f.sent) bad.push(`lost_or_extra_ledger:${f.ledger}!=${f.sent}`);
  if (f.stuck) bad.push(`stuck:${f.stuck}`); // queued after an attempt, or a lease/send left open
  if (f.refused > typed.length) bad.push(`unexplained_refused:${f.refused}>${typed.length}`); // a refusal must come with a typed error
  return bad;
}

export function readbackProblems(plan, actual) {
  if (!Array.isArray(actual) || actual.length !== plan.length) return [`readback_hubs:${actual?.length}!=${plan.length}`];
  const bad = [];
  plan.forEach((p, i) => {
    try { compareReadback({ channels: p.channels, hubCap: p.hubCap, platformCap: p.platformCap, fn12Daily: p.fn12, channelDaily: 1 }, actual[i]); } catch (e) { bad.push(`hub${i}:${e.message}`); }
  });
  return bad;
}

// ---- deterministic ids (fresh c10d namespace, disjoint from the Stage C2 c1000000 namespace) ----
const hex12 = (i) => i.toString(16).padStart(12, "0");
export const ids = (idx) => ({ ws: `c10d0000-0000-0000-0000-${hex12(idx)}`, owner: `0000000d-0001-0000-0000-${hex12(idx)}`, mgr: `0000000d-0002-0000-0000-${hex12(idx)}`, worker: `0000000d-0003-0000-0000-${hex12(idx)}`, stranger: `0000000d-0004-0000-0000-${hex12(idx)}` });
const tgFor = (idx, n) => `-100${idx}${String(n).padStart(9, "0")}`;
const setv = (o) => Object.entries(o).map(([k, v]) => `\\set ${k} '${v}'`).join("\n");

/** SQL for one workspace: users + ws, then HUBs with channels (+ chain), wiring and per-channel automation. hubs = [{channels,hubCap,platformCap,fn12,nBase,nocap,name}] */
export function fixtureSql({ idx, mode, hubs }) {
  const id = ids(idx);
  const L = [`\\set idx ${idx}`, setv(id), `\\set mode '${mode}'`, `\\i ${SQL}/10_ws.sql`];
  hubs.forEach((h, hi) => {
    L.push(`\\set hn 'C10 ${idx}-${h.name ?? hi}'`, `\\set hslug 'c10-${idx}-${h.name ?? hi}'`, `\\i ${SQL}/20_hub.sql`);
    for (let k = 0; k < h.channels; k++) {
      const n = h.nBase + k;
      L.push(`\\set n ${n}`, `\\set tg '${tgFor(idx, n)}'`, `\\i ${SQL}/21_chan.sql`);
      if (k === 0) L.push(`\\i ${SQL}/22_hubcfg.sql`);
      L.push(`\\i ${SQL}/23_chain.sql`);
    }
    L.push(`\\set hubcap ${h.hubCap}`, `\\set platcap ${h.platformCap}`, `\\set fn12 ${h.fn12}`, `\\set nocap ${h.nocap ? 1 : 0}`, `\\i ${SQL}/24_wire.sql`);
    for (let k = 0; k < h.channels; k++) L.push(`select ch from items where n = ${h.nBase + k} \\gset`, `\\i ${SQL}/25_chanauto.sql`);
  });
  return L.join("\n");
}
const head = (extra = "") => ["\\set ON_ERROR_STOP on", "\\o /dev/null", `\\set dir ${SQL}`, `\\i ${SQL}/00_helpers.sql`, extra, "\\set pv 'cp05-2026-12-08'", "\\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'"].join("\n");
const phase = (name) => `select pg_temp.phase('${name}');`;

export function rungSql(rung, mode, wrappers) {
  const hubs = hubPlan(rung).map((h, i) => ({ ...h, nBase: 1 + i * 1000 }));
  const idx = mode === "auto" ? 1 : 2;
  const budgetS = WAVE_BUDGET_S;
  const maxWaves = RUNGS[rung].n + 10; // each wave claims >= 1 item; the guard stops the loop as soon as nothing is queued
  const L = [head(wrappers ? `\\i ${WRAPPERS}` : ""), phase("start"), fixtureSql({ idx, mode, hubs }), phase("fixture_done"), `\\i ${SQL}/41_readback.sql`];
  const id = ids(idx);
  L.push(setv({ ws: id.ws, worker: id.worker, mgr: id.mgr, owner: id.owner }), "\\set pmode " + mode);
  for (const h of hubs) for (let k = 0; k < h.channels; k++) L.push(`\\set pn ${h.nBase + k}`, `\\i ${SQL}/45_up.sql`);
  L.push(phase("enqueue_release_done"));
  L.push(`select clock_timestamp() + make_interval(secs => ${budgetS}) as dl \\gset`);
  for (let w = 0; w < maxWaves; w++) L.push(`\\i ${SQL}/31_wave_guard.sql`);
  L.push(`\\i ${SQL}/32_budget.sql`);
  L.push(phase("measured_done"), `\\i ${SQL}/40_counts.sql`, `\\i ${SQL}/41_readback.sql`, phase("end"));
  return L.join("\n");
}
const one = (n, extra = {}) => ({ channels: 1, hubCap: 1, platformCap: 1, fn12: 1, nBase: n, ...extra });
/** Fault HUBs in readback order (first item n): W1 auto HUBs, Semi 901, no-cap 902, W2 903. */
export function faultHubs(scale) {
  const hubs1 = capPlan(scale).map((p, i) => ({ channels: p.channels, hubCap: p.hubCap, platformCap: p.platformCap, fn12: p.fn12Daily, nBase: i === 0 ? 1 : 100 * (i + 1) }));
  return { hubs1, semi: one(901), nocap: one(902, { nocap: true }), w2: one(903) };
}
export function faultsSql(scale, wrappers) {
  const { hubs1, semi, nocap, w2 } = faultHubs(scale);
  const a = ids(3), b = ids(4);
  return [
    head(wrappers ? `\\i ${WRAPPERS}` : ""), phase("start"),
    fixtureSql({ idx: 3, mode: "auto", hubs: hubs1 }),
    // Semi HUB (F5) and no-cap HUB (F6) in W1, own HUB + identities in W2 (F7)
    fixtureHubOnly({ idx: 3, mode: "semi", hub: semi, tag: "s" }),
    fixtureHubOnly({ idx: 3, mode: "auto", hub: nocap, tag: "n" }),
    fixtureSql({ idx: 4, mode: "auto", hubs: [w2] }),
    setv({ ws: a.ws, owner: a.owner, mgr: a.mgr, worker: a.worker, ws1: a.ws, owner1: a.owner, mgr1: a.mgr, worker1: a.worker, ws2: b.ws, owner2: b.owner, mgr2: b.mgr, worker2: b.worker }),
    phase("fixture_done"), `\\i ${SQL}/41_readback.sql`, `\\i ${SQL}/60_faults.sql`, phase("faults_done"),
  ].join("\n");
}
/** an additional HUB in an existing workspace (no user/workspace setup) */
function fixtureHubOnly({ idx, mode, hub, tag }) {
  const s = fixtureSql({ idx, mode, hubs: [{ ...hub, name: tag }] }).split("\n");
  return s.filter((l) => l !== `\\i ${SQL}/10_ws.sql`).join("\n");
}

// ---- process plumbing ----
function psqlEnv(t) {
  return { PATH: process.env.PATH, PGHOST: t.host, PGPORT: t.port, PGDATABASE: t.db, PGUSER: t.user, PGCONNECT_TIMEOUT: "5", PGAPPNAME: "cp10-stage-d", PGOPTIONS: `-c statement_timeout=${(WAVE_BUDGET_S + 120) * 1000} -c lock_timeout=30000 -c idle_in_transaction_session_timeout=60000` };
}
const PSQL_ARGS = ["-X", "-q", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=terse", "-f", "-"];
function runPsql(t, script, timeout = 40 * 60 * 1000) {
  const r = spawnSync("psql", PSQL_ARGS, { env: psqlEnv(t), input: script, encoding: "utf8", timeout, maxBuffer: 256 * 1024 * 1024 });
  return { error: r.error, status: r.status, stderr: r.stderr || "" };
}
function runPsqlAsync(t, script, timeout = 20 * 60 * 1000) {
  return new Promise((resolve) => {
    const p = spawn("psql", PSQL_ARGS, { env: psqlEnv(t) });
    let err = "";
    const timer = setTimeout(() => p.kill("SIGKILL"), timeout);
    p.stderr.on("data", (d) => { err += d; });
    p.on("error", (e) => { clearTimeout(timer); resolve({ error: e, status: null, stderr: err }); });
    p.on("close", (code) => { clearTimeout(timer); resolve({ error: null, status: code, stderr: err }); });
    p.stdin.end(script);
  });
}
const q1 = (t, sql) => { const r = spawnSync("psql", ["-X", "-qAt", "-c", sql], { env: psqlEnv(t), encoding: "utf8", timeout: 20000 }); return r.status === 0 ? r.stdout.trim() : null; };
function preflight(t, flag, file) {
  const env = { PATH: process.env.PATH, CP10_ACK: process.env.CP10_ACK, CP10_DB_HOST: process.env.CP10_DB_HOST, CP10_DB_PORT: process.env.CP10_DB_PORT, CP10_DB_NAME: process.env.CP10_DB_NAME, CP10_DB_USER: process.env.CP10_DB_USER };
  for (const k of Object.keys(env)) if (env[k] === undefined) delete env[k];
  const r = spawnSync(process.execPath, [join(HERE, "preflight.mjs"), flag, file], { env, encoding: "utf8", timeout: 120000 });
  return { status: r.status, out: redact((r.stdout || "") + (r.stderr || "")).trim() };
}

const lines = [];
const say = (s) => { const x = redact(s); lines.push(x); console.log(x); };
/** Report one parsed session; returns its status. */
function report(label, parsed, run, extraProblems = []) {
  let st = "PASS";
  if (parsed.budget) say(`UNRUN ${label}: wave budget exceeded, items still queued`);
  if (parsed.stuck) { say(`FAIL ${label} stuck_queued: items still queued after the last wave, budget not spent`); st = "FAIL"; }
  if (run.error) { say(`UNRUN ${label}: psql unavailable (${run.error.code ?? run.error.message})`); return "UNRUN"; }
  for (const c of parsed.checks) { say(c.ok ? `PASS ${label} ${c.name}` : `FAIL ${label} ${c.name}`); if (!c.ok) st = "FAIL"; }
  for (let i = 1; i < parsed.phases.length; i++) say(`TIME ${label} ${parsed.phases[i - 1].name}->${parsed.phases[i].name} ${(parsed.phases[i].t - parsed.phases[i - 1].t).toFixed(1)}s`);
  for (const r of parsed.reasons) say(`REASON ${label} ${r}`);
  for (const i of parsed.infos) say(`INFO ${label} ${i}`);
  for (const p of [...parsed.errors.map((e) => `sql_error:${e}`), ...extraProblems]) { say(`FAIL ${label} ${p}`); st = "FAIL"; }
  if (run.status !== 0 && st === "PASS") { say(`FAIL ${label} psql_exit_${run.status}`); st = "FAIL"; }
  const dup = duplicateMocks(parsed.mocked);
  if (dup.length) { say(`FAIL ${label} duplicate_send:${dup.join(",")}`); st = "FAIL"; }
  if (parsed.budget && st === "PASS") st = "UNRUN"; // a budget overrun is never PASS
  return st;
}

async function main() {
  const rung = process.env.RUNG;
  const end = (s, extra = "") => { say(`RESULT ${s} rung=${rung}${extra}`); process.exit(exitCode(s)); };
  if (!ALL_RUNGS.includes(rung)) { say(`UNRUN usage: RUNG must be one of ${ALL_RUNGS.join(",")}`); end("UNRUN"); }
  let t;
  try { t = resolveTarget(process.env); } catch (e) { say(`UNRUN refused target: ${e.message}`); end("UNRUN"); }
  const dir = mkdtempSync(join(tmpdir(), "cp10-d-"));
  const base = join(dir, "baseline.json");
  const pre = preflight(t, "--write-baseline", base); // identity gate + Dubai clock window + signatures; refuses a non-disposable DB
  say(`preflight(before): exit ${pre.status}`);
  if (pre.status !== 0) { say(pre.out); end(pre.status === 1 ? "FAIL" : "UNRUN"); }
  // re-checked per run: the wrapper file is not idempotent (plain create function), so include it only while cp06_test is absent
  const wrappers = () => q1(t, "select pg_catalog.to_regnamespace('cp06_test') is null") === "t" && existsSync(WRAPPERS);
  const statuses = [];
  const T0 = Date.now();

  if (RUNGS[rung]) {
    for (const mode of ["auto", "semi"]) {
      const run = runPsql(t, rungSql(rung, mode, wrappers()));
      const p = parseOutput(run.stderr);
      const plan = hubPlan(rung);
      const extra = [];
      if (!run.error) {
        if (!p.budget) extra.push(...checkCounts(rung, p.counts).map((x) => `counts:${x}`)); // overrun => UNRUN, partial counts are not judged
        // one READBACK line per HUB: before group, then after group
        if (p.readbacks.length !== 2 * plan.length) extra.push("readback_missing");
        else for (const [i, ph] of ["before", "after"].entries()) extra.push(...readbackProblems(plan, p.readbacks.slice(i * plan.length, (i + 1) * plan.length)).map((x) => `readback_${ph}:${x}`));
        if (p.counts) say(`COUNTS ${rung}/${mode} ${Object.entries(p.counts).map(([k, v]) => `${k}=${v}`).join(" ")}`);
      }
      statuses.push(report(`${rung}/${mode}`, p, run, extra));
    }
  } else if (rung === "faults") {
    const scale = Number(process.env.FAULT_SCALE ?? "10");
    if (![10, 90].includes(scale)) { say("UNRUN usage: FAULT_SCALE must be 10 or 90"); end("UNRUN"); }
    const run = runPsql(t, faultsSql(scale, wrappers()));
    const p = parseOutput(run.stderr);
    const { hubs1, semi, nocap, w2 } = faultHubs(scale);
    const extra = run.error ? [] : readbackProblems([...hubs1, semi, { ...nocap, hubCap: null, platformCap: null }, w2], p.readbacks).map((x) => `readback_before:${x}`);
    statuses.push(report(`faults@${scale}`, p, run, extra));
  } else {
    // F8: one fixture session, then P parallel worker sessions on one HUB, then a reconcile session
    const P = Math.min(90, Math.max(2, Number(process.env.F8_SESSIONS ?? "20")));
    const hubs = [{ channels: 10, hubCap: 10, platformCap: 10, fn12: 10, nBase: 1 }];
    const id = ids(5);
    const up = [];
    for (let k = 1; k <= 10; k++) up.push(`\\set pn ${k}`, `\\i ${SQL}/45_up.sql`);
    const setup = [head(wrappers() ? `\\i ${WRAPPERS}` : ""), phase("start"), fixtureSql({ idx: 5, mode: "auto", hubs }), setv({ ws: id.ws, worker: id.worker, mgr: id.mgr, owner: id.owner }), "\\set pmode auto", ...up, phase("fixture_done")].join("\n");
    const s1 = runPsql(t, setup);
    const p1 = parseOutput(s1.stderr);
    let st = report("f8/setup", p1, s1);
    if (st === "PASS") {
      const worker = [`\\set ws '${id.ws}'`, `\\set worker '${id.worker}'`, `\\set dir ${SQL}`, `\\i ${SQL}/70_f8_worker.sql`, ...Array.from({ length: 6 }, () => `\\i ${SQL}/71_f8_wave.sql`)].join("\n");
      const tw = Date.now();
      const rs = await Promise.all(Array.from({ length: P }, () => runPsqlAsync(t, worker)));
      say(`TIME f8/parallel ${P} sessions ${((Date.now() - tw) / 1000).toFixed(1)}s (throughput is not a PASS criterion)`);
      const ps = rs.map((r) => parseOutput(r.stderr));
      const mocked = ps.flatMap((p) => p.mocked), typed = ps.flatMap((p) => p.typed);
      const hardErr = ps.flatMap((p, i) => (rs[i].status !== 0 ? [`session${i}:exit${rs[i].status}`] : []));
      say(`F8 mocked=${mocked.length} distinct=${new Set(mocked).size} typed_refusals=${typed.length} (${[...new Set(typed)].join(",") || "none"}) session_failures=${hardErr.length}`);
      const s3 = runPsql(t, `\\set ON_ERROR_STOP on\n\\o /dev/null\n\\set ws '${id.ws}'\n\\i ${SQL}/73_f8_count.sql`);
      const f = parseOutput(s3.stderr).f8;
      say(`F8COUNTS ${f ? Object.entries(f).map(([k, v]) => `${k}=${v}`).join(" ") : "missing"}`);
      const bad = f8Problems(f, mocked, typed);
      for (const b of [...bad, ...hardErr]) { say(`FAIL f8 ${b}`); st = "FAIL"; }
      if (!bad.length && !hardErr.length) say("PASS f8 no duplicate MOCK, no lost ledger row, counts reconcile");
    }
    statuses.push(st);
  }

  const post = preflight(t, "--baseline", base); // fingerprint equal before/after (11.3)
  say(`preflight(after, --baseline): exit ${post.status}`);
  if (post.status === 0) say("PASS baseline fingerprint equal before/after");
  else { say(post.out); statuses.push(post.status === 1 ? "FAIL" : "UNRUN"); }
  say(`TIME total ${((Date.now() - T0) / 60000).toFixed(1)} min (budget 45)`);
  if (Date.now() - T0 > 45 * 60000) { say("FAIL job_over_45_min"); statuses.push("FAIL"); }
  end(combine(statuses));
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) main();
