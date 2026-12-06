// Regenerates src/app/icon.svg and src/app/favicon.ico from the ONE canonical logo geometry
// (src/lib/brand/logo-geometry.json, also used by <LogoSymbol/>). Both outputs have a fully
// transparent background. Run: node scripts/generate-brand-assets.mjs
import { readFileSync, writeFileSync } from "node:fs";
import sharp from "sharp";

const g = JSON.parse(readFileSync("src/lib/brand/logo-geometry.json", "utf8"));
const body = g.paths
  .map((d) => `  <path d="${d}" fill="${g.color}" stroke="${g.color}" stroke-width="${g.strokeWidth}" stroke-linejoin="round"/>`)
  .join("\n");
const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="${g.viewBox}" fill="none">\n${body}\n</svg>\n`;
writeFileSync("src/app/icon.svg", svg);

const sizes = [16, 32, 48];
const pngs = [];
for (const s of sizes) {
  pngs.push(await sharp(Buffer.from(svg), { density: (72 * s) / 32 * 4 }).resize(s, s).ensureAlpha().png().toBuffer());
}
const header = Buffer.alloc(6);
header.writeUInt16LE(0, 0); header.writeUInt16LE(1, 2); header.writeUInt16LE(sizes.length, 4);
let offset = 6 + 16 * sizes.length;
const dir = Buffer.alloc(16 * sizes.length);
sizes.forEach((s, i) => {
  const e = dir.subarray(i * 16, i * 16 + 16);
  e.writeUInt8(s, 0); e.writeUInt8(s, 1); e.writeUInt8(0, 2); e.writeUInt8(0, 3);
  e.writeUInt16LE(1, 4); e.writeUInt16LE(32, 6);
  e.writeUInt32LE(pngs[i].length, 8); e.writeUInt32LE(offset, 12);
  offset += pngs[i].length;
});
writeFileSync("src/app/favicon.ico", Buffer.concat([header, dir, ...pngs]));
console.log("wrote icon.svg + favicon.ico", sizes.join("/"));
