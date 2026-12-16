#!/usr/bin/env node
// CI tier classifier (issue #141). ADVISORY ONLY and FAIL-CLOSED: anything not positively proven docs-only => "full".
// Tiers: "docs" (only plain markdown under docs/ or repo root, regular files, add/modify/delete) | "full" (everything else).
// It never gates anything: the required checks in ci.yml always run the full suite.
// TRUST: run this file from the BASE revision (never from the PR head), see docs/ops/CI_TIERS.md.
// Usage: node ci-classify.mjs <base-sha> <head-sha>   -> prints exactly "docs" or "full" on stdout.
import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const SHA = /^[0-9a-f]{40}$/;
const OK_MODE = new Set(["100644", "000000"]); // regular non-executable file, or absent side of add/delete
const OK_STATUS = new Set(["A", "M", "D"]); // R/C/T/U/X/B/unknown => full
// Segment = no "." / ".." / empty; chars restricted so no control chars, backslash, spaces or unicode tricks.
const DOCS = /^(?:docs\/(?:[A-Za-z0-9_-][A-Za-z0-9._-]*\/)*)?[A-Za-z0-9_-][A-Za-z0-9._-]*\.md$/;

/** entries: [{status, oldMode, newMode, path}] */
export function classify(entries) {
  if (!Array.isArray(entries) || entries.length === 0) return "full";
  for (const e of entries) {
    if (!e || !OK_STATUS.has(e.status) || !OK_MODE.has(e.oldMode) || !OK_MODE.has(e.newMode)) return "full";
    if (typeof e.path !== "string" || !DOCS.test(e.path)) return "full";
  }
  return "docs";
}

/** Parse `git diff --raw -z` output (NUL-safe). Any malformed record => null (caller treats as full). */
export function parseRawZ(out) {
  if (typeof out !== "string" || out === "") return [];
  const parts = out.split("\0");
  if (parts.pop() !== "") return null; // must end with NUL
  const entries = [];
  for (let i = 0; i < parts.length; i += 2) {
    const m = /^:(\d{6}) (\d{6}) [0-9a-f]{40} [0-9a-f]{40} ([A-Z])\d*$/.exec(parts[i]);
    const path = parts[i + 1];
    if (!m || path === undefined || path === "") return null;
    entries.push({ oldMode: m[1], newMode: m[2], status: m[3], path });
  }
  return entries;
}

const git = (...a) => execFileSync("git", a, { encoding: "utf8", maxBuffer: 64 << 20 });

export function main(argv, run = git) {
  const [base, head, ...extra] = argv;
  if (extra.length || !SHA.test(base ?? "") || !SHA.test(head ?? "")) return "full";
  try {
    for (const s of [base, head]) if (run("cat-file", "-t", s).trim() !== "commit") return "full";
    // Base drift: the recorded base must BE the merge-base, otherwise the diff would not be what the PR changes.
    if (run("merge-base", base, head).trim() !== base) return "full";
    const out = run("diff", "--raw", "-z", "--no-renames", "--no-abbrev", "--no-ext-diff", base, head);
    const entries = parseRawZ(out);
    return entries === null ? "full" : classify(entries);
  } catch {
    return "full";
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) console.log(main(process.argv.slice(2)));
