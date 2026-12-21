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

test("original same-project duplicate HUB fixture => FAIL with constraint evidence", () => {
  const r = lintFixture(ORIGINAL);
  assert.equal(r.verdict, "FAIL");
  assert.match(r.findings.join("\n"), /hubs_workspace_project_key/);
});
test("distinct-project fix => NO_FINDING (not 'valid')", () => assert.equal(lintFixture(FIXED).verdict, "NO_FINDING"));
test("plain SQL duplicate => FAIL; distinct literals => NO_FINDING", () => {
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
