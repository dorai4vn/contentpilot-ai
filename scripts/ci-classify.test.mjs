import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { classify, changedPaths } from "./ci-classify.mjs";

const cases = [
  [["docs/a.md"], "docs"],
  [["README.md", "docs/agents/HANDOFF.md"], "docs"],
  [["src/lib/x.ts"], "app"],
  [["docs/a.md", "src/app/p.tsx"], "app"],
  [[], "full"], // empty/unknown
  [["docs/a.png"], "full"], // unknown extension
  [["docs/a.md", ".github/workflows/ci.yml"], "full"], // mixed with workflow
  [["scripts/test-db.sh"], "full"],
  [["package.json"], "full"],
  [["package-lock.json"], "full"],
  [["supabase/migrations/1.sql"], "full"],
  [["tests/db/10_rls_workspaces.sql"], "full"],
  [["src/lib/x.ts", "supabase/migrations/1.sql"], "full"],
  [[".claude/settings.json"], "full"],
  [["src/../scripts/x.sh"], "full"], // traversal
  [["src/a.json"], "full"],
  [["next.config.ts"], "full"],
];
for (const [paths, want] of cases) test(`${paths.join(",") || "(empty)"} => ${want}`, () => assert.equal(classify(paths), want));

test("rename = delete+add: moving a script to docs name is still full", () => {
  const out = "D\tscripts/test-db.sh\nA\tdocs/test-db.md\n";
  assert.equal(classify(changedPaths(out)), "full");
});

test("bad/unknown SHAs fail closed", () => {
  const run = (...a) => execFileSync("node", ["scripts/ci-classify.mjs", ...a], { encoding: "utf8" }).trim();
  assert.equal(run(), "full");
  assert.equal(run("x", "y"), "full");
  assert.equal(run("0".repeat(40), "1".repeat(40)), "full");
});
