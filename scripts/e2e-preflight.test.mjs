import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";

// #167: static preflight of scripts/e2e-local.sh (no npm/DB/build). Must fail closed on bad selections.
const run = (browser, ...suites) =>
  spawnSync("bash", ["scripts/e2e-local.sh", ...suites], {
    env: { ...process.env, E2E_PREFLIGHT_ONLY: "1", E2E_BROWSER: browser },
    encoding: "utf8",
  });

test("focused channel-automation: any exact browser, no implicit expansion", () => {
  for (const b of ["chromium", "firefox", "webkit"]) {
    const r = run(b, "channel-automation");
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /suites=channel-automation browser=/);
  }
});

test("hub-management still expands to its companions on every browser", () => {
  const r = run("webkit", "hub-management");
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /suites=hub-management content-profiles channel-automation /);
});

test("invalid suite, browser, or non-chromium combination exits 2", () => {
  assert.equal(run("chromium", "nope").status, 2);
  assert.equal(run("chromium", "../x").status, 2);
  assert.equal(run("ie", "smoke").status, 2);
  assert.equal(run("firefox", "smoke").status, 2);
});
