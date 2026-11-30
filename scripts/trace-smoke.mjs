// Native smoke test run INSIDE an isolated trace bundle (see trace-isolate.mjs). Offline, no model download:
//  1. onnxruntime-node loads its binding + libonnxruntime.so.1 and runs a hand-built Identity model.
//  2. sharp decodes/crops like the image gate (rotate+resize cover/attention+jpeg) and rejects garbage.
//  3. the sharp nested under @huggingface/transformers (its own libvips) works.
// Usage: cd <bundle> && node <repo>/scripts/trace-smoke.mjs   (resolves packages from the bundle's node_modules)
import { createRequire } from "node:module";
import { join } from "node:path";

const require = createRequire(join(process.cwd(), "noop.js"));
let failed = 0;
const ok = (name, cond, extra = "") => { console.log(`${cond ? "PASS" : "FAIL"} ${name} ${extra}`); if (!cond) failed += 1; };

// Minimal ONNX ModelProto: graph "g": Identity(x:float[1,4]) -> y, opset 13, ir_version 8.
const varint = (n) => { const b = []; while (n > 127) { b.push((n & 127) | 128); n >>>= 7; } b.push(n); return b; };
const field = (no, wt, payload) => [...varint((no << 3) | wt), ...payload];
const bytes = (no, arr) => field(no, 2, [...varint(arr.length), ...arr]);
const str = (no, s) => bytes(no, [...Buffer.from(s)]);
const dim = (v) => bytes(1, field(1, 0, varint(v)));
const tensorType = bytes(1, [...field(1, 0, varint(1)), ...bytes(2, [...dim(1), ...dim(4)])]);
const valueInfo = (no, name) => bytes(no, [...str(1, name), ...bytes(2, tensorType)]);
const node = bytes(1, [...str(1, "x"), ...str(2, "y"), ...str(4, "Identity")]);
const graph = bytes(7, [...node, ...str(2, "g"), ...valueInfo(11, "x"), ...valueInfo(12, "y")]);
const model = Uint8Array.from([...field(1, 0, varint(8)), ...graph, ...bytes(8, [...str(1, ""), ...field(2, 0, varint(13))])]);

try {
  const ort = require("onnxruntime-node");
  const session = await ort.InferenceSession.create(model);
  const out = await session.run({ x: new ort.Tensor("float32", Float32Array.from([1, 2, 3, 4]), [1, 4]) });
  ok("onnxruntime InferenceSession.create+run", Array.from(out.y.data).join(",") === "1,2,3,4", `-> ${Array.from(out.y.data)}`);
} catch (e) { ok("onnxruntime InferenceSession.create+run", false, String(e?.code ?? e?.message ?? e)); }

async function sharpCheck(label, sharp) {
  try {
    const src = await sharp({ create: { width: 1600, height: 900, channels: 3, background: "#336699" } }).jpeg().toBuffer();
    const out = await sharp(src).rotate().resize(1080, 1080, { fit: "cover", position: "attention" }).jpeg({ quality: 86 }).toBuffer({ resolveWithObject: true });
    ok(`${label} decode+crop`, out.info.width === 1080 && out.info.height === 1080 && out.info.format === "jpeg");
    let rejected = false;
    try { await sharp(Buffer.from("not an image at all")).metadata(); } catch { rejected = true; }
    ok(`${label} rejects garbage`, rejected);
  } catch (e) { ok(`${label} decode+crop`, false, String(e?.message ?? e)); }
}
try { await sharpCheck("sharp(root)", require("sharp")); } catch (e) { ok("sharp(root) load", false, String(e?.message ?? e)); }
try {
  // The route traces the ESM entry (dist/transformers.node.mjs); the CJS entry is not in the bundle.
  const nested = createRequire(join(process.cwd(), "node_modules/@huggingface/transformers/noop.js"));
  await sharpCheck("sharp(transformers-nested)", nested("sharp"));
} catch (e) { ok("sharp(transformers-nested) load", false, String(e?.message ?? e)); }
try { await import(join(process.cwd(), "node_modules/@huggingface/transformers/dist/transformers.node.mjs")); ok("transformers import", true); } catch (e) { ok("transformers import", false, String(e?.message ?? e)); }

process.exit(failed ? 1 : 0);
