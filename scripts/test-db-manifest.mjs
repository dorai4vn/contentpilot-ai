// Coverage manifest for the FULL DB suite (issue #176). Pure functions + tiny CLI; no deps, no network, no secrets.
// A "unit" = one expensive/destructive script under tests/db/{concurrency,benchmark,rollback}. The numbered SQL prefix
// (shim, migrations, hooks, [1-9]*.sql) is rebuilt in EVERY shard on purpose and is not part of the shard coverage set.
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { lstatSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const SHARD_NAMES = ["cp08p4", "cp07q", "rest"];
export const FULL_ROUNDS = 200;
// Audited inventory: EVERY unit must be assigned here (two slow shards + REST). A new, renamed, removed or unlisted unit fails
// closed until this file is updated; counts are derived, never hard-coded.
export const NAMED = {
  cp08p4: ["concurrency/cp08_phase4_authorization.sh"],
  cp07q: ["concurrency/cp07_queue.sh"],
};
export const REST = [
  "concurrency/automation_history.sh",
  "concurrency/automation_modes.sh",
  "concurrency/content_profile_revision.sh",
  "concurrency/cp06_budget.sh",
  "concurrency/cp06_e2e_adapter.sh",
  "concurrency/cp06_image_adapter.sh",
  "concurrency/cp06_images.sh",
  "concurrency/cp06_result.sh",
  "concurrency/cp06_selection.sh",
  "concurrency/cp08_phase0_dr5.sh",
  "concurrency/cp08_phase2_approvals.sh",
  "concurrency/cp08_phase3_stop_quota.sh",
  "concurrency/cp08_phase5_abort_late.sh",
  "concurrency/cp08_phase6_boundary_race.sh",
  "concurrency/image_dedup.sh",
  "concurrency/image_guard.sh",
  "concurrency/route_claim.sh",
  "concurrency/semantic_dedup.sh",
  "benchmark/cp07_bench.sh",
  "rollback/cp04_rollback.sh",
  "rollback/cp05_rollback.sh",
  "rollback/cp06_rollback.sh",
  "rollback/cp07_rollback.sh",
  "rollback/cp08_phase0_rollback.sh",
  "rollback/cp08_phase1_rollback.sh",
  "rollback/cp08_phase2_rollback.sh",
  "rollback/cp08_phase3_rollback.sh",
  "rollback/cp08_phase4_rollback.sh",
  "rollback/cp08_phase5_rollback.sh",
  "rollback/cp08_phase71_rollback.sh",
  "rollback/cp08_phase71c_rollback.sh",
  "rollback/cp09_b_rollback.sh",
  "rollback/fb1_rollback.sh",
  "rollback/fb3_rollback.sh",
  "rollback/fb4_rollback.sh",
  "rollback/mc_p1_rollback.sh",
  "rollback/mc_p2a_rollback.sh",
  "rollback/mc_p2b_rollback.sh",
  "rollback/mc_p3d_rollback.sh",
  "rollback/mc_p4b_rollback.sh",
  "rollback/mc_p4c_rollback.sh",
];
// Only audited non-unit files allowed beside the units (anything else in the 3 directories is rejected).
export const HELPERS = ["benchmark/cp07_bench_stats.py"];
const GROUPS = ["concurrency", "benchmark", "rollback"]; // order == scripts/test-db.sh (full)
const SAFE = /^(concurrency|benchmark|rollback)\/[A-Za-z0-9_]+\.sh$/;

/** Unit IDs found on disk, in test-db.sh execution order. Rejects symlinks / non-regular files / unsafe names. */
export function listUnits(testsDir) {
  const ids = [];
  for (const g of GROUPS) {
    const names = readdirSync(join(testsDir, g)).sort();
    for (const n of names) {
      if (HELPERS.includes(`${g}/${n}`)) {
        if (!lstatSync(join(testsDir, g, n)).isFile()) throw new Error(`helper is not a regular file: ${g}/${n}`);
        continue;
      }
      if (!n.endsWith(".sh")) throw new Error(`unexpected file in ${g}: ${n}`);
      const id = `${g}/${n}`;
      if (!SAFE.test(id)) throw new Error(`unsafe unit path: ${id}`);
      if (!lstatSync(join(testsDir, id)).isFile()) throw new Error(`not a regular file (symlink?): ${id}`);
      ids.push(id);
    }
  }
  return ids;
}

/** Partition of all units: cp08p4 / cp07q / rest. Throws on unassigned, missing, duplicate or doubly-assigned units. */
export function partition(all) {
  const set = new Set(all);
  if (set.size !== all.length) throw new Error("duplicate unit on disk");
  const named = Object.values(NAMED).flat();
  for (const id of named) if (!set.has(id)) throw new Error(`named unit missing on disk: ${id}`);
  const assigned = [...named, ...REST];
  if (new Set(assigned).size !== assigned.length) throw new Error("unit assigned to two shards");
  const unassigned = all.filter((i) => !assigned.includes(i));
  if (unassigned.length) throw new Error(`unassigned unit(s) on disk (add to REST/NAMED): ${unassigned}`);
  const gone = REST.filter((i) => !set.has(i));
  if (gone.length) throw new Error(`assigned unit(s) missing on disk: ${gone}`);
  return { ...Object.fromEntries(Object.entries(NAMED).map(([k, v]) => [k, [...v]])), rest: [...REST] };
}

export const hashIds = (ids) => createHash("sha256").update([...ids].sort().join("\n") + "\n").digest("hex");

/** Executed IDs of one shard must equal its expected set exactly (no duplicates, missing, extra). */
export function checkExecuted(expected, executed) {
  if (new Set(executed).size !== executed.length) throw new Error("duplicate executed unit");
  const e = new Set(expected);
  const missing = expected.filter((i) => !executed.includes(i));
  const extra = executed.filter((i) => !e.has(i));
  if (missing.length || extra.length) throw new Error(`executed set mismatch missing=[${missing}] extra=[${extra}]`);
}

/** Build the evidence record for a shard that ACTUALLY passed. */
export function buildRecord({ shard, sha, checkout, expectedCheckout, rounds, expected, executed }) {
  if (!/^[0-9a-f]{40}$/.test(sha ?? "")) throw new Error("invalid head sha");
  if (!/^[0-9a-f]{40}$/.test(checkout ?? "") || checkout !== expectedCheckout) throw new Error(`checkout sha ${checkout} != expected ${expectedCheckout}`);
  if (rounds !== FULL_ROUNDS) throw new Error(`rounds must be ${FULL_ROUNDS}, got ${rounds}`);
  checkExecuted(expected, executed);
  return { shard, sha, checkout, rounds, count: executed.length, hash: hashIds(executed), ids: [...executed].sort() };
}

/**
 * Aggregator decision. results = {cp08p4,cp07q,rest} job results; records = {name: record|undefined}.
 * Fail closed on anything but exact success + exact coverage. Returns the total unit count.
 */
export function gate({ expectedSha, expectedCheckout, results, records, all }) {
  if (!/^[0-9a-f]{40}$/.test(expectedSha ?? "")) throw new Error("invalid expected sha");
  if (!/^[0-9a-f]{40}$/.test(expectedCheckout ?? "")) throw new Error("invalid expected checkout sha");
  const parts = partition(all);
  const seen = [];
  for (const s of SHARD_NAMES) {
    if (results?.[s] !== "success") throw new Error(`shard ${s} result=${results?.[s]} (cancelled/skipped/failure is not success)`);
    const r = records?.[s];
    if (!r || typeof r !== "object") throw new Error(`shard ${s}: record missing/empty`);
    if (r.shard !== s) throw new Error(`shard ${s}: record names shard ${r.shard}`);
    if (r.sha !== expectedSha) throw new Error(`shard ${s}: sha ${r.sha} != ${expectedSha}`);
    if (r.checkout !== expectedCheckout) throw new Error(`shard ${s}: checkout ${r.checkout} != ${expectedCheckout}`);
    if (r.rounds !== FULL_ROUNDS) throw new Error(`shard ${s}: rounds ${r.rounds} != ${FULL_ROUNDS}`);
    if (!Array.isArray(r.ids)) throw new Error(`shard ${s}: ids invalid`);
    checkExecuted(parts[s], r.ids);
    if (r.count !== r.ids.length || r.hash !== hashIds(r.ids)) throw new Error(`shard ${s}: count/hash mismatch`);
    seen.push(...r.ids);
  }
  checkExecuted(all, seen); // union == every unit exactly once
  return seen.length;
}

// CLI: list <shard|all> | record <shard> <execLog> <out> (env HEAD_SHA, CHECKOUT_SHA) | gate (env RESULT_<SHARD>, REC_<SHARD> json, EXPECTED_SHA, EXPECTED_CHECKOUT_SHA)
const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
  const tests = join(root, "tests/db");
  const [cmd, a, b, c] = process.argv.slice(2);
  try {
    const all = listUnits(tests);
    const parts = partition(all);
    if (cmd === "list") {
      if (a !== "all" && !SHARD_NAMES.includes(a)) throw new Error(`invalid shard ${a}`);
      console.log((a === "all" ? all : parts[a]).join("\n"));
    } else if (cmd === "record") {
      const executed = readFileSync(b, "utf8").split("\n").filter(Boolean);
      const sharded = a !== "all";
      const rec = buildRecord({ shard: a, sha: process.env.HEAD_SHA, checkout: execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim(), expectedCheckout: process.env.CHECKOUT_SHA, rounds: Number(process.env.CP07_RACE_ROUNDS ?? FULL_ROUNDS), expected: sharded ? parts[a] : all, executed });
      writeFileSync(c, JSON.stringify(rec) + "\n");
      console.log(`manifest ok: shard=${a} count=${rec.count} hash=${rec.hash}`);
    } else if (cmd === "gate") {
      const records = {}, results = {};
      for (const s of SHARD_NAMES) {
        results[s] = process.env[`RESULT_${s.toUpperCase()}`];
        try { records[s] = JSON.parse(process.env[`REC_${s.toUpperCase()}`] ?? ""); } catch { records[s] = undefined; }
      }
      console.log(`gate ok: ${gate({ expectedSha: process.env.EXPECTED_SHA, expectedCheckout: process.env.EXPECTED_CHECKOUT_SHA, results, records, all })} units`);
    } else throw new Error("usage: list|record|gate");
  } catch (e) {
    console.error(`::error::test-db manifest: ${e.message}`);
    process.exit(1);
  }
}
