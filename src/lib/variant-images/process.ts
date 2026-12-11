import "server-only";
import { createHash } from "node:crypto";
import sharp, { type Metadata } from "sharp";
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
export const sha256Hex = (d: Uint8Array) => createHash("sha256").update(d).digest("hex");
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

export async function deriveJpeg(original: Uint8Array, spec: SpecKey, avoidSha256?: string): Promise<{ data: Buffer; facts: ImageFacts; quality: number }> {
  const s = SPECS[spec], cap = Math.min(s.maxBytes, MAX_DERIVATIVE_BYTES);
  for (const quality of QUALITY_LADDER) {
    const { data, info } = await sharp(Buffer.from(original), { limitInputPixels: MAX_PIXELS, failOn: "error" })
      .rotate().resize(s.maxWidth, s.maxHeight, { fit: "inside", withoutEnlargement: true }).toColourspace("srgb")
      .jpeg({ quality, mozjpeg: false, chromaSubsampling: "4:2:0", progressive: false }).toBuffer({ resolveWithObject: true });
    // a derivative whose bytes equal the original would collide with the original blob (same hash, other kind): take the next ladder step
    if (data.byteLength <= cap && sha256Hex(data) !== avoidSha256) return { data, facts: { mime: "image/jpeg", width: info.width, height: info.height, bytes: data.byteLength }, quality };
  }
  throw new ImageRejected("derivative_too_large");
}

/**
 * Trusted engine RPC adapter, scoped by the adapter's creator to ONE (workspace, HUB, story): the worker passes a thin wrapper over the engine-role
 * atomic RPCs store_and_record_story_image / store_and_record_image_derivative / bind_variant_asset (tests pass a double). Bytes and their row commit
 * in one DB transaction, so a predictable conflict leaves no orphan blob. The DB re-derives hash/MIME/size/dimensions; we recompute SHA-256 here and
 * require the DB's answer to match ours (never trusted blindly).
 */
export type StoredBlob = { sha256: string; mime: string; width: number; height: number; bytes: number; blob_ref: string };
export type Provenance = {
  sourceKind: "rss" | "article" | "search"; sourceUrl: string; retrievedAt: string /* ISO */; policyVersion: string;
  /** What was actually checked (never the provider's self-claim); required non-empty by the DB for stage "search". */
  rights: Record<string, unknown>; relevance: Record<string, unknown>;
};
export type ImageEngine = {
  storeAndRecordOriginal(a: { data: Uint8Array; prov: Provenance }): Promise<StoredBlob & { asset_id: string }>;
  storeAndRecordDerivative(a: { assetId: string; spec: SpecKey; derivationKey: string; data: Uint8Array }): Promise<StoredBlob & { derivative_id: string }>;
  bindAsset(a: { variantId: string; revision: number; assetId: string; spec: SpecKey }): Promise<void>;
};
export type PersistedOriginal = { assetId: string; sha256: string; data: Uint8Array; facts: ImageFacts };

function checkStored(b: StoredBlob, sha256: string, f: ImageFacts) {
  if (b.sha256 !== sha256 || b.blob_ref !== `pg:${sha256}` || b.bytes !== f.bytes || b.mime !== f.mime || b.width !== f.width || b.height !== f.height) throw new ImageRejected("blob_facts_mismatch");
}

/** ONCE per story: validate (full decode) the ORIGINAL bytes, then store + record atomically. Re-running with the same bytes returns the same asset (idempotent). */
export async function persistOriginal(engine: ImageEngine, a: { data: Uint8Array; prov: Provenance }): Promise<PersistedOriginal> {
  const facts = await validateOriginal(a.data), sha256 = sha256Hex(a.data);
  const r = await engine.storeAndRecordOriginal(a);
  checkStored(r, sha256, facts);
  return { assetId: r.asset_id, sha256, data: a.data, facts };
}

/** Per (story, spec), shared by every channel of that platform: derive in memory, store + record atomically, bind the exact variant revision. */
export async function persistDerivative(engine: ImageEngine, o: PersistedOriginal, spec: SpecKey) {
  const d = await deriveJpeg(o.data, spec, o.sha256), sha256 = sha256Hex(d.data);
  const r = await engine.storeAndRecordDerivative({ assetId: o.assetId, spec, derivationKey: derivationKey(o.sha256, spec), data: d.data });
  checkStored(r, sha256, d.facts);
  return { derivativeId: r.derivative_id, sha256 };
}
export const bindVariantRevision = (engine: ImageEngine, o: Pick<PersistedOriginal, "assetId">, spec: SpecKey, variantId: string, revision: number) =>
  engine.bindAsset({ variantId, revision, assetId: o.assetId, spec });

/** RPC transport -> ImageEngine (bytea as PostgREST `\\x<hex>`). `rpc` must run as the engine role; no service-role. */
export function createRpcImageEngine(rpc: (fn: string, args: Record<string, unknown>) => Promise<unknown>, scope: { workspaceId: string; hubId: string; storyId: string }): ImageEngine {
  const hex = (d: Uint8Array) => `\\x${Buffer.from(d).toString("hex")}`;
  const base = { p_workspace_id: scope.workspaceId, p_hub_id: scope.hubId, p_story_id: scope.storyId };
  return {
    storeAndRecordOriginal: async ({ data, prov }) => (await rpc("store_and_record_story_image", { ...base, p_source_kind: prov.sourceKind, p_source_url: prov.sourceUrl, p_retrieved_at: prov.retrievedAt,
      p_rights_evidence: prov.rights, p_relevance_evidence: prov.relevance, p_data: hex(data), p_policy_version: prov.policyVersion })) as StoredBlob & { asset_id: string },
    storeAndRecordDerivative: async ({ assetId, spec, derivationKey: k, data }) => (await rpc("store_and_record_image_derivative", { ...base, p_asset_id: assetId, p_spec_key: spec, p_derivation_key: k, p_data: hex(data) })) as StoredBlob & { derivative_id: string },
    bindAsset: async ({ variantId, revision, assetId, spec }) => { await rpc("bind_variant_asset", { p_workspace_id: scope.workspaceId, p_hub_id: scope.hubId, p_variant_id: variantId, p_revision: revision, p_asset_id: assetId, p_spec_key: spec }); },
  };
}
