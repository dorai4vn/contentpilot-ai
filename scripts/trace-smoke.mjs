// Native smoke test run INSIDE an isolated trace bundle (see trace-isolate.mjs). Offline, no network, no model:
//  1. root sharp decodes/crops exactly like the image gate (rotate + resize cover/attention + jpeg) at 1080x1080.
//  2. sharp rejects invalid bytes (garbage, truncated JPEG) instead of producing an image.
// IPL removed ONNX/Transformers: there is nothing else to load. Usage: cd <bundle> && node <repo>/scripts/trace-smoke.mjs
import { createRequire } from "node:module";
import { join } from "node:path";

const require = createRequire(join(process.cwd(), "noop.js"));
let failed = 0;
const ok = (name, cond, extra = "") => { console.log(`${cond ? "PASS" : "FAIL"} ${name} ${extra}`); if (!cond) failed += 1; };

try {
  const sharp = require("sharp");
  const src = await sharp({ create: { width: 1600, height: 900, channels: 3, background: "#336699" } }).jpeg().toBuffer();
  const out = await sharp(src).rotate().resize(1080, 1080, { fit: "cover", position: "attention" }).jpeg({ quality: 86 }).toBuffer({ resolveWithObject: true });
  ok("sharp decode+crop 1080x1080", out.info.width === 1080 && out.info.height === 1080 && out.info.format === "jpeg");
  const rejects = async (bytes) => { try { await sharp(bytes).rotate().resize(1080, 1080).jpeg().toBuffer(); return false; } catch { return true; } };
  ok("sharp rejects garbage bytes", await rejects(Buffer.from("not an image at all")));
  ok("sharp rejects a truncated JPEG", await rejects(src.subarray(0, 200)));
} catch (e) { ok("sharp load/crop", false, String(e?.message ?? e)); }

process.exit(failed ? 1 : 0);
