import { z } from "zod";

import { BOUNDS, CTA_MODES, EMOJI_MODES, FORMATS, HOOKS, TONES, type FieldKey } from "@/lib/content-profiles/types";
import { platformSchema } from "@/lib/validation/channels";

/** Mirrors `contentpilot_private.normalize_profile_rules` (the database re-validates everything). */
export const brandKeySchema = z.string().trim().regex(/^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$/, { message: "Brand: chữ thường, số, dấu gạch (tối đa 40 ký tự)." });
export const profileNameSchema = z.string().trim().min(1, { message: "Vui lòng nhập tên." }).max(100, { message: "Tên tối đa 100 ký tự." });
export const scopeSchema = z.enum(["hub", "platform", "brand", "channel"]);

const noCtrl = (s: string) => !/[\u0000-\u001f\u007f]/.test(s);
const termSchema = z.string().trim().min(1).max(BOUNDS.termMax).refine(noCtrl);
const termsSchema = z.array(termSchema).max(BOUNDS.termsMax);

export const FIELD_SCHEMAS = {
  language: z.string().trim().regex(BOUNDS.languagePattern),
  audience: z.string().trim().min(1).max(BOUNDS.audienceMax).refine(noCtrl),
  tone: z.enum(TONES),
  hook: z.enum(HOOKS),
  target_length: z.number().int().min(1).max(BOUNDS.targetLengthMax),
  format: z.enum(FORMATS),
  emoji: z.enum(EMOJI_MODES),
  hashtags_max: z.number().int().min(0).max(BOUNDS.hashtagsMax),
  cta: z.enum(CTA_MODES),
  preferred_terms: termsSchema,
  avoided_terms: termsSchema,
} as const satisfies Record<FieldKey, z.ZodType>;

export const createProfileSchema = z.object({
  scope: scopeSchema, platform: platformSchema.nullable(), brandKey: brandKeySchema.nullable(), channelId: z.string().uuid().nullable(), name: profileNameSchema, usePreset: z.boolean(),
}).superRefine((v, ctx) => {
  const ok = (v.scope === "hub" && !v.platform && !v.brandKey && !v.channelId) || (v.scope === "platform" && !!v.platform && !v.brandKey && !v.channelId)
    || (v.scope === "brand" && !v.platform && !!v.brandKey && !v.channelId) || (v.scope === "channel" && !v.platform && !v.brandKey && !!v.channelId);
  if (!ok) ctx.addIssue({ code: "custom", message: "Phạm vi và đối tượng không khớp." });
});

/** Parses a raw form value for one field; "" means "not set" (null). Returns undefined when invalid. */
export function parseFieldInput(key: FieldKey, raw: string): { ok: true; value: unknown } | { ok: true; value: null } | { ok: false } {
  const text = raw.trim();
  if (text === "") return { ok: true, value: null };
  let candidate: unknown = text;
  if (key === "target_length" || key === "hashtags_max") candidate = /^\d{1,5}$/.test(text) ? Number(text) : NaN;
  if (key === "preferred_terms" || key === "avoided_terms") candidate = text.split(/[\n,]/).map((t) => t.trim()).filter(Boolean);
  const parsed = FIELD_SCHEMAS[key].safeParse(candidate);
  return parsed.success ? { ok: true, value: parsed.data } : { ok: false };
}
