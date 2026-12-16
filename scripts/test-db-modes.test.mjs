import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";

// Coverage inventory: every tests/db entry must be declared here. Adding a new suite directory/file without
// deciding its mode fails this test (fail closed). Only "full-only" groups may be skipped by TEST_DB_MODE=fast.
const INVENTORY = {
  "00_supabase_shim.sql": "both",
  concurrency: "both",
  hooks: "both",
  lib: "both",
  benchmark: "full-only",
  rollback: "full-only",
};
const SQL = /^[1-9].*\.sql$/;

test("inventory: tests/db has no undeclared entries; every numbered SQL suite runs in both modes", () => {
  const entries = readdirSync("tests/db");
  for (const e of entries) assert.ok(SQL.test(e) || e in INVENTORY, `undeclared tests/db entry: ${e}`);
  for (const k of Object.keys(INVENTORY)) assert.ok(entries.includes(k), `inventory entry missing on disk: ${k}`);
  assert.ok(entries.filter((e) => SQL.test(e)).length >= 40);
});

test("test-db.sh: fast skips exactly the full-only groups, default stays full, concurrency is never skipped", () => {
  const sh = readFileSync("scripts/test-db.sh", "utf8");
  const fullOnly = Object.entries(INVENTORY).filter(([, v]) => v === "full-only").map(([k]) => k).sort();
  const gated = sh.match(/if \[\[ "\$MODE" == "full" \]\]; then([\s\S]*?)\nelse/)?.[1] ?? "";
  const skipped = ["benchmark", "rollback", "concurrency", "hooks"].filter((n) => gated.includes(`/${n}/`));
  assert.ok(!/\[1-9\]\*\.sql|MIGRATIONS/.test(gated), "numbered SQL suites and migrations must never be gated");
  assert.deepEqual(skipped.sort(), fullOnly);
  assert.match(sh, /MODE="\$\{TEST_DB_MODE:-full\}"/);
});

test("test-db.sh: invalid TEST_DB_MODE fails closed before touching any database", () => {
  for (const mode of ["FAST", "fast ", "none", "skip", "0", "1", "docs"]) {
    const r = spawnSync("bash", ["scripts/test-db.sh"], { env: { PATH: process.env.PATH, TEST_DB_MODE: mode, TEST_DATABASE_URL: "postgresql://127.0.0.1:1/none" }, encoding: "utf8" });
    assert.equal(r.status, 2, `mode=${JSON.stringify(mode)}`);
    assert.match(r.stderr, /Invalid TEST_DB_MODE/);
  }
});
