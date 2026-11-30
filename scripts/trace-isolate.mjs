// Copies ONLY the files in a route's .nft.json trace into an empty directory outside the repo, preserving the
// layout, so the native smoke test proves the traced bundle (not the full node_modules) is self-sufficient.
// Usage: node scripts/trace-isolate.mjs <route-nft-json> <empty-target-dir>
//   e.g. node scripts/trace-isolate.mjs .next/server/app/api/cron/sports-news/route.js.nft.json /tmp/bundle
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";

const [nftArg, targetArg] = process.argv.slice(2);
if (!nftArg || !targetArg) { console.error("usage: trace-isolate.mjs <nft.json> <target-dir>"); process.exit(2); }
const nft = resolve(nftArg), target = resolve(targetArg), repo = resolve(".");
if (target.startsWith(repo + "/") || target === repo) { console.error("target must be outside the repo"); process.exit(2); }
if (existsSync(target) && readdirSync(target).length) { console.error("target must be empty"); process.exit(2); }
mkdirSync(target, { recursive: true });
let n = 0, bytes = 0;
for (const rel of JSON.parse(readFileSync(nft, "utf8")).files ?? []) {
  const src = resolve(dirname(nft), rel);
  if (!existsSync(src) || !statSync(src).isFile()) continue;
  const dest = join(target, relative(repo, src));
  mkdirSync(dirname(dest), { recursive: true });
  cpSync(src, dest, { dereference: false });
  n += 1; bytes += statSync(src).size;
}
console.log(`isolated ${n} files, ${(bytes / 1e6).toFixed(2)} MB -> ${target}`);
