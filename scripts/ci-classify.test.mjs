import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, symlinkSync, chmodSync, renameSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { classify, parseRawZ } from "./ci-classify.mjs";

const SCRIPT = resolve("scripts/ci-classify.mjs");
const E = (path, status = "M", oldMode = "100644", newMode = "100644") => ({ path, status, oldMode, newMode });

test("classify: pure docs vs everything else", () => {
  assert.equal(classify([E("docs/a.md"), E("README.md"), E("docs/agents/HANDOFF.md")]), "docs");
  assert.equal(classify([E("docs/new.md", "A", "000000")]), "docs");
  for (const p of [
    "src/lib/x.ts", "src/app/p.tsx", "docs/a.png", "docs/proposed/ci-tiered.yml", ".github/workflows/ci.yml",
    "scripts/test-db.sh", "package.json", "supabase/migrations/1.sql", "tests/db/10.sql", ".claude/settings.json",
    "docs/../scripts/x.md", "docs//a.md", "docs/./a.md", "docs/.hidden.md", "/etc/a.md", "docs/a b.md", "docs/a\nb.md",
    "docs/a\\b.md", "docs/a.md\0", "CLAUDE.MD", "docs/a.md.sh", "docs/ａ.md",
  ]) assert.equal(classify([E(p)]), "full", p);
});

test("classify: mixed with any non-docs path is full; empty/garbage is full", () => {
  assert.equal(classify([E("docs/a.md"), E("src/a.ts")]), "full");
  assert.equal(classify([E("docs/a.md"), E("scripts/ci-classify.mjs")]), "full");
  for (const v of [[], undefined, null, "docs/a.md", [null], [{}], [E("docs/a.md", "R")]]) assert.equal(classify(v), "full");
});

test("classify: statuses and modes (symlink, exec, submodule, type change, rename, copy)", () => {
  assert.equal(classify([E("docs/a.md", "A", "000000", "120000")]), "full");
  assert.equal(classify([E("docs/a.md", "M", "100644", "120000")]), "full");
  assert.equal(classify([E("docs/a.md", "T", "100644", "120000")]), "full");
  assert.equal(classify([E("docs/a.md", "M", "100644", "100755")]), "full");
  assert.equal(classify([E("docs/a.md", "A", "000000", "160000")]), "full");
  for (const s of ["R", "C", "U", "X", "B", "?", "", "AM"]) assert.equal(classify([E("docs/a.md", s)]), "full", s);
});

test("parseRawZ: NUL-safe records, malformed => null", () => {
  const z = (m, p) => `:${m} ${"a".repeat(40)} ${"b".repeat(40)} ${p}`;
  const ok = `${z("100644 100644", "M")}\0docs/a.md\0${z("000000 100644", "A")}\0docs/b\tc\nd.md\0`;
  assert.deepEqual(parseRawZ(ok).map((e) => e.path), ["docs/a.md", "docs/b\tc\nd.md"]);
  assert.deepEqual(parseRawZ(""), []);
  for (const bad of ["docs/a.md", `${z("100644 100644", "M")}\0docs/a.md`, `${z("100644 100644", "M")}\0\0`, ":zz\0docs/a.md\0", `${z("100644 100644", "M")}\0`])
    assert.equal(parseRawZ(bad), null, JSON.stringify(bad));
});

// ---- end-to-end against real throwaway git repos (adversarial) ----
const sh = (cwd, ...a) => execFileSync("git", a, { cwd, encoding: "utf8", env: { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_SYSTEM: "/dev/null" } }).trim();
function repo() {
  const d = mkdtempSync(join(tmpdir(), "cls-"));
  sh(d, "init", "-q", "-b", "main");
  sh(d, "config", "user.email", "t@t"); sh(d, "config", "user.name", "t");
  mkdirSync(join(d, "docs")); mkdirSync(join(d, "scripts"));
  writeFileSync(join(d, "docs/a.md"), "a\n"); writeFileSync(join(d, "scripts/t.sh"), "echo\n");
  sh(d, "add", "-A"); sh(d, "commit", "-qm", "base");
  return d;
}
const commit = (d) => { sh(d, "add", "-A"); sh(d, "commit", "-qm", "c"); return sh(d, "rev-parse", "HEAD"); };
const run = (d, ...a) => execFileSync("node", [SCRIPT, ...a], { cwd: d, encoding: "utf8" }).trim();

test("e2e: docs-only edit => docs; script edit => full", () => {
  const d = repo(); const base = sh(d, "rev-parse", "HEAD");
  writeFileSync(join(d, "docs/a.md"), "b\n"); const h1 = commit(d);
  assert.equal(run(d, base, h1), "docs");
  writeFileSync(join(d, "scripts/t.sh"), "evil\n"); const h2 = commit(d);
  assert.equal(run(d, base, h2), "full");
  rmSync(d, { recursive: true });
});

test("e2e: symlink named .md, exec bit, rename script->docs, newline filename, submodule-ish gitlink => full", () => {
  const d = repo(); const base = sh(d, "rev-parse", "HEAD");
  const cases = {
    symlink: () => symlinkSync("../scripts/t.sh", join(d, "docs/link.md")),
    execbit: () => chmodSync(join(d, "docs/a.md"), 0o755),
    rename: () => renameSync(join(d, "scripts/t.sh"), join(d, "docs/t.md")),
    newline: () => writeFileSync(join(d, "docs/x\ny.md"), "x"),
    gitlink: () => { sh(d, "update-index", "--add", "--cacheinfo", `160000,${base},docs/sub.md`); },
  };
  for (const [name, mutate] of Object.entries(cases)) {
    sh(d, "reset", "-q", "--hard", base); sh(d, "clean", "-qfd");
    mutate();
    if (name !== "gitlink") sh(d, "add", "-A"); // add -A would drop the index-only gitlink
    sh(d, "commit", "-qm", name);
    assert.equal(run(d, base, sh(d, "rev-parse", "HEAD")), "full", name);
  }
  rmSync(d, { recursive: true });
});

test("e2e: base drift (base != merge-base), no-op diff, unknown/non-commit refs, bad args => full", () => {
  const d = repo(); const old = sh(d, "rev-parse", "HEAD");
  writeFileSync(join(d, "docs/a.md"), "main moved\n"); const moved = commit(d);
  sh(d, "checkout", "-q", "-b", "pr", old);
  writeFileSync(join(d, "docs/b.md"), "pr\n"); const prHead = commit(d);
  assert.equal(run(d, old, prHead), "docs"); // base is the merge-base
  assert.equal(run(d, moved, prHead), "full"); // stale/drifted base
  assert.equal(run(d, prHead, prHead), "full"); // empty diff
  assert.equal(run(d, "0".repeat(40), prHead), "full");
  assert.equal(run(d, old, sh(d, "rev-parse", "HEAD^{tree}")), "full"); // tree, not commit
  assert.equal(run(d), "full");
  assert.equal(run(d, "x", "y"), "full");
  assert.equal(run(d, old, prHead, "extra"), "full");
  assert.equal(run(d, old.toUpperCase(), prHead), "full");
  rmSync(d, { recursive: true });
});
