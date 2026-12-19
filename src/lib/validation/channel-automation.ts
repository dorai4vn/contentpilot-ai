import { z } from "zod";

import { uuidSchema } from "@/lib/validation/content";

/** CP08 Phase 7 (#163): fixed page size (<= 100), stable order name,id. */
export const AUTOMATION_PAGE_SIZE = 50;
export const automationPageSchema = z.coerce.number().int().min(1).max(500).catch(1);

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
