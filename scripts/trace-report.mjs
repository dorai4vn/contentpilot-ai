// Offline report of Next.js per-route file-trace sizes (.next/server/**/*.nft.json). Run after `npm run build`.
// Prints logical bytes per entry (sum of traced files), and the unique-by-realpath total across all entries.
// Usage: node scripts/trace-report.mjs [--json]
import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { dirname, join, resolve } from "node:path";

const root = resolve(".next/server");
if (!existsSync(root)) { console.error("no .next/server; run `npm run build` first"); process.exit(1); }

function* walk(dir) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) yield* walk(p);
    else if (e.name.endsWith(".nft.json")) yield p;
  }
}

const unique = new Map();
const entries = [];
for (const nft of walk(root)) {
  const files = JSON.parse(readFileSync(nft, "utf8")).files ?? [];
  let bytes = 0, count = 0;
  for (const rel of files) {
    let real;
    try { real = realpathSync(resolve(dirname(nft), rel)); } catch { continue; }
    let st; try { st = statSync(real); } catch { continue; }
    if (!st.isFile()) continue;
    bytes += st.size; count += 1; unique.set(real, st.size);
  }
  entries.push({ route: nft.slice(root.length, -".nft.json".length), files: count, bytes });
}
entries.sort((a, b) => b.bytes - a.bytes);
const mb = (n) => (n / 1e6).toFixed(2);
const totals = {
  entries: entries.length,
  logicalBytes: entries.reduce((s, e) => s + e.bytes, 0),
  uniqueFiles: unique.size,
  uniqueBytes: [...unique.values()].reduce((s, n) => s + n, 0),
};
if (process.argv.includes("--json")) console.log(JSON.stringify({ entries, totals }, null, 2));
else {
  for (const e of entries) console.log(`${mb(e.bytes).padStart(8)} MB ${String(e.files).padStart(5)} files  ${e.route}`);
  console.log(`\nlogical total: ${mb(totals.logicalBytes)} MB over ${totals.entries} entries`);
  console.log(`unique (realpath) total: ${mb(totals.uniqueBytes)} MB in ${totals.uniqueFiles} files`);
  console.log("NOTE: neither number is the Vercel-reported Functions Storage.");
}
