// EQG v1.0 L0: advisory fixture lint (narrow heuristic, NOT a SQL parser; bounded input).
// FAIL only when PROVABLE from the text: two consecutive `insert into public.hubs` whose workspace_id AND project_id are the SAME
// plain SQL string literals (no ${}, no cast/function), with no reset, comment, branch/function keyword, ON CONFLICT or
// NOT EXISTS in/between them (hubs_workspace_project_key unique (workspace_id, project_id)).
// Identical *dynamic* expressions (e.g. ${q(project)}) cannot be proven to hold the same runtime value (reassignment, function
// calls, branches, separate lifecycles) => REVIEW, and the real constraint check is L2 (scripts/eqg-fixture-preflight.cjs).
// It never reports "valid": NO_FINDING only means "this one rule found nothing".
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export const MAX_BYTES = 1_000_000;
const INSERT = /insert\s+into\s+(?:public\.)?hubs\s*\(([^)]*)\)\s*(values|select|\S)/gi;
const RESET = /\b(delete\s+from|truncate|rollback|commit|begin|drop|savepoint)\b/i;
const UNSURE = /--|\/\*|\/\/|\b(if|else|switch|case|when|try|catch|function|return|for|while)\b|=>/i;
const LITERAL = /^'(?:[^'$]|'')*'$/;

// Splits the first top-level `( ... )` tuple after `values` on commas, honouring quotes, parens and ${...}.
function firstTuple(text, from) {
  const start = text.indexOf("(", from);
  if (start < 0) return null;
  const parts = [];
  let depth = 0, cur = "", quote = "";
  for (let i = start; i < text.length; i++) {
    const c = text[i];
    if (quote) { cur += c; if (c === quote) quote = ""; continue; }
    if (c === "'" || c === '"' || c === "`") { quote = c; cur += c; continue; }
    if (c === "(" || c === "{") { depth++; if (depth > 1 || c === "{") cur += c; continue; }
    if (c === ")" || c === "}") { depth--; if (depth === 0 && c === ")") { parts.push(cur.trim()); return parts; } cur += c; continue; }
    if (c === "," && depth === 1) { parts.push(cur.trim()); cur = ""; continue; }
    cur += c;
  }
  return null;
}

/** @returns {{verdict:"FAIL"|"REVIEW"|"NO_FINDING", findings:string[]}} */
export function lintFixture(text) {
  if (typeof text !== "string" || Buffer.byteLength(text) > MAX_BYTES) return { verdict: "REVIEW", findings: ["input missing or larger than 1 MB: REQUIRES L2"] };
  const findings = [];
  const seen = [];
  let review = false;
  for (const m of text.matchAll(INSERT)) {
    const cols = m[1].split(",").map((c) => c.trim().toLowerCase());
    const wi = cols.indexOf("workspace_id"), pi = cols.indexOf("project_id");
    const vals = m[2].toLowerCase() === "values" ? firstTuple(text, m.index + m[0].length - m[2].length) : null;
    const norm = (v) => v.replace(/\s+/g, " ");
    if (wi < 0 || pi < 0 || !vals || vals.length !== cols.length || /generate_series|\bselect\b/i.test(text.slice(m.index, m.index + 400).split(";")[0])) {
      review = true; findings.push(`REVIEW @${m.index}: hubs insert not statically readable (dynamic/select/missing columns): REQUIRES L2`);
      continue;
    }
    const stmt = text.slice(m.index, text.indexOf(";", m.index) < 0 ? m.index + 600 : text.indexOf(";", m.index));
    if (/on\s+conflict|not\s+exists/i.test(stmt)) { review = true; findings.push(`REVIEW @${m.index}: hubs insert with ON CONFLICT / NOT EXISTS: REQUIRES L2`); continue; }
    seen.push({ at: m.index, end: m.index + m[0].length, ws: norm(vals[wi]), project: norm(vals[pi]) });
  }
  for (let i = 1; i < seen.length; i++) {
    const a = seen[i - 1], b = seen[i];
    if (a.ws !== b.ws || a.project !== b.project) continue;
    const between = text.slice(a.end, b.at);
    const literal = LITERAL.test(a.ws) && LITERAL.test(a.project);
    if (literal && !RESET.test(between) && !UNSURE.test(between) && !UNSURE.test(text.slice(a.at, a.end)) && !UNSURE.test(text.slice(b.at, b.end))) {
      findings.push(`FAIL @${b.at}: second hubs insert repeats the literal workspace_id/project_id (${a.project}) of the previous one; unique hubs_workspace_project_key (supabase/migrations/20261206090000_hub_registry.sql) rejects it (23505). Give each HUB its own project.`);
    } else {
      review = true; findings.push(`REVIEW @${b.at}: consecutive hubs inserts use the same (workspace_id, project_id) expression (${a.project}); likely hubs_workspace_project_key (23505) unless values differ at runtime, a reset/branch/reassignment/separate lifecycle applies. Not provable from text: REQUIRES L2`);
    }
  }
  const verdict = findings.some((f) => f.startsWith("FAIL")) ? "FAIL" : review ? "REVIEW" : "NO_FINDING";
  return { verdict, findings };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let worst = 0;
  for (const file of process.argv.slice(2)) {
    const t0 = performance.now();
    const { verdict, findings } = lintFixture(readFileSync(file, "utf8"));
    console.log(`${verdict} ${file} (${(performance.now() - t0).toFixed(0)} ms)${verdict === "NO_FINDING" ? " - one rule only; NOT validation, run L2 for fixture changes" : ""}`);
    for (const f of findings) console.log(`  ${f}`);
    if (verdict === "FAIL") worst = 1;
  }
  process.exit(worst);
}
