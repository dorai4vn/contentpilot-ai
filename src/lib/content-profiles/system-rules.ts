import { createHash } from "node:crypto";

import type { Platform } from "./types";

/**
 * SYSTEM-enforced constraints (CP05). Defined in code, versioned, hashed, immutable at runtime. They are NOT editorial rules:
 * no Owner/Admin toggle, no profile scope and no stored revision can disable or weaken them. Editorial toggles
 * (individual / "all editorial rules") never touch this list.
 *
 * `verification`:
 *  - "verified"   : a technical limit read from the official source on `verifiedAt` (a source can change; re-verify on version bump).
 *  - "adapter"    : a limit enforced by OUR current adapter (src/lib/publishing/adapters/social.ts), not claimed as a platform limit.
 *  - "internal"   : a safety/integrity rule of this product (existing protections, enforced elsewhere; listed so the contract is explicit).
 *  - "unverified" : [U] platform policy NOT verified. Flagged, never presented as compliance; no certainty is invented.
 */
export type SystemRuleCategory = "technical_api" | "platform_compliance" | "security" | "delivery_safety" | "facts_integrity" | "image_gate" | "protection";
export type SystemRule = {
  id: string;
  category: SystemRuleCategory;
  /** null = every platform */
  platform: Platform | null;
  verification: "verified" | "adapter" | "internal" | "unverified";
  source: string | null;
  verifiedAt: string | null;
  summary: string;
};

export const POLICY_VERSION = "cp05-2026-12-08";

export const SYSTEM_RULES: readonly SystemRule[] = [
  { id: "telegram_text_4096", category: "technical_api", platform: "telegram", verification: "verified", source: "https://core.telegram.org/bots/api#sendmessage", verifiedAt: "2026-12-08",
    summary: "sendMessage text: 1-4096 characters after entities parsing." },
  { id: "telegram_caption_1024", category: "technical_api", platform: "telegram", verification: "verified", source: "https://core.telegram.org/bots/api#sendphoto", verifiedAt: "2026-12-08",
    summary: "sendPhoto caption: 0-1024 characters after entities parsing." },
  { id: "discord_content_2000", category: "technical_api", platform: "discord", verification: "verified", source: "https://docs.discord.com/developers/resources/message", verifiedAt: "2026-12-08",
    summary: "Create Message content: up to 2000 characters (counting method not stated [U])." },
  { id: "discord_no_mass_mention", category: "delivery_safety", platform: "discord", verification: "verified", source: "https://docs.discord.com/developers/resources/message", verifiedAt: "2026-12-08",
    summary: "allowed_mentions.parse is sent empty by the adapter, so @everyone/@here/role/user mentions never ping." },
  { id: "facebook_length_unverified", category: "technical_api", platform: "facebook", verification: "unverified", source: "https://developers.facebook.com/docs/pages-api/posts", verifiedAt: "2026-12-08",
    summary: "[U] Meta docs read do not state a message length limit; the adapter cap (60000) is an internal ceiling, not a platform claim." },
  { id: "facebook_permissions_unverified", category: "platform_compliance", platform: "facebook", verification: "unverified", source: "https://developers.facebook.com/docs/pages-api/posts", verifiedAt: "2026-12-08",
    summary: "[U] Page publishing needs a Page token and pages_manage_posts; whether App Review/Advanced Access is required is not stated. Profile configuration is not a publish capability." },
  { id: "platform_content_policies_unverified", category: "platform_compliance", platform: null, verification: "unverified", source: null, verifiedAt: null,
    summary: "[U] Telegram, Discord and Meta content/community policies and rate limits were NOT read in this milestone. No compliance is guaranteed." },
  { id: "sensitive_topic_no_emoji", category: "facts_integrity", platform: null, verification: "internal", source: null, verifiedAt: null,
    summary: "Sensitive topics (e.g. bereavement) never get emoji, whatever the profile says." },
  { id: "facts_integrity_gate", category: "facts_integrity", platform: null, verification: "internal", source: null, verifiedAt: null,
    summary: "Profiles never alter facts; existing FN11/FN12 facts and QC gates remain authoritative." },
  { id: "image_gate", category: "image_gate", platform: null, verification: "internal", source: null, verifiedAt: null,
    summary: "Existing image evidence/provenance gates are unaffected by profiles." },
  { id: "security_rls_acl", category: "security", platform: null, verification: "internal", source: null, verifiedAt: null,
    summary: "Auth, RLS and the CP04.1 HUB ACL apply to every read/write of profiles." },
  { id: "delivery_protections", category: "protection", platform: null, verification: "internal", source: null, verifiedAt: null,
    summary: "Emergency Stop, dedup, exact-version Human Approval and time-bounded Auto Publish are separate and unaffected." },
];

/** Hard technical limits (UTF-16 code units as measured by the CURRENT adapters; the platform counts "characters after entities parsing" — metrics can differ). */
export function technicalLimit(platform: Platform, hasImage: boolean): { hardLimit: number; limitKind: "text" | "caption" | "unverified_adapter_cap"; ruleId: string } {
  if (platform === "telegram") return hasImage ? { hardLimit: 1024, limitKind: "caption", ruleId: "telegram_caption_1024" } : { hardLimit: 4096, limitKind: "text", ruleId: "telegram_text_4096" };
  if (platform === "discord") return { hardLimit: 2000, limitKind: "text", ruleId: "discord_content_2000" };
  return { hardLimit: 60_000, limitKind: "unverified_adapter_cap", ruleId: "facebook_length_unverified" };
}

export const systemRulesFor = (platform: Platform): SystemRule[] => SYSTEM_RULES.filter((r) => r.platform === null || r.platform === platform);

function canonical(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value && typeof value === "object") {
    return `{${Object.keys(value).sort().map((k) => `${JSON.stringify(k)}:${canonical((value as Record<string, unknown>)[k])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

/** sha256 of the canonical rule catalogue; registered in `content_policy_versions` by a migration (a change needs a new version + migration). */
export const policyHash = (): string => createHash("sha256").update(canonical({ version: POLICY_VERSION, rules: SYSTEM_RULES })).digest("hex");
