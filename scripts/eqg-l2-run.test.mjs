// Run by hand: EQG_PG_MAJOR=17 node --test scripts/eqg-l2-run.test.mjs   (no PG of that major => the PG tests are reported as skipped/UNRUN, never PASS)
import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync, execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "..");
const MAJOR = process.env.EQG_PG_MAJOR || "17";
const havePg = existsSync(`/usr/lib/postgresql/${MAJOR}/bin/initdb`) && process.getuid() !== 0;
const leftovers = () => readdirSync(tmpdir()).filter((n) => n.startsWith("eqg-l2.")).length;
const run = (script, root = ROOT, env = {}) => spawnSync("bash", [path.join(root, script)], { encoding: "utf8", env: { ...process.env, PGHOST: "evil.invalid", PGPORT: "1", PGDATABASE: "nope", ...env } });

test("PG missing => UNRUN exit 2 (never a pass)", () => {
  const r = run("scripts/eqg-l2-run.sh", ROOT, { EQG_PG_BIN: "/nonexistent" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /UNRUN/);
});

test("positive: shared fixture passes on a private cluster despite hostile PG* env, and cleanup leaves nothing", { skip: !havePg && `UNRUN: PG${MAJOR} not installed` }, () => {
  const before = leftovers();
  const r = run("scripts/eqg-l2-run.sh");
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /PASS \(0 failure/);
  assert.equal(leftovers(), before);
});

test("negative: controlled mutation of the shared fixture (2nd HUB reuses a project) fails early on hubs_workspace_project_key, cleanup still runs", { skip: !havePg && `UNRUN: PG${MAJOR} not installed` }, (t) => {
  const tmp = mkdtempSync(path.join(tmpdir(), "eqg-mut-"));
  t.after(() => rmSync(tmp, { recursive: true, force: true }));
  cpSync(path.join(ROOT, "scripts"), path.join(tmp, "scripts"), { recursive: true });
  mkdirSync(path.join(tmp, "tests/e2e"), { recursive: true });
  cpSync(path.join(ROOT, "tests/e2e/lib"), path.join(tmp, "tests/e2e/lib"), { recursive: true });
  cpSync(path.join(ROOT, "tests/db/00_supabase_shim.sql"), path.join(tmp, "tests/db/00_supabase_shim.sql"), { recursive: true });
  symlinkSync(path.join(ROOT, "supabase"), path.join(tmp, "supabase"));
  const f = path.join(tmp, "tests/e2e/lib/ca-fixture.cjs");
  const src = readFileSync(f, "utf8");
  const needle = 'const projectId = project(run, ws, "E2E CA big project");';
  assert.ok(src.includes(needle), "mutation anchor missing: fixture changed, update the test");
  writeFileSync(f, src.replace(needle, 'const projectId = run("select project_id from public.hubs limit 1").split("\\n").pop();'));
  const before = leftovers();
  const r = run("scripts/eqg-l2-run.sh", tmp);
  assert.notEqual(r.status, 0);
  assert.match(r.stdout + r.stderr, /hubs_workspace_project_key/);
  assert.equal(leftovers(), before);
});

test("L0 diff: over-limit => exit 2 REVIEW (no silent truncation); odd filenames are NUL-safe", (t) => {
  const d = mkdtempSync(path.join(tmpdir(), "eqg-l0-"));
  t.after(() => rmSync(d, { recursive: true, force: true }));
  const g = (...a) => execFileSync("git", a, { cwd: d, encoding: "utf8" }).trim();
  g("init", "-q"); g("config", "user.email", "t@example.test"); g("config", "user.name", "t");
  writeFileSync(path.join(d, "x"), "1"); g("add", "."); g("commit", "-qm", "b");
  const base = g("rev-parse", "HEAD");
  mkdirSync(path.join(d, "tests/e2e"), { recursive: true });
  writeFileSync(path.join(d, "tests/e2e/a b\nc.cjs"), "// nothing\n");
  g("add", "."); g("commit", "-qm", "h");
  let r = spawnSync("bash", [path.join(ROOT, "scripts/eqg-l0-diff.sh"), base, g("rev-parse", "HEAD")], { cwd: d, encoding: "utf8" });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /NO_FINDING/);
  for (let i = 0; i < 51; i++) writeFileSync(path.join(d, `tests/e2e/f${i}.cjs`), "//\n");
  g("add", "."); g("commit", "-qm", "many");
  r = spawnSync("bash", [path.join(ROOT, "scripts/eqg-l0-diff.sh"), base, g("rev-parse", "HEAD")], { cwd: d, encoding: "utf8" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /REVIEW.*REQUIRES L2/);
  r = spawnSync("bash", [path.join(ROOT, "scripts/eqg-l0-diff.sh"), "--evil", "x"], { cwd: d, encoding: "utf8" });
  assert.equal(r.status, 2);
  r = spawnSync("bash", [path.join(ROOT, "scripts/eqg-l0-diff.sh"), "a".repeat(40), g("rev-parse", "HEAD")], { cwd: d, encoding: "utf8" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /UNRUN: git diff failed/);
});
