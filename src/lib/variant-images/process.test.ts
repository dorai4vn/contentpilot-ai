import { describe, expect, it, vi } from "vitest";
import sharp, { type Metadata, type Sharp } from "sharp";

vi.mock("server-only", () => ({}));
import { deriveJpeg, ImageRejected, persistStoryImage, validateOriginal, type ImageEngine } from "./process";
import { derivationKey } from "../variants/derive";

const noise = (w: number, h: number) => { const b = Buffer.alloc(w * h * 3); for (let i = 0; i < b.length; i++) b[i] = (i * 7919 + (i >> 5)) & 255; return b; };
const jpeg = (w: number, h: number, extra: (s: Sharp) => Sharp = (s) => s) => extra(sharp(noise(w, h), { raw: { width: w, height: h, channels: 3 } })).jpeg({ quality: 60 }).toBuffer();
const png = (w: number, h: number, color = "#336699") => sharp({ create: { width: w, height: h, channels: 3, background: color } }).png().toBuffer();
const reason = async (p: Promise<unknown>) => p.then(() => "ok", (e) => (e instanceof ImageRejected ? e.reason : `other:${e}`));

describe("validateOriginal (full decode)", () => {
  it("accepts a valid JPEG and PNG and reports decoded facts", async () => {
    expect(await validateOriginal(await jpeg(800, 600))).toMatchObject({ mime: "image/jpeg", width: 800, height: 600 });
    expect(await validateOriginal(await png(800, 600))).toMatchObject({ mime: "image/png", width: 800, height: 600 });
  });
  it("rejects truncated JPEG (valid header, missing scan data) and a header-only PNG", async () => {
    const j = await jpeg(800, 600);
    expect(await reason(validateOriginal(j.subarray(0, Math.floor(j.length / 2))))).toBe("undecodable");
    const p = await png(800, 600);
    expect(await reason(validateOriginal(p.subarray(0, 40)))).toBe("undecodable");
  });
  it("rejects garbage, empty and oversize byte counts", async () => {
    expect(await reason(validateOriginal(Buffer.from("not an image at all, just text padded........")))).toBe("undecodable");
    expect(await reason(validateOriginal(new Uint8Array(0)))).toBe("bytes_out_of_bounds");
    expect(await reason(validateOriginal(new Uint8Array(2_000_001)))).toBe("bytes_out_of_bounds");
  });
  it("rejects a pixel bomb (>25 MP, tiny file), tiny, and extreme-aspect images before/without trusting headers", async () => {
    const bomb = await png(6000, 4500); // 27 MP solid colour: a few KB
    expect(bomb.length).toBeLessThan(2_000_000);
    expect(await reason(validateOriginal(bomb))).toBe("undecodable"); // sharp's limitInputPixels refuses it
    expect(await reason(validateOriginal(await png(300, 300)))).toBe("dimensions_out_of_bounds");
    expect(await reason(validateOriginal(await png(3000, 800)))).toBe("aspect_out_of_bounds");
    expect(await reason(validateOriginal(await png(800, 3000)))).toBe("aspect_out_of_bounds");
    expect(await validateOriginal(await png(2400, 800))).toMatchObject({ width: 2400, height: 800 }); // exactly 3:1 is allowed
  });
  it("rejects animated / multi-page images", async () => {
    const frames = await Promise.all([png(500, 500, "#ff0000"), png(500, 500, "#00ff00")]);
    const anim = await sharp(frames, { join: { animated: true } }).webp().toBuffer();
    expect(await reason(validateOriginal(anim))).toBe("animated_or_multipage");
  });
});

describe("deriveJpeg (deterministic, metadata stripped)", () => {
  it("is byte-identical across runs, fits the spec box without upscaling, and strips EXIF", async () => {
    const src = await jpeg(2000, 1500, (s) => s.withExif({ IFD0: { Copyright: "secret-owner" } }));
    expect((await sharp(src).metadata()).exif).toBeDefined();
    const a = await deriveJpeg(src, "telegram_photo"), b = await deriveJpeg(src, "telegram_photo");
    expect(a.data.equals(b.data)).toBe(true);
    expect(a.facts).toMatchObject({ mime: "image/jpeg", width: 1280, height: 960 });
    const m = await sharp(a.data).metadata();
    expect(m.exif).toBeUndefined();
    expect(a.data.includes(Buffer.from("secret-owner"))).toBe(false);
    const fb = await deriveJpeg(src, "facebook_post");
    expect(fb.facts.width).toBe(1200);
    const small = await deriveJpeg(await jpeg(500, 400), "telegram_photo");
    expect(small.facts).toMatchObject({ width: 500, height: 400 }); // withoutEnlargement
  });
  it("respects the 512 KiB derivative cap by lowering quality deterministically", async () => {
    const d = await deriveJpeg(await png(1280, 1280), "telegram_photo");
    expect(d.facts.bytes).toBeLessThanOrEqual(512 * 1024);
  });
});

function fakeEngine(over: Partial<ImageEngine> = {}) {
  const calls: string[] = [];
  const store = async (kind: string, data: Uint8Array) => {
    calls.push(`store:${kind}`);
    const m = await sharp(Buffer.from(data)).metadata();
    return { sha256: `${kind}-${data.byteLength}`.padEnd(64, "0"), mime: `image/${m.format}`, width: m.width!, height: m.height!, bytes: data.byteLength, blob_ref: "pg:x" };
  };
  const engine: ImageEngine = {
    storeBlob: store as never,
    recordStoryImage: async () => (calls.push("asset"), "asset-1"),
    recordDerivative: async (a) => (calls.push(`derivative:${a.spec}:${a.derivationKey}`), "d-1"),
    bindAsset: async () => { calls.push("bind"); },
    ...over,
  };
  return { engine, calls };
}

describe("persistStoryImage (offline, trusted engine adapter double)", () => {
  it("validates in memory first: a bad image makes NO engine call (no orphan blob)", async () => {
    const { engine, calls } = fakeEngine();
    const j = await jpeg(800, 600);
    expect(await reason(persistStoryImage(engine, { sourceKind: "rss", sourceUrl: "https://a.example/x.jpg", data: j.subarray(0, 3000), spec: "telegram_photo" }))).toBe("undecodable");
    expect(calls).toEqual([]);
  });
  it("persists original -> asset -> derivative -> binding in order with the deterministic derivation key", async () => {
    const { engine, calls } = fakeEngine();
    const r = await persistStoryImage(engine, { sourceKind: "article", sourceUrl: "https://a.example/x.jpg", data: await jpeg(1600, 900), spec: "discord_image" });
    expect(calls.map((c) => c.split(":")[0] + (c.startsWith("store") ? `:${c.split(":")[1]}` : ""))).toEqual(["store:original", "asset", "store:derivative", "derivative", "bind"]);
    expect(calls[3]).toBe(`derivative:discord_image:${derivationKey(r.original.sha256, "discord_image")}`);
  });
  it("refuses when the engine's DB-derived facts differ from the validated bytes", async () => {
    const { engine } = fakeEngine({ storeBlob: async () => ({ sha256: "0".repeat(64), mime: "image/jpeg", width: 1, height: 1, bytes: 1, blob_ref: "pg:x" }) });
    expect(await reason(persistStoryImage(engine, { sourceKind: "rss", sourceUrl: "https://a.example/x.jpg", data: await jpeg(800, 600), spec: "telegram_photo" }))).toBe("blob_facts_mismatch");
  });
});
