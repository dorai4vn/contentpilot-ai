/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * EQG v1.0 L2 fixture-only preflight (pilot: channel-automation). No app, no browser, no network, no provider call.
 *
 *   EQG_PREFLIGHT_DB_URL=<disposable local DB, already migrated with the tests/db shim> node scripts/eqg-fixture-preflight.cjs
 *
 * It runs the SAME fixture code as tests/e2e/channel-automation.cjs (tests/e2e/lib/ca-fixture.cjs) against real constraints,
 * then proves three intentionally invalid fixtures fail with the exact SQLSTATE, and checks RLS by switching to the real
 * `authenticated` role (JWT claims alone would not prove RLS: the fixture owner is a superuser and bypasses it).
 * Provisioning (shim + migrations) is NOT done here: reuse the DB the `Migrations + RLS tests` job already built.
 * Safety: refuses a non-local DB and a DB that already holds any workspace (fresh, disposable only).
 * Auth users are inserted straight into the shim's auth.users (the app signup the e2e uses is exactly what this avoids).
 */
const { execFileSync, spawnSync } = require("node:child_process");
const fx = require("../tests/e2e/lib/ca-fixture.cjs");

const DB = process.env.EQG_PREFLIGHT_DB_URL || "";
// Local only: host 127.0.0.1/localhost, or a unix socket (empty host, optional host=/dir). Any other host= value is refused.
const isLocal = (u) => {
  try {
    const url = new URL(u);
    const h = url.searchParams.get("host");
    return /^postgres(ql)?:$/.test(url.protocol) && (h ? h.startsWith("/") && !url.hostname : ["", "localhost", "127.0.0.1"].includes(url.hostname));
  } catch { return false; }
};
if (!isLocal(DB)) {
  console.error("Refusing to run: EQG_PREFLIGHT_DB_URL must be a local (localhost / 127.0.0.1 / unix-socket) disposable database.");
  process.exit(2);
}
const base = ["-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"];
const sql = (stmt) => execFileSync("psql", [DB, ...base, "-c", stmt], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
const tryCode = (stmt) => {
  const r = spawnSync("psql", [DB, ...base, "-c", stmt], { encoding: "utf8" });
  return r.status === 0 ? "OK" : (/ERROR:\s+([0-9A-Z]{5}):/.exec(r.stderr) || [])[1] || "UNKNOWN";
};
const uuid = (n) => `eeee0000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [OWNER, MANAGER, VIEWER, OUTSIDER] = [1, 2, 3, 4].map(uuid);
const asOwner = (stmt) => sql(`do $$ begin perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated"}', true); perform set_config('request.jwt.claim.sub', '${OWNER}', true); end $$; ${stmt}`);
let failures = 0;
const check = (ok, message) => { if (!ok) failures += 1; console.log(`  ${ok ? "ok" : "FAIL"} - ${message}`); };
// RLS read as a real API role: role + claims set in ONE implicit transaction (local), last output line is the count.
const countAs = (user, table, where) => Number(sql(`select set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true); select set_config('request.jwt.claim.sub', '${user}', true); set local role authenticated; select count(*) from ${table} where ${where}`).split("\n").pop());

const t0 = Date.now();
let existing;
try { existing = sql("select count(*) from public.workspaces"); } catch (e) { console.error(`Refusing to run: cannot read public.workspaces (DB down or not migrated): ${String(e.stderr || e.message).split("\n")[0]}`); process.exit(2); }
if (existing !== "0") { console.error("Refusing to run: database already has workspaces (not a fresh disposable DB)."); process.exit(2); }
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

// Invalid (each must fail with the exact SQLSTATE; nothing is inserted).
const dupHub = `insert into public.hubs (workspace_id, project_id, name, slug) values ('${ws}', '${baseIds.projectId}', 'dup', 'eqg-dup')`;
check(asOwnerCode(dupHub) === "23505", "invalid: 2nd HUB for the same (workspace, project) => 23505 (hubs_workspace_project_key, the PR #173 E2E #43 failure)");
check(asOwnerCode(`insert into public.hubs (workspace_id, project_id, name, slug) values ('${ws}', '${uuid(99)}', 'orphan', 'eqg-orphan')`) !== "OK", "invalid: HUB with a non-existent project is rejected");
check(asOwnerCode(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values ('${ws}', '${baseIds.hubId}', 'myspace', 'bad', '1')`) === "23514", "invalid: unknown platform => 23514 (social_channels_platform_check)");
function asOwnerCode(stmt) {
  return tryCode(`do $$ begin perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated"}', true); perform set_config('request.jwt.claim.sub', '${OWNER}', true); end $$; ${stmt}`);
}

// RLS as the real `authenticated` role.
const where = `hub_id = '${baseIds.hubId}'`;
check(countAs(OWNER, "public.social_channels", where) === 3, "RLS (role authenticated): owner sees the 3 channels");
check(countAs(MANAGER, "public.social_channels", where) === 3, "RLS (role authenticated): HUB manager sees the 3 channels");
check(countAs(OUTSIDER, "public.social_channels", where) === 0, "RLS (role authenticated): outsider sees 0 channels");

const s = ((Date.now() - t0) / 1000).toFixed(1);
console.log(`${failures === 0 ? "PASS" : "FAIL"} (${failures} failure(s), ${s}s). This proves FIXTURE validity only; it is NOT a browser/E2E pass.`);
process.exit(failures === 0 ? 0 : 1);
