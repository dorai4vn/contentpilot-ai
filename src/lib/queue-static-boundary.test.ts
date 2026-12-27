// CP07 N-11 (static boundary) and N-H1/C-8 (static lock order). Reads files only: no database, no network, no runtime import of CP07.
import { execFileSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const ROOT = process.cwd();
const MIG = join(ROOT, "supabase/migrations");
const CP07 = readdirSync(MIG).filter((f) => /_cp07_.*\.sql$/.test(f)).sort();

function walk(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? walk(join(dir, e.name)) : [join(dir, e.name)],
  );
}

describe("CP07 N-11 static boundary", () => {
  it("has CP07 migrations to check", () => {
    expect(CP07.length).toBeGreaterThanOrEqual(4);
  });

  it("no application source references the CP07 queue (only SQL RPCs exist; nothing imports it)", () => {
    const self = join(ROOT, "src/lib/queue-static-boundary.test.ts");
    const hits = walk(join(ROOT, "src"))
      .filter((f) => /\.(ts|tsx|js|mjs|cjs)$/.test(f) && f !== self)
      .filter((f) => /\bpq_[a-z_]+|contentpilot_private\.pq_/.test(readFileSync(f, "utf8")));
    // src/types/database.ts is generated from the schema and may name tables; everything else must not.
    expect(hits.filter((f) => !f.endsWith("src/types/database.ts"))).toEqual([]);
  });

  it("FN12 delivery files do not mention pq_*", () => {
    const fn12 = walk(join(ROOT, "src")).filter((f) => /(worker|delivery-worker|dispatch|auto-delivery)\.ts$/.test(f));
    expect(fn12.length).toBeGreaterThan(0);
    for (const f of fn12) expect(readFileSync(f, "utf8")).not.toMatch(/\bpq_/);
  });

  it("package.json and FN12 are untouched relative to origin/main", () => {
    const git = (args: string[]) => execFileSync("git", args, { cwd: ROOT, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 180_000 });
    const hasBase = () => { try { git(["merge-base", "origin/main", "HEAD"]); return true; } catch { return false; } };
    if (!hasBase() && process.env.GITHUB_ACTIONS === "true") {
      // CI checkout is a depth-1 clone without origin/main (no workflow edit allowed here): deepen it from our own origin so the check is real, never vacuous.
      try { git(["fetch", "--no-tags", "--unshallow", "origin", "+refs/heads/main:refs/remotes/origin/main"]); } catch { /* fall through: fail closed below */ }
      if (!hasBase()) throw new Error("CI could not obtain origin/main: the static boundary check must not be skipped");
    }
    if (!hasBase()) return; // outside CI (no base ref in this checkout): the PR-level diff is the evidence
    const diff = git(["diff", "--name-only", "origin/main...HEAD", "--", "package.json", "package-lock.json", "src/"]);
    // N-11 scope: package files stay untouched and ONLY the explicit Phase 7 (#163) surface below may change under src/ — any other runtime/adapter/worker/dispatch
    // file is a boundary violation. The pq_* import ban above still covers all of src. Extending this list is a deliberate, reviewed act.
    const PHASE7 = [
      /^src\/app\/w\/\[workspaceId\]\/(channel-automation|approvals)\/(?!.*(worker|dispatch|delivery)).+\.tsx?$/,
      /^src\/app\/w\/\[workspaceId\]\/automation\/page\.tsx$/,
      /^src\/app\/w\/\[workspaceId\]\/hubs\/\[hubId\]\/(channels|profiles)\/page(\.test)?\.tsx$/,
      /^src\/app\/w\/_components\/workspace-nav(\.test)?\.tsx$/,
      /^src\/lib\/channel-automation\/[a-z-]+(\.test)?\.ts$/,
      /^src\/lib\/validation\/channel-automation(\.test)?\.ts$/,
      // CP09 (#183, owner-approved C-D): read-only Analytics Dashboard over the SELECT-only RPC; no pq_* reference (checked above), no worker/dispatch file.
      /^src\/app\/w\/\[workspaceId\]\/analytics\/(?!.*(worker|dispatch|delivery)).+\.tsx?$/,
      /^src\/lib\/analytics\/(?!.*(worker|dispatch|delivery))[a-z-]+(\.test)?\.ts$/,
      /^src\/lib\/validation\/analytics(\.test)?\.ts$/,
      // Multi-channel P3 (#203, Owner-approved design #204): worker fan-out + channel failure classes, exact files only; no pq_* reference (checked above).
      /^src\/lib\/sports-news\/(auto-delivery|delivery-worker|route-resolution|temporary-auto-publish|worker)\.ts$/,
      /^src\/lib\/sports-news\/(auto-route|route-resolution|temporary-auto-publish|worker-dynamic|worker-scan-dynamic|worker-scan-dynamic-rss)\.test\.ts$/,
      /^src\/lib\/channels\/failure-class(\.test)?\.ts$/,
      /^src\/lib\/publishing\/adapter\.ts$/,
      /^src\/lib\/publishing\/adapters\/social(\.test)?\.ts$/,
      // Multi-channel P4 (#203): per-channel send switch, cap form, route without channel picker; exact files only.
      /^src\/app\/w\/\[workspaceId\]\/automation\/actions\.ts$/,
      /^src\/app\/w\/\[workspaceId\]\/hubs\/\[hubId\]\/channels\/(actions(\.test)?\.ts|channel-manager(\.test)?\.tsx)$/,
      /^src\/app\/w\/(automation-page\.test\.tsx|route-action\.test\.ts)$/,
      /^src\/lib\/channels\/queries\.ts$/,
      /^src\/lib\/validation\/channels\.ts$/,
      // Facebook Connect FB2 (#203): OAuth route handlers, Page picker, Graph client, session crypto scope; exact files only.
      /^src\/app\/api\/facebook\/(connect|callback)\/route(\.test)?\.ts$/,
      /^src\/app\/w\/\[workspaceId\]\/hubs\/\[hubId\]\/channels\/facebook\/(page|picker)(\.test)?\.tsx$/,
      /^src\/lib\/channels\/(facebook-connect|crypto|health|queries)(\.test)?\.ts$/,
      /^src\/lib\/validation\/channels\.test\.ts$/,
      /^src\/lib\/queue-static-boundary\.test\.ts$/,
      /^src\/types\/database\.ts$/,
    ];
    const changed = diff.split("\n").filter((f) => f && (!f.startsWith("src/") ? true : !PHASE7.some((re) => re.test(f))));
    expect(changed).toEqual([]);
  }, 200_000);
});

// ---- static lock order -----------------------------------------------------------------------------------------------------
// Design N-H1: pq_hub_settings -> cv_variants -> pq_rate_buckets -> pq_deliveries -> pq_leases/pq_attempt_fences, never backwards.
const RANK: Record<string, number> = { pq_hub_settings: 1, cv_variants: 2, pq_rate_buckets: 3, pq_deliveries: 4, pq_leases: 5, pq_attempt_fences: 5 };
const TABLES = Object.keys(RANK).join("|");
const LOCK_READ = new RegExp(`\\b(?:from|join)\\s+(?:public\\.|contentpilot_private\\.)?(${TABLES})\\b[^;]*?\\bfor\\s+(?:share|update)\\b`, "g");
const LOCK_WRITE = new RegExp(`\\b(?:update|insert\\s+into|delete\\s+from)\\s+(?:only\\s+)?(?:public\\.|contentpilot_private\\.)?(${TABLES})\\b`, "g");
const CALL = /\b(?:contentpilot_private|public)\.(pq_[a-z_0-9]+)\s*\(/g;

type Ev = { pos: number; table?: string; call?: string; explicit: boolean; stmt: string };

function stripComments(s: string): string {
  return s.replace(/--[^\n]*/g, "").toLowerCase();
}

const HELPERS = new Set<string>(); // contentpilot_private.* functions: analysed only through their callers (they run under the caller's locks)
const UNLOCKED_CALLS: string[] = []; // helper called without the delivery lock it documents as "caller holds"
const NEEDS_DELIVERY_LOCK = new Set(["pq_expire_one", "pq_drop_lease"]);

function functions(): Map<string, string> {
  const defs = new Map<string, string>();
  for (const f of CP07) {
    const sql = stripComments(readFileSync(join(MIG, f), "utf8"));
    const re = /create\s+(?:or\s+replace\s+)?function\s+(public\.|contentpilot_private\.)?([a-z_0-9]+)\s*\(([\s\S]*?)\$\$([\s\S]*?)\$\$/g;
    for (const m of sql.matchAll(re)) {
      defs.set(m[2], m[4]); // later migrations override earlier definitions
      if (m[1] === "contentpilot_private.") HELPERS.add(m[2]);
    }
  }
  return defs;
}

function events(body: string): Ev[] {
  const ev: Ev[] = [];
  for (const m of body.matchAll(LOCK_READ)) ev.push({ pos: m.index!, table: m[1], explicit: true, stmt: m[0] });
  for (const m of body.matchAll(LOCK_WRITE)) ev.push({ pos: m.index!, table: m[1], explicit: false, stmt: m[0] });
  for (const m of body.matchAll(CALL)) ev.push({ pos: m.index!, call: m[1], explicit: false, stmt: m[0] });
  return ev.sort((a, b) => a.pos - b.pos);
}

/** Ordered first acquisitions of a function, with helper calls expanded. `held` = tables already locked by the caller. */
function acquisitions(name: string, defs: Map<string, string>, held: Set<string>, trail: string[] = []): { table: string; path: string }[] {
  const body = defs.get(name);
  if (!body || trail.includes(name)) return [];
  const out: { table: string; path: string }[] = [];
  const mine = new Set(held);
  for (const e of events(body)) {
    if (e.call) {
      if (NEEDS_DELIVERY_LOCK.has(e.call) && !mine.has("pq_deliveries")) UNLOCKED_CALLS.push(`${[...trail, name].join(" > ")} calls ${e.call}`);
      if (defs.has(e.call) && e.call !== name) for (const a of acquisitions(e.call, defs, mine, [...trail, name])) { out.push(a); mine.add(a.table); }
      continue;
    }
    const t = e.table!;
    if (mine.has(t)) continue; // a lock already held (row locks are taken once; later UPDATEs reuse them)
    mine.add(t);
    out.push({ table: t, path: [...trail, name].join(" > ") });
  }
  return out;
}

describe("CP07 static lock order (N-H1, C-8)", () => {
  const defs = functions();
  // every function that writes or locks a CP07/queue table; set_pq_hub_enabled lives in the schema migration
  const writers = [...defs.keys()].filter((n) => /^(pq_|set_pq_)/.test(n) && !HELPERS.has(n));

  it("finds the RPCs the design names", () => {
    for (const n of ["pq_enqueue_delivery", "pq_claim_deliveries", "pq_expire_leases", "pq_heartbeat", "pq_begin_send", "pq_finish_delivery",
      "pq_cancel", "pq_reconcile_delivery", "pq_supersede_revision", "set_pq_hub_enabled", "pq_expire_one"]) {
      expect(defs.has(n), n).toBe(true);
    }
  });

  it("acquires locks in non-decreasing N-H1 rank in every function and helper call path", () => {
    const bad: string[] = [];
    for (const n of writers) {
      const seq = acquisitions(n, defs, new Set());
      for (let i = 1; i < seq.length; i++) {
        if (RANK[seq[i].table] < RANK[seq[i - 1].table]) bad.push(`${n}: ${seq[i - 1].table} (${seq[i - 1].path}) then ${seq[i].table} (${seq[i].path})`);
      }
    }
    expect(bad).toEqual([]);
    expect(UNLOCKED_CALLS).toEqual([]);
  });

  it("is not vacuous: claim and begin_send show the full N-H1 sequence", () => {
    const claim = acquisitions("pq_claim_deliveries", defs, new Set()).map((a) => a.table);
    expect(claim.slice(0, 4)).toEqual(["pq_hub_settings", "cv_variants", "pq_rate_buckets", "pq_deliveries"]);
    const bs = acquisitions("pq_begin_send", defs, new Set()).map((a) => a.table);
    expect(bs.slice(0, 3)).toEqual(["pq_hub_settings", "cv_variants", "pq_deliveries"]);
  });

  it("multi-row explicit locks are taken in id order", () => {
    const bad: string[] = [];
    for (const [n, body] of defs) {
      for (const m of body.matchAll(LOCK_READ)) {
        if (/=\s*any\s*\(|\bin\s*\(\s*select/.test(m[0]) && !/order\s+by/.test(m[0])) bad.push(`${n}: ${m[0].slice(0, 120)}`);
      }
    }
    expect(bad).toEqual([]);
  });

  it("the detector itself flags a bucket lock taken after a delivery lock", () => {
    const fake = new Map([["pq_x", "select 1 from public.pq_deliveries where id = 1 for update; select 1 from contentpilot_private.pq_rate_buckets where a = 1 for update;"]]);
    const seq = acquisitions("pq_x", fake, new Set());
    expect(seq.map((s) => s.table)).toEqual(["pq_deliveries", "pq_rate_buckets"]);
    expect(RANK[seq[1].table]).toBeLessThan(RANK[seq[0].table]);
  });
});
