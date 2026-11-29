// FN11-A3d: raw finite SigLIP (sigmoid) scores per prompt per image. Run ONLY on the calibration split while tuning.
// usage: node fn11-bench-raw.mjs <dir with meta.json> <out.json>
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import sharp from "sharp";
import { pipeline, RawImage, env } from "@huggingface/transformers";
const [dir, outFile] = process.argv.slice(2);
env.cacheDir = process.env.SPORTS_IMAGE_MODEL_CACHE || "/tmp/fn11/model"; env.allowLocalModels = false;
const REV = "4649052661e53c7000355844105f8a1792088239";
const P = {
  match: ["football players playing a soccer match on a pitch", "a footballer in action during a soccer game", "football players celebrating a goal"],
  person: ["a professional footballer in a football kit", "a football coach or manager", "a football coach speaking at a press conference", "a footballer holding a club shirt at a signing", "an injured footballer receiving treatment"],
  youth: ["young boys playing a football match"],
  neg: ["a painting or artwork", "a building exterior", "a city street or seafront", "a club logo or badge", "an empty stadium with no players", "a landscape or nature", "a portrait of a person not playing sport", "basketball or another sport", "a cathedral interior", "a map or diagram"],
};
const labels = [...P.match, ...P.person, ...P.youth, ...P.neg];
const t0 = performance.now();
const clf = await pipeline("zero-shot-image-classification", "Xenova/siglip-base-patch16-224", { dtype: "q8", revision: REV });
const cold = Math.round(performance.now() - t0);
const meta = JSON.parse(readFileSync(join(dir, "meta.json"), "utf8"));
const rows = []; let peak = 0;
for (const m of meta) {
  const jpeg = await sharp(join(dir, m.file)).resize(384, 384, { fit: "cover" }).jpeg({ quality: 85 }).toBuffer();
  const img = await RawImage.fromBlob(new Blob([jpeg], { type: "image/jpeg" }));
  const s = performance.now();
  const res = await clf(img, labels, { hypothesis_template: "This is a photo of {}." });
  const ms = Math.round(performance.now() - s); peak = Math.max(peak, process.memoryUsage().rss);
  const sc = Object.fromEntries(res.map((r) => [r.label, r.score]));
  if (!Object.values(sc).every(Number.isFinite)) throw new Error("non-finite score " + m.file);
  rows.push({ file: m.file, cls: m.cls, title: m.title, method: m.method, ms, scores: sc });
}
writeFileSync(outFile, JSON.stringify({ model: "Xenova/siglip-base-patch16-224@" + REV.slice(0, 7), coldLoadMs: cold, peakRssMB: Math.round(peak / 1e6), labels, rows }, null, 1));
console.log("done", rows.length, "cold", cold, "peakMB", Math.round(peak / 1e6));
