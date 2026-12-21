import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { lintFixture, MAX_BYTES } from "./eqg-fixture-lint.mjs";

// Reproduces the PR #173 E2E #43 shape: both HUBs inserted for the SAME project.
const ORIGINAL = `
const project = asOwner(\`insert into public.content_projects (workspace_id, name) values (\${q(ws)}, 'p') returning id\`);
const hub = asOwner(\`insert into public.hubs (workspace_id, project_id, name, slug) values (\${q(ws)}, \${q(project)}, 'a', 'a-\${stamp}') returning id\`);
const hub2 = asOwner(\`insert into public.hubs (workspace_id, project_id, name, slug) values (\${q(ws)}, \${q(project)}, 'big', 'b-\${stamp}') returning id\`);`;
const FIXED = ORIGINAL.replace("const hub2", "const project2 = asOwner(`insert into public.content_projects (workspace_id, name) values (${q(ws)}, 'q') returning id`);\nconst hub2").replace("q(project)}, 'big'", "q(project2)}, 'big'");

test("original same-project duplicate HUB fixture (dynamic) => REVIEW naming the constraint, never FAIL/valid", () => {
  const r = lintFixture(ORIGINAL);
  assert.equal(r.verdict, "REVIEW");
  assert.match(r.findings.join("\n"), /hubs_workspace_project_key/);
});
test("distinct-project fix => NO_FINDING (not 'valid')", () => assert.equal(lintFixture(FIXED).verdict, "NO_FINDING"));
test("false-positive guards: comment/branch/function/ON CONFLICT between literal duplicates => REVIEW, not FAIL", () => {
  const ins = "insert into hubs (workspace_id, project_id) values ('w','p')";
  for (const mid of ["-- other fixture\n", "/* x */", " if (x) { ", " function two() { ", " else "]) assert.equal(lintFixture(`${ins}; ${mid} ${ins};`).verdict, "REVIEW", mid);
  assert.equal(lintFixture(`${ins}; ${ins} on conflict do nothing;`).verdict, "REVIEW");
});
test("plain literal SQL duplicate => FAIL; distinct literals => NO_FINDING", () => {
  const ins = (p) => `insert into public.hubs (workspace_id, project_id, name, slug) values ('w1', '${p}', 'n', 's${p}');`;
  assert.equal(lintFixture(ins("p1") + ins("p1")).verdict, "FAIL");
  assert.equal(lintFixture(ins("p1") + ins("p2")).verdict, "NO_FINDING");
});
test("different workspace, same project text => not a duplicate", () => {
  const t = "insert into hubs (workspace_id, project_id) values ('w1','p'); insert into hubs (workspace_id, project_id) values ('w2','p');";
  assert.equal(lintFixture(t).verdict, "NO_FINDING");
});
test("cleanup between inserts (separate lifecycle) => REVIEW, not FAIL", () => {
  const t = "insert into hubs (workspace_id, project_id) values ('w','p'); delete from hubs where true; insert into hubs (workspace_id, project_id) values ('w','p');";
  assert.equal(lintFixture(t).verdict, "REVIEW");
});
test("variable reassigned between inserts => REVIEW", () => {
  const t = "insert into hubs (workspace_id, project_id) values (${q(ws)}, ${q(project)});\nproject = other();\ninsert into hubs (workspace_id, project_id) values (${q(ws)}, ${q(project)});";
  assert.equal(lintFixture(t).verdict, "REVIEW");
});
test("dynamic / select-based / column-less inserts => REVIEW, never validated", () => {
  assert.equal(lintFixture("insert into public.hubs (workspace_id, project_id) select w, p from x;").verdict, "REVIEW");
  assert.equal(lintFixture("insert into public.hubs (workspace_id, name) values ('w','n');").verdict, "REVIEW");
});
test("no hubs insert => NO_FINDING; oversize input => REVIEW", () => {
  assert.equal(lintFixture("select 1").verdict, "NO_FINDING");
  assert.equal(lintFixture("x".repeat(MAX_BYTES + 1)).verdict, "REVIEW");
});
test("bounded runtime on 1 MB of hub inserts", () => {
  const line = "insert into hubs (workspace_id, project_id) values ('w', 'p%d');\n";
  let t = ""; for (let i = 0; t.length < MAX_BYTES - 100; i++) t += line.replace("%d", i);
  const t0 = performance.now();
  assert.equal(lintFixture(t).verdict, "NO_FINDING");
  assert.ok(performance.now() - t0 < 3000, "lint of ~1 MB must stay well under 3 s");
});
test("CLI: exit 1 only on FAIL; real e2e + db fixtures are not false-positives", () => {
  const r = spawnSync("node", ["scripts/eqg-fixture-lint.mjs", "tests/e2e/channel-automation.cjs", "tests/e2e/lib/ca-fixture.cjs", "tests/e2e/hub-management.cjs", "tests/e2e/content-profiles.cjs"], { encoding: "utf8" });
  assert.equal(r.status, 0, r.stdout);
});

// L2 preflight safety (pure functions; no DB). The live-DB refusal paths are exercised in the L2 run itself.
import { createRequire } from "node:module";
const { parseTarget, childEnv, freshnessProblem } = createRequire(import.meta.url)("./eqg-fixture-preflight.cjs");
const OK = { EQG_PREFLIGHT_DISPOSABLE: "1" };
const GOOD = "postgresql://postgres:pw_1@127.0.0.1:54322/eqg_preflight_a1";
test("preflight target: valid loopback URI accepted; opt-in required", () => {
  assert.equal(parseTarget(GOOD, OK).ok, true);
  assert.equal(parseTarget("postgres://localhost/eqg_preflight_x", OK).ok, true);
  assert.equal(parseTarget(GOOD, {}).ok, false);
  assert.equal(parseTarget(GOOD, { EQG_PREFLIGHT_DISPOSABLE: "yes" }).ok, false);
});
test("preflight target: remote, query overrides, duplicates, encoding, multi-host, wrong db name => refused (no URL in reason)", () => {
  for (const u of [
    "postgresql://u:p@db.example.com/eqg_preflight_a", "postgresql://u@127.0.0.1/eqg_preflight_a?host=evil.example.com",
    "postgresql://u@127.0.0.1/eqg_preflight_a?hostaddr=10.0.0.1", "postgresql://u@127.0.0.1/eqg_preflight_a?service=prod",
    "postgresql://u@127.0.0.1/eqg_preflight_a?dbname=postgres", "postgresql://u@127.0.0.1/eqg_preflight_a?host=127.0.0.1&host=evil",
    "postgresql://u@127.0.0.1,evil.example.com/eqg_preflight_a", "postgresql://u@127.0.0.1:5432,evil:5432/eqg_preflight_a",
    "postgresql://u@%31%32%37.0.0.1/eqg_preflight_a", "postgresql://u@127.0.0.1/eqg_preflight_a%2f..", "postgresql://u@127.0.0.1/postgres",
    "postgresql://u@127.0.0.1/prod_eqg_preflight_a", "postgresql://u@127.0.0.1/eqg_preflight_a#x", "postgresql:///eqg_preflight_a?host=/var/run/postgresql",
    "postgresql://u@127.0.0.1.evil.example.com/eqg_preflight_a", "", undefined,
  ]) {
    const r = parseTarget(u, OK);
    assert.equal(r.ok, false, String(u));
    assert.ok(!String(r.reason).includes("evil") && !String(r.reason).includes("pw_1"));
  }
});
test("preflight env: inherited PG* routing/auth scrubbed, only validated parts set", () => {
  const t = parseTarget(GOOD, OK);
  const env = childEnv(t, { PGHOST: "evil", PGSERVICE: "prod", PGHOSTADDR: "1.2.3.4", PGOPTIONS: "-c x=1", pgdatabase: "prod", PATH: "/bin", PGPASSFILE: "/x" });
  assert.deepEqual([env.PGHOST, env.PGPORT, env.PGDATABASE, env.PGUSER, env.PGPASSWORD, env.PATH], ["127.0.0.1", "54322", "eqg_preflight_a1", "postgres", "pw_1", "/bin"]);
  for (const k of ["PGSERVICE", "PGHOSTADDR", "PGOPTIONS", "pgdatabase", "PGPASSFILE"]) assert.equal(k in env, false, k);
});
test("preflight freshness: wrong db / non-loopback server / wrong user / existing workspace / foreign auth users => refused", () => {
  const t = parseTarget(GOOD, OK), s = { db: "eqg_preflight_a1", addr: "127.0.0.1", user: "postgres", workspaces: "0", foreignUsers: "0" };
  assert.equal(freshnessProblem(s, t), null);
  assert.equal(freshnessProblem({ ...s, addr: "" }, t), null); // unix-socket server reports no inet address
  for (const bad of [{ db: "postgres" }, { addr: "10.1.2.3" }, { user: "other" }, { workspaces: "1" }, { foreignUsers: "2" }]) assert.ok(freshnessProblem({ ...s, ...bad }, t), JSON.stringify(bad));
});
