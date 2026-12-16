#!/usr/bin/env node
// CI tier classifier (issue #141). FAIL-CLOSED: anything not positively proven safe => "full".
// Tiers: docs (markdown-only), app (src/ only; DB suites cannot be affected), full (everything else).
// Input: `git diff --name-status --no-renames BASE HEAD` output (renames appear as delete+add, so BOTH paths are checked).
// Usage: node scripts/ci-classify.mjs <base-sha> <head-sha>   -> prints tier on stdout.
import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const SHA = /^[0-9a-f]{40}$/;
// Only positively-allowlisted shapes; every other path (workflows, scripts, package*, supabase, tests/db, .claude, config...) is full.
const DOCS = [/^docs\/.+\.md$/, /^[^/]+\.md$/];
const APP = [/^src\/.+\.(ts|tsx|css)$/];

export function classify(paths) {
  if (!Array.isArray(paths) || paths.length === 0) return "full";
  let tier = "docs";
  for (const p of paths) {
    if (typeof p !== "string" || p.includes("..") || p.startsWith("/") || p.includes("\0")) return "full";
    if (DOCS.some((r) => r.test(p))) continue;
    if (APP.some((r) => r.test(p))) tier = "app";
    else return "full";
  }
  return tier;
}

export function changedPaths(nameStatus) {
  return nameStatus.split("\n").filter(Boolean).map((l) => l.split("\t").slice(1)).flat();
}

function main() {
  const [base, head] = process.argv.slice(2);
  if (!SHA.test(base ?? "") || !SHA.test(head ?? "")) return "full";
  try {
    // Base drift: diff against the merge-base so a stale base cannot hide or invent changes; failure => full.
    const mb = execFileSync("git", ["merge-base", base, head], { encoding: "utf8" }).trim();
    if (!SHA.test(mb)) return "full";
    const out = execFileSync("git", ["diff", "--name-status", "--no-renames", mb, head], { encoding: "utf8" });
    return classify(changedPaths(out));
  } catch {
    return "full";
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) console.log(main());
