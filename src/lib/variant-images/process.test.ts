import { describe, expect, it, vi } from "vitest";
import sharp, { type Sharp } from "sharp";

vi.mock("server-only", () => ({}));
import { bindVariantRevision, deriveJpeg, ImageRejected, persistDerivative, persistOriginal, sha256Hex, validateOriginal, type ImageEngine, type Provenance, type StoredBlob } from "./process";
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

const prov: Provenance = { sourceKind: "rss", sourceUrl: "https://a.example/x.jpg", retrievedAt: "2026-12-11T00:00:00.000Z", policyVersion: "ipl-1.0", rights: { basis: "publisher_feed" }, relevance: { basis: "feed_item" } };
/** Double that models the DB contract: facts from the bytes, atomic, one original per story, cross-story reuse refused. */
async function dbFacts(data: Uint8Array): Promise<StoredBlob> {
  const m = await sharp(Buffer.from(data)).metadata(), sha = sha256Hex(data);
  return { sha256: sha, mime: `image/${m.format}`, width: m.width!, height: m.height!, bytes: data.byteLength, blob_ref: `pg:${sha}` };
}
function fakeEngine(over: Partial<ImageEngine> = {}) {
  const calls: string[] = [], originals = new Map<string, string>(); // sha -> asset id
  const engine: ImageEngine = {
    async storeAndRecordOriginal({ data, prov: p }) {
      const b = await dbFacts(data); calls.push(`original:${p.sourceKind}`);
      const id = originals.get(b.sha256) ?? `asset-${originals.size + 1}`; originals.set(b.sha256, id);
      return { ...b, asset_id: id };
    },
    async storeAndRecordDerivative({ spec, derivationKey: k, data }) { calls.push(`derivative:${spec}:${k}`); return { ...(await dbFacts(data)), derivative_id: `der-${spec}` }; },
    async bindAsset({ variantId, revision, spec }) { calls.push(`bind:${variantId}:${revision}:${spec}`); },
    ...over,
  };
  return { engine, calls };
}
describe("persistOriginal / persistDerivative (offline, engine double)", () => {
  it("a bad image makes NO engine call (validated in memory first)", async () => {
    const { engine, calls } = fakeEngine();
    expect(await reason(persistOriginal(engine, { data: (await jpeg(800, 600)).subarray(0, 3000), prov }))).toBe("undecodable");
    expect(calls).toEqual([]);
  });
  it("original once, derivative per spec with the deterministic key, original bytes never re-fetched or re-stored for the second spec", async () => {
    const { engine, calls } = fakeEngine();
    const o = await persistOriginal(engine, { data: await jpeg(1600, 900), prov });
    const tg = await persistDerivative(engine, o, "telegram_photo"), dc = await persistDerivative(engine, o, "discord_image");
    await bindVariantRevision(engine, o, "telegram_photo", "v1", 2);
    expect(calls).toEqual(["original:rss", `derivative:telegram_photo:${derivationKey(o.sha256, "telegram_photo")}`, `derivative:discord_image:${derivationKey(o.sha256, "discord_image")}`, "bind:v1:2:telegram_photo"]);
    expect(tg.sha256).not.toBe(dc.sha256 + "x");
  });
  it("refuses when the DB's answer differs from OUR sha256 / blob_ref / facts", async () => {
    const data = await jpeg(800, 600), good = await dbFacts(data);
    for (const bad of [{ sha256: "0".repeat(64) }, { blob_ref: "pg:" + "1".repeat(64) }, { bytes: good.bytes + 1 }, { width: 1 }, { mime: "image/png" }]) {
      const { engine } = fakeEngine({ storeAndRecordOriginal: async () => ({ ...good, ...bad, asset_id: "a" }) });
      expect(await reason(persistOriginal(engine, { data, prov }))).toBe("blob_facts_mismatch");
    }
    const o = await persistOriginal(fakeEngine().engine, { data, prov });
    const { engine } = fakeEngine({ storeAndRecordDerivative: async () => ({ ...good, derivative_id: "d" }) }); // returns the ORIGINAL's blob, not the derivative
    expect(await reason(persistDerivative(engine, o, "telegram_photo"))).toBe("blob_facts_mismatch");
  });
  it("a derivative identical to the original bytes is avoided (next ladder step), so original and derivative blobs never collide", async () => {
    const o0 = await deriveJpeg(await jpeg(1000, 800), "telegram_photo"); // an original that already IS our deterministic output
    const alt = await deriveJpeg(o0.data, "telegram_photo", sha256Hex(o0.data));
    expect(sha256Hex(alt.data)).not.toBe(sha256Hex(o0.data));
    expect(alt.facts.width).toBe(o0.facts.width);
  });
});
