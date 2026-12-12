import { createHash } from "node:crypto";

import type { EffectiveProfile, FieldValues } from "@/lib/content-profiles/types";
import { canonicalJson } from "./claims";

/**
 * CP06 §3.1/§4.1: frozen, typed view of a CP05 resolved profile used for batching and QC. The CP05 resolver already applies
 * mandatory > ordinary > disabled and system-rule precedence; this module never re-resolves, it only snapshots.
 * Unset language defaults to "vi" (the product language, D-10); any other resolved language is unsupported.
 */
export const PRECEDENCE = ["system_rules", "mandatory_profile_fields", "editorial_profile_fields", "humanizer_guidance"] as const;
export const SUPPORTED_LANGUAGES = ["vi"] as const;

export type Snapshot = {
  platform: EffectiveProfile["platform"];
  language: string; audience: string; tone: FieldValues["tone"] | "neutral"; hook: FieldValues["hook"]; cta: FieldValues["cta"];
  format: FieldValues["format"]; emoji: FieldValues["emoji"]; hashtagsMax: number; targetLength: number | null;
  mandatory: ReadonlySet<string>; hardLimit: number; sensitiveEmojiNone: boolean;
};

export function snapshotProfile(p: EffectiveProfile): Snapshot {
  const val = <K extends keyof FieldValues>(k: K): FieldValues[K] | undefined => {
    const f = p.fields.find((x) => x.field === k);
    return f && (f.status === "value" || f.status === "mandatory") ? (f.value as FieldValues[K]) : undefined;
  };
  return {
    platform: p.platform, language: val("language") ?? "vi", audience: val("audience") ?? "", tone: val("tone") ?? "neutral", hook: val("hook") ?? "none",
    cta: val("cta") ?? "none", format: val("format") ?? "plain", emoji: p.systemConstraints.emoji === "none" ? "none" : val("emoji") ?? "none",
    hashtagsMax: val("hashtags_max") ?? 0, targetLength: val("target_length") ?? null,
    mandatory: new Set(p.fields.filter((f) => f.status === "mandatory").map((f) => f.field)),
    hardLimit: p.technical.hardLimit, sensitiveEmojiNone: p.systemConstraints.emoji === "none",
  };
}

export const isSupportedLanguage = (s: Snapshot): boolean => (SUPPORTED_LANGUAGES as readonly string[]).includes(s.language);
const bucket = (n: number | null) => (n === null ? "unset" : n <= 280 ? "short" : n <= 900 ? "medium" : "long");
const hashOf = (v: unknown) => createHash("sha256").update(canonicalJson(v)).digest("hex");

/** Hard constraints; channels differing in any of them never share a batch (§4.1). */
export const compatKey = (s: Snapshot): string =>
  hashOf({ p: s.platform, l: s.language, f: s.format, e: s.emoji, h: s.hashtagsMax, c: s.cta, hl: s.hardLimit, t: bucket(s.targetLength) });

/** Resolved profile without channel identity. */
export const effectiveHash = (s: Snapshot): string =>
  hashOf({ l: s.language, a: s.audience, t: s.tone, h: s.hook, c: s.cta, f: s.format, e: s.emoji, hm: s.hashtagsMax, tl: bucket(s.targetLength) });

export const lengthBucket = bucket;
