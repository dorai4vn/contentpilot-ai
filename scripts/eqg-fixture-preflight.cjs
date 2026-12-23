/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * EQG v1.0 L2 fixture-only preflight (pilot: channel-automation). No app, no browser, no network, no provider call.
 *
 *   EQG_PREFLIGHT_DISPOSABLE=1 EQG_PREFLIGHT_DB_URL=postgresql://USER[:PASS]@127.0.0.1[:PORT]/eqg_preflight_<name> node scripts/eqg-fixture-preflight.cjs
 *
 * It runs the SAME fixture code as tests/e2e/channel-automation.cjs (tests/e2e/lib/ca-fixture.cjs) against real constraints,
 * then proves three intentionally invalid fixtures fail with the exact SQLSTATE, and checks RLS by switching to the real
 * `authenticated` role (JWT claims alone would not prove RLS: the fixture owner is a superuser and bypasses it).
 * Provisioning (shim + migrations) is NOT done here: reuse the DB the `Migrations + RLS tests` job already built.
 * Safety (all checked BEFORE any write): strict URI allowlist (loopback TCP only, db name eqg_preflight_*, NO query string, no
 * %-encoding, no multi-host/socket/service/hostaddr), explicit EQG_PREFLIGHT_DISPOSABLE=1, inherited PG* env scrubbed for psql,
 * server-reported current_database()/inet_server_addr()/current_user must match, and zero workspaces and zero non-fixture
 * auth.users. Lifecycle: ONE run per freshly created+migrated DB (a rerun is refused because the first run leaves a workspace);
 * the script never creates or drops a database. The shim auth.users is NOT identical to real Supabase Auth.
 * Auth users are inserted straight into the shim's auth.users (the app signup the e2e uses is exactly what this avoids).
 */
const { execFileSync, spawnSync } = require("node:child_process");
const fx = require("../tests/e2e/lib/ca-fixture.cjs");

const uuid = (n) => `eeee0000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [OWNER, MANAGER, VIEWER, OUTSIDER] = [1, 2, 3, 4].map(uuid);
const URI = /^postgres(?:ql)?:\/\/(?:([A-Za-z0-9_]{1,63})(?::([A-Za-z0-9_.~-]{0,128}))?@)?(127\.0\.0\.1|localhost|\[::1\])(?::(\d{1,5}))?\/(eqg_preflight_[a-z0-9_]{1,40})$/;

/** Pure: strict allowlist. No error text ever contains the URL or password. */
function parseTarget(url, env = {}) {
  if (env.EQG_PREFLIGHT_DISPOSABLE !== "1") return { ok: false, reason: "EQG_PREFLIGHT_DISPOSABLE=1 is required (explicit disposable-DB opt-in)" };
  const m = typeof url === "string" ? URI.exec(url) : null;
  if (!m) return { ok: false, reason: "EQG_PREFLIGHT_DB_URL must be exactly postgresql://[user[:pass]@]127.0.0.1|localhost|[::1][:port]/eqg_preflight_<name> (no query string, no %-encoding, no multi-host/socket)" };
  return { ok: true, user: m[1] || "", password: m[2] || "", host: m[3].replace(/[[\]]/g, ""), port: m[4] || "5432", db: m[5] };
}
/** Pure: child env with every inherited PG* routing/auth variable removed, then only the validated parts set. */
function childEnv(t, base = process.env) {
  const env = Object.fromEntries(Object.entries(base).filter(([k]) => !k.toUpperCase().startsWith("PG")));
  Object.assign(env, { PGHOST: t.host, PGPORT: t.port, PGDATABASE: t.db, PGCONNECT_TIMEOUT: "10" });
  if (t.user) env.PGUSER = t.user;
  if (t.password) env.PGPASSWORD = t.password;
  return env;
}
/** Pure: why this server state is not a fresh disposable DB (null = acceptable). */
function freshnessProblem(s, t) {
  if (s.db !== t.db) return "server current_database() does not match the requested eqg_preflight_* name";
  if (s.addr && !["127.0.0.1", "::1"].includes(s.addr)) return "server is not on a loopback address";
  if (t.user && s.user !== t.user) return "server current_user does not match the requested user";
  if (Number(s.workspaces) !== 0) return "database already has workspaces (not fresh; one run per fresh DB)";
  if (Number(s.foreignUsers) !== 0) return "database has non-fixture auth.users (not fresh)";
  return null;
}
module.exports = { parseTarget, childEnv, freshnessProblem };
if (require.main !== module) return;

const target = parseTarget(process.env.EQG_PREFLIGHT_DB_URL, process.env);
if (!target.ok) { console.error(`Refusing to run: ${target.reason}.`); process.exit(2); }
const ENV = childEnv(target);
const base = ["-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"];
const sql = (stmt) => execFileSync("psql", [...base, "-c", stmt], { encoding: "utf8", env: ENV, stdio: ["ignore", "pipe", "pipe"] }).trim();
// Exact evidence: "SQLSTATE:constraint" (or "OK" / "UNKNOWN"); never treat an arbitrary failure as the expected one.
const tryCode = (stmt) => {
  const r = spawnSync("psql", [...base, "-c", stmt], { encoding: "utf8", env: ENV });
  if (r.status === 0) return "OK";
  const code = (/ERROR:\s+([0-9A-Z]{5}):/.exec(r.stderr) || [])[1];
  return code ? `${code}:${(/constraint "([^"]+)"/.exec(r.stderr) || [])[1] || ""}` : "UNKNOWN";
};
const asOwnerStmt = (stmt) => `do $$ begin perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated"}', true); perform set_config('request.jwt.claim.sub', '${OWNER}', true); end $$; ${stmt}`;
const asOwner = (stmt) => sql(asOwnerStmt(stmt));
const asOwnerCode = (stmt) => tryCode(asOwnerStmt(stmt));
let failures = 0;
const check = (ok, message) => { if (!ok) failures += 1; console.log(`  ${ok ? "ok" : "FAIL"} - ${message}`); };
// RLS read as a real API role: role + claims set in ONE implicit transaction (local), last output line is the count.
const countAs = (user, table, where) => Number(sql(`select set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true); select set_config('request.jwt.claim.sub', '${user}', true); set local role authenticated; select count(*) from ${table} where ${where}`).split("\n").pop());

const t0 = Date.now();
let state;
try {
  const [db, addr, user, workspaces, foreignUsers] = sql(`select current_database(), coalesce(inet_server_addr()::text, ''), current_user, (select count(*) from public.workspaces), (select count(*) from auth.users where id not in ('${OWNER}','${MANAGER}','${VIEWER}','${OUTSIDER}'))`).split("|");
  state = { db, addr: addr.replace(/\/\d+$/, ""), user, workspaces, foreignUsers };
} catch (e) { console.error(`Refusing to run: cannot read the server state (DB down or not migrated): ${String(e.stderr || e.message).split("\n")[0].replace(/postgres(ql)?:\/\/\S+/g, "<url>")}`); process.exit(2); }
const problem = freshnessProblem(state, target);
if (problem) { console.error(`Refusing to run: ${problem}.`); process.exit(2); }
console.log("EQG fixture preflight: channel-automation (L2, disposable DB, no app/browser)");
for (const [i, id] of [OWNER, MANAGER, VIEWER, OUTSIDER].entries()) sql(`insert into auth.users (id, email) values ('${id}', 'eqg-${i}@example.test')`);
const ws = asOwner("insert into public.workspaces (name) values ('EQG preflight') returning id").split("\n").pop();
sql(`insert into public.workspace_members (workspace_id, user_id, role) values ('${ws}', '${MANAGER}', 'admin'), ('${ws}', '${VIEWER}', 'member')`);

// Valid: exactly the e2e fixture, both HUBs, groups.
const stamp = Date.now();
const lastLine = (stmt) => asOwner(stmt).split("\n").pop();
const ids = { ws, manager: MANAGER, viewer: VIEWER, stamp };
const baseIds = fx.baseHub(lastLine, ids);
const grp = fx.baseGroup(lastLine, { ws, hubId: baseIds.hubId });
const big = fx.bigHub(lastLine, ids);
fx.bigGroup(lastLine, { ws, hubId: big.hubId });
check(sql(`select count(*) from public.social_channels where hub_id = '${baseIds.hubId}'`) === "3", "valid: base HUB has 3 channels");
check(sql(`select count(*) from public.social_channels where hub_id = '${big.hubId}'`) === "120", "valid: big HUB has 120 channels (> one 50-row page)");
check(sql(`select count(*) from public.channel_group_members where group_id = '${grp}'`) === "1", "valid: base group holds exactly Gamma");

// Invalid: each must fail with the EXACT SQLSTATE + constraint (any other failure/UNKNOWN = FAIL), and insert nothing.
const hubIns = (project, slug) => `insert into public.hubs (workspace_id, project_id, name, slug) values ('${ws}', '${project}', 'bad', '${slug}')`;
check(asOwnerCode(hubIns(baseIds.projectId, "eqg-dup")) === "23505:hubs_workspace_project_key", "invalid: 2nd HUB for the same (workspace, project) => 23505 hubs_workspace_project_key (PR #173 E2E #43)");
check(asOwnerCode(hubIns(uuid(99), "eqg-orphan")) === "23503:hubs_project_fkey", "invalid: HUB with a non-existent project => 23503 hubs_project_fkey");
check(asOwnerCode(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values ('${ws}', '${baseIds.hubId}', 'myspace', 'bad', '1')`) === "23514:social_channels_platform_check", "invalid: unknown platform => 23514 social_channels_platform_check");
check(sql("select count(*) from public.hubs where slug in ('eqg-dup','eqg-orphan')") === "0" && sql("select count(*) from public.social_channels where platform = 'myspace'") === "0", "invalid inserts left no rows");
let mutated = "";
try { fx.hub(lastLine, ws, baseIds.projectId, "mutated", "eqg-mut"); } catch (e) { mutated = String(e.stderr || e.message); }
check(/hubs_workspace_project_key/.test(mutated), "mutation: shared fixture hub() reusing a project is rejected by the real constraint");

// RLS as the real `authenticated` role.
const where = `hub_id = '${baseIds.hubId}'`;
check(countAs(OWNER, "public.social_channels", where) === 3, "RLS (role authenticated): owner sees the 3 channels");
check(countAs(MANAGER, "public.social_channels", where) === 3, "RLS (role authenticated): HUB manager sees the 3 channels");
check(countAs(OUTSIDER, "public.social_channels", where) === 0, "RLS (role authenticated): outsider sees 0 channels");

const s = ((Date.now() - t0) / 1000).toFixed(1);
console.log(`${failures === 0 ? "PASS" : "FAIL"} (${failures} failure(s), ${s}s). This proves FIXTURE validity only; it is NOT a browser/E2E pass.`);
process.exit(failures === 0 ? 0 : 1);
