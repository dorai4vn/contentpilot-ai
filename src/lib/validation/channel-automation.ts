import { z } from "zod";

import { uuidSchema } from "@/lib/validation/content";

/** CP08 Phase 7 (#163): fixed page size (<= 100), stable order name,id. */
export const AUTOMATION_PAGE_SIZE = 50;
export const automationPageSchema = z.coerce.number().int().min(1).max(500).catch(1);

/**
 * Server-side list filters (search + platform + lifecycle + configured mode). Bad values fall back to "no filter" (never an error page).
 * `q` drops LIKE/PostgREST metacharacters so it is only ever a literal substring of the channel name.
 */
const optional = <T extends z.ZodType>(s: T) => s.optional().catch(undefined);
export const automationFiltersSchema = z.object({
  q: optional(z.string().transform((v) => v.replace(/[%_\\,()*"']/g, " ").replace(/\s+/g, " ").trim().slice(0, 60)).transform((v) => v || undefined)),
  platform: optional(z.enum(["telegram", "discord", "facebook"])),
  status: optional(z.enum(["active", "archived"])),
  mode: optional(z.enum(["off", "semi", "auto"])),
  // Stored channel health (social_channels.health_status, written by Channel Management health checks); filter only, never a live probe.
  health: optional(z.enum(["unknown", "ok", "degraded", "failing"])),
  // Security-sensitive filters never degrade to "no filter": a malformed value becomes "invalid", which the page query refuses (explicit error, no broadened list).
  group: z.string().optional().catch(undefined).transform((v): string | undefined => (!v ? undefined : uuidSchema.safeParse(v).success ? v : "invalid")).optional(),
  // Parent stop = HUB / group Emergency Stop only (a channel-only stop is not part of it).
  parent: z.string().optional().catch(undefined).transform((v): "blocked" | "not_blocked" | "unknown" | "invalid" | undefined => (!v ? undefined : v === "blocked" || v === "not_blocked" || v === "unknown" ? v : "invalid")).optional(),
});
export type AutomationFilters = z.infer<typeof automationFiltersSchema>;

/** Mirrors the Phase 3 RPC contract (cp08_set_channel_automation); the database re-validates everything. */
const minutes = z.number().int().min(0).max(1440);
export const channelConfigSchema = z.object({
  participates: z.boolean(),
  configured_mode: z.enum(["off", "semi", "auto"]),
  auto_persistent_opt_in: z.boolean(),
  window_start_min: minutes.max(1439).nullable(),
  window_end_min: minutes.min(1).nullable(),
  days_mask: z.number().int().min(0).max(127),
  min_gap_minutes: z.number().int().min(5).max(1440),
  daily_quota: z.number().int().min(0).max(120),
}).superRefine((v, ctx) => {
  const bad = (m: string) => ctx.addIssue({ code: "custom", message: m });
  if (v.configured_mode !== "off" && !v.participates) bad("Cần bật tham gia trước khi chọn Semi/Auto.");
  if (v.auto_persistent_opt_in && !(v.participates && v.configured_mode === "auto")) bad("Auto liên tục chỉ áp dụng khi mode là Auto.");
  if ((v.window_start_min === null) !== (v.window_end_min === null)) bad("Cần nhập đủ giờ bắt đầu và kết thúc.");
  if (v.window_start_min !== null && v.window_end_min !== null && v.window_start_min >= v.window_end_min) bad("Giờ bắt đầu phải trước giờ kết thúc.");
});
export type ChannelConfigInput = z.infer<typeof channelConfigSchema>;

export const saveConfigInputSchema = z.object({
  hubId: uuidSchema,
  channelId: uuidSchema,
  // null = the channel has no configuration row yet (first write); otherwise the version the user saw (optimistic concurrency).
  expectedVersion: z.number().int().min(1).nullable(),
  config: channelConfigSchema,
});

/** Stop control: only the HUB and the channel of the open page (group stops stay read-only here). `expectedVersion` = the stop row version the user saw. */
export const STOP_REASONS = ["owner_stop", "incident", "maintenance", "quota_review", "provider_issue", "other"] as const;
export const stopInputSchema = z.object({
  hubId: uuidSchema,
  scopeKind: z.enum(["hub", "channel"]),
  scopeId: uuidSchema,
  expectedVersion: z.number().int().min(1),
  set: z.boolean(),
  reason: z.enum(STOP_REASONS).optional(),
});

/**
 * Bulk patch: ONLY the touched keys are sent (the RPC has patch semantics: an omitted key keeps each row's own value). Strict allowlist, no empty patch.
 * Dependent fields are made explicit (never an implicit Auto): participates=false => mode off; mode != auto => no persistent opt-in; mode semi/auto => participates.
 */
const bulkPatchBase = z.strictObject({
  participates: z.boolean(), configured_mode: z.enum(["off", "semi", "auto"]), auto_persistent_opt_in: z.boolean(),
  window_start_min: minutes.max(1439).nullable(), window_end_min: minutes.min(1).nullable(),
  days_mask: z.number().int().min(0).max(127), min_gap_minutes: z.number().int().min(5).max(1440), daily_quota: z.number().int().min(0).max(120),
}).partial();
export const bulkPatchSchema = bulkPatchBase.superRefine((p, ctx) => {
  const bad = (m: string) => ctx.addIssue({ code: "custom", message: m });
  if (Object.keys(p).length === 0) bad("Chưa chọn thay đổi nào.");
  if ((p.window_start_min === undefined) !== (p.window_end_min === undefined) || (p.window_start_min === null) !== (p.window_end_min === null)) bad("Cần đặt hoặc xóa cả giờ bắt đầu và kết thúc.");
  if (typeof p.window_start_min === "number" && typeof p.window_end_min === "number" && p.window_start_min >= p.window_end_min) bad("Giờ bắt đầu phải trước giờ kết thúc.");
  if (p.participates === false && p.configured_mode && p.configured_mode !== "off") bad("Không tham gia thì mode phải là Off.");
  if (p.auto_persistent_opt_in && p.configured_mode !== "auto") bad("Auto liên tục chỉ áp dụng khi chọn mode Auto.");
}).transform((p) => {
  const o = { ...p };
  if (o.participates === false) o.configured_mode = "off";
  if (o.configured_mode && o.configured_mode !== "off" && o.participates === undefined) o.participates = true;
  if ((o.configured_mode && o.configured_mode !== "auto") || o.participates === false) o.auto_persistent_opt_in = false;
  return o;
});
export type BulkPatch = z.infer<typeof bulkPatchSchema>;
/** Entering Auto or persistent Auto is an Owner act (OD-1); the action refuses before the RPC, the RPC stays authoritative per row. */
export const patchEntersAuto = (p: BulkPatch) => p.configured_mode === "auto" || p.auto_persistent_opt_in === true;

/** An Auto confirmation is valid only for this exact selection + patch: any change makes the signature differ, so the confirmation silently lapses. */
export const bulkSignature = (selection: readonly string[], patch: Record<string, unknown>) => `${[...selection].sort().join(",")}#${JSON.stringify(patch)}`;

/** Current-page bulk (<= one page of 50), explicit patch of the selected channels only. */
export const bulkInputSchema = z.object({
  hubId: uuidSchema,
  page: z.number().int().min(1).max(500),
  // The same filters as the displayed page: the server re-derives the page (same filters, same name,id order) and refuses ids outside it.
  filters: automationFiltersSchema.default({}),
  // expectedVersion = the configuration version the user saw on that row (null = no row yet).
  items: z.array(z.object({ channelId: uuidSchema, expectedVersion: z.number().int().min(1).nullable() })).min(1).max(AUTOMATION_PAGE_SIZE)
    .refine((a) => new Set(a.map((i) => i.channelId)).size === a.length, "Trùng kênh"),
  patch: bulkPatchSchema,
  autoConfirmed: z.boolean().default(false),
});
