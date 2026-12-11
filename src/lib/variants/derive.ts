import { sha256, canonicalJson } from "./claims";

/**
 * CP06 §6.4 derivation spec (pure; no image library, no fetch). One original per story, deterministic derivatives keyed by
 * (original hash, spec). Dimensions are conservative internal caps, NOT verified platform limits [U].
 */
export const DERIVATION_VERSION = "derive-1";
export const MAX_ORIGINAL_BYTES = 2_000_000; // D-7 (equals the DB cap in store_image_blob)
export const SPECS = {
  telegram_photo: { platform: "telegram", maxWidth: 1280, maxHeight: 1280, format: "jpeg", quality: 82, maxBytes: 5 * 1024 * 1024 },
  discord_image: { platform: "discord", maxWidth: 1280, maxHeight: 1280, format: "jpeg", quality: 82, maxBytes: 8 * 1024 * 1024 },
  facebook_post: { platform: "facebook", maxWidth: 1200, maxHeight: 1200, format: "jpeg", quality: 82, maxBytes: 8 * 1024 * 1024 },
} as const;
export type SpecKey = keyof typeof SPECS;

export const specKeyFor = (platform: string): SpecKey | null => (Object.keys(SPECS) as SpecKey[]).find((k) => SPECS[k].platform === platform) ?? null;
export const derivationKey = (originalSha256: string, spec: SpecKey): string => sha256(canonicalJson({ v: DERIVATION_VERSION, o: originalSha256, s: spec, p: SPECS[spec] }));
export const originalAcceptable = (bytes: number): boolean => Number.isInteger(bytes) && bytes > 0 && bytes <= MAX_ORIGINAL_BYTES;
