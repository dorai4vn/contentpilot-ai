import "server-only";
import sharp, { type Metadata, type Sharp } from "sharp";
import { MAX_ORIGINAL_BYTES, SPECS, derivationKey, type SpecKey } from "../variants/derive";

/**
 * CP06 isolated image validation + deterministic derivation (sharp, already a dependency; no network, no FN12 change).
 *  - validateOriginal: FULL pixel decode (failOn "error"), so truncated / header-only / corrupt files are rejected; header metadata alone proves nothing.
 *    Bounds per approved design: <= 2 MB, 400..8000 px, <= 25 MP, aspect <= 3:1, single frame (animated / multi-page rejected before decode).
 *  - deriveJpeg: fixed pipeline (EXIF-orient, fit inside spec box, no upscaling, sRGB, fixed quality ladder, no metadata, no mozjpeg) => same input = same bytes.
 *    Output must also fit the DB derivative cap (512 KiB, <= 1280 px) and the spec cap; the ladder lowers quality deterministically until it fits.
 */
export const MAX_PIXELS = 25_000_000, MIN_SIDE = 400, MAX_SIDE = 8000, MAX_ASPECT = 3, MAX_DERIVATIVE_BYTES = 512 * 1024;
const QUALITY_LADDER = [82, 72, 62, 52, 42] as const;
export type ImageFacts = { mime: "image/jpeg" | "image/png" | "image/webp"; width: number; height: number; bytes: number };
export class ImageRejected extends Error { constructor(readonly reason: string) { super(reason); } }
const MIMES: Record<string, ImageFacts["mime"]> = { jpeg: "image/jpeg", png: "image/png", webp: "image/webp" };

export async function validateOriginal(data: Uint8Array): Promise<ImageFacts> {
  if (data.byteLength === 0 || data.byteLength > MAX_ORIGINAL_BYTES) throw new ImageRejected("bytes_out_of_bounds");
  const buf = Buffer.from(data);
  const opts = { limitInputPixels: MAX_PIXELS, failOn: "error", animated: true } as const; // animated: all frames are visible to metadata/decode
  let meta: Metadata;
  try { meta = await sharp(buf, opts).metadata(); } catch { throw new ImageRejected("undecodable"); }
  const mime = MIMES[meta.format ?? ""];
  const { width, height } = meta;
  if (!mime || !width || !height) throw new ImageRejected("unsupported_format");
  if ((meta.pages ?? 1) > 1) throw new ImageRejected("animated_or_multipage");
  if (width < MIN_SIDE || height < MIN_SIDE || width > MAX_SIDE || height > MAX_SIDE) throw new ImageRejected("dimensions_out_of_bounds");
  if (width * height > MAX_PIXELS) throw new ImageRejected("too_many_pixels");
  if (width > MAX_ASPECT * height || height > MAX_ASPECT * width) throw new ImageRejected("aspect_out_of_bounds");
  try { await sharp(buf, opts).raw().toBuffer(); } catch { throw new ImageRejected("undecodable"); } // full decode: truncated/corrupt data throws
  return { mime, width, height, bytes: buf.byteLength };
}

export async function deriveJpeg(original: Uint8Array, spec: SpecKey): Promise<{ data: Buffer; facts: ImageFacts; quality: number }> {
  const s = SPECS[spec], cap = Math.min(s.maxBytes, MAX_DERIVATIVE_BYTES);
  for (const quality of QUALITY_LADDER) {
    const { data, info } = await sharp(Buffer.from(original), { limitInputPixels: MAX_PIXELS, failOn: "error" })
      .rotate().resize(s.maxWidth, s.maxHeight, { fit: "inside", withoutEnlargement: true }).toColourspace("srgb")
      .jpeg({ quality, mozjpeg: false, chromaSubsampling: "4:2:0", progressive: false }).toBuffer({ resolveWithObject: true });
    if (data.byteLength <= cap) return { data, facts: { mime: "image/jpeg", width: info.width, height: info.height, bytes: data.byteLength }, quality };
  }
  throw new ImageRejected("derivative_too_large");
}

/** Trusted engine RPC adapter (the worker passes a thin wrapper over the engine-role RPCs; tests pass a double). */
export type StoredBlob = { sha256: string; mime: string; width: number; height: number; bytes: number; blob_ref: string };
export type ImageEngine = {
  storeBlob(kind: "original" | "derivative", data: Uint8Array): Promise<StoredBlob>;
  recordStoryImage(a: { sourceKind: "rss" | "article" | "search"; sourceUrl: string; blob: StoredBlob }): Promise<string>;
  recordDerivative(a: { assetId: string; spec: SpecKey; derivationKey: string; blob: StoredBlob }): Promise<string>;
  bindAsset(a: { assetId: string; spec: SpecKey }): Promise<void>;
};

/**
 * Validate EVERYTHING in memory first (original decode + derivative), so a predictably bad image creates no blob/row. Then persist in order
 * original blob -> asset -> derivative blob -> derivative -> binding. Every RPC is idempotent on identical input, so a crash is repaired by a retry;
 * a blob stored before a later conflict can remain unreferenced (no purge, D-15) — an atomic store+record RPC is a tracked gap.
 * The DB re-derives hash/MIME/size from the stored bytes and the engine adapter's facts must equal ours (cross-check, never trusted blindly).
 */
export async function persistStoryImage(engine: ImageEngine, a: { sourceKind: "rss" | "article" | "search"; sourceUrl: string; data: Uint8Array; spec: SpecKey }) {
  const facts = await validateOriginal(a.data);
  const d = await deriveJpeg(a.data, a.spec);
  const orig = await engine.storeBlob("original", a.data);
  if (orig.bytes !== facts.bytes || orig.mime !== facts.mime || orig.width !== facts.width || orig.height !== facts.height) throw new ImageRejected("blob_facts_mismatch");
  const assetId = await engine.recordStoryImage({ sourceKind: a.sourceKind, sourceUrl: a.sourceUrl, blob: orig });
  const der = await engine.storeBlob("derivative", d.data);
  if (der.bytes !== d.facts.bytes || der.width !== d.facts.width || der.height !== d.facts.height || der.mime !== "image/jpeg") throw new ImageRejected("blob_facts_mismatch");
  await engine.recordDerivative({ assetId, spec: a.spec, derivationKey: derivationKey(orig.sha256, a.spec), blob: der });
  await engine.bindAsset({ assetId, spec: a.spec });
  return { assetId, original: orig, derivative: der };
}
