import { z } from "zod";

import { uuidSchema } from "@/lib/validation/content";

/** CP09 (#183): URL filters + runtime schema of the cp09_delivery_analytics payload. Bad filters never reach the database. */
export const ANALYTICS_MAX_DAYS = 31;
export const ANALYTICS_DEFAULT_DAYS = 7;
export const ANALYTICS_MAX_PAGE = 500;

const DAY = 86_400_000;
const dateString = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((s) => !Number.isNaN(Date.parse(`${s}T00:00:00Z`)) && new Date(`${s}T00:00:00Z`).toISOString().startsWith(s), "invalid calendar date");
export const addDays = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) + n * DAY).toISOString().slice(0, 10);

export const PLATFORM_VALUES = ["telegram", "discord", "facebook"] as const;
export type AnalyticsFilters = { from: string; to: string; platform: (typeof PLATFORM_VALUES)[number] | null; channel: string | null; page: number };

/** `today` is the Dubai calendar day. Invalid input => defaults (last 7 days) and `invalid: true` so the page can say so. */
export function parseAnalyticsFilters(raw: { from?: string; to?: string; platform?: string; channel?: string; page?: string }, today: string): { filters: AnalyticsFilters; invalid: boolean } {
  let invalid = false;
  const from = dateString.safeParse(raw.from), to = dateString.safeParse(raw.to);
  let range = { from: addDays(today, 1 - ANALYTICS_DEFAULT_DAYS), to: today };
  if (raw.from !== undefined || raw.to !== undefined) {
    if (from.success && to.success && to.data >= from.data && Date.parse(`${to.data}T00:00:00Z`) - Date.parse(`${from.data}T00:00:00Z`) <= (ANALYTICS_MAX_DAYS - 1) * DAY) range = { from: from.data, to: to.data };
    else invalid = true;
  }
  const platform = raw.platform ? PLATFORM_VALUES.find((p) => p === raw.platform) ?? null : null;
  if (raw.platform && !platform) invalid = true;
  const channel = raw.channel ? (uuidSchema.safeParse(raw.channel).success ? raw.channel : null) : null;
  if (raw.channel && !channel) invalid = true;
  const pageNum = raw.page === undefined ? 1 : Number(raw.page);
  const page = Number.isInteger(pageNum) && pageNum >= 1 && pageNum <= ANALYTICS_MAX_PAGE ? pageNum : 1;
  if (raw.page !== undefined && page !== pageNum) invalid = true;
  return { filters: { ...range, platform, channel, page }, invalid };
}

export const DELIVERY_STATES = ["held", "queued", "leased", "sending", "sent", "outcome_unknown", "reconciled_sent", "needs_manual", "dead", "cancelled"] as const;
const count = z.number().int().nonnegative();
const countOrNull = count.nullable();
const platformEnum = z.enum(PLATFORM_VALUES);
const countMap = z.record(z.string(), count);

export const deliveryAnalyticsSchema = z.object({
  schema: z.literal("cp09.delivery.v1"),
  source: z.literal("cp07_queue"),
  timezone: z.literal("Asia/Dubai"),
  from: dateString,
  to: dateString,
  basis: z.literal("observed_rows"),
  coverage: z.object({
    status: z.enum(["no_data", "partial", "unverified"]),
    observed_from: z.string().nullable(),
    observed_to: z.string().nullable(),
    continuity: z.literal("unproven"),
    real_runtime: z.literal("unknown"),
    scope: z.object({ hub_id: uuidSchema, platform: platformEnum.nullable(), channel_id: uuidSchema.nullable() }),
  }),
  snapshot: z.object({ as_of: z.string(), by_state: z.object(Object.fromEntries(DELIVERY_STATES.map((s) => [s, count])) as Record<(typeof DELIVERY_STATES)[number], typeof count>) }),
  window: z.object({
    confirmed: z.object({ total: count, sent: count, reconciled_sent: count }),
    cancelled: count,
    attempts: z.object({ total: count, retries: count, deliveries_attempted: count, by_outcome: countMap }),
    dead_letters: z.object({ total: count, by_reason: countMap }),
  }),
  mode: z.object({ semi_authorized: countOrNull, unprovable: countOrNull, restricted: z.boolean().optional() }),
  by_platform: z.array(z.object({ platform: platformEnum, confirmed: count, attempts: count })).max(3),
  by_brand: z.object({ basis: z.literal("snapshot_at_delivery"), has_more: z.boolean(), rows: z.array(z.object({ brand_key: z.string().nullable(), confirmed: count, attempts: count })).max(50) }),
  by_channel: z.object({ page: z.number().int().min(1).max(ANALYTICS_MAX_PAGE), has_more: z.boolean(),
    rows: z.array(z.object({ channel_id: uuidSchema, name: z.string(), platform: platformEnum, sent: count, reconciled_sent: count, attempts: count })).max(50) }),
  unavailable: z.record(z.string(), z.string()),
}).refine((p) => p.window.confirmed.sent + p.window.confirmed.reconciled_sent === p.window.confirmed.total, "confirmed mismatch")
  .refine((p) => (p.mode.semi_authorized === null) === (p.mode.unprovable === null), "mode mismatch")
  .refine((p) => p.mode.semi_authorized === null || p.mode.semi_authorized + (p.mode.unprovable ?? 0) === p.window.confirmed.total, "mode total mismatch");
export type DeliveryAnalytics = z.infer<typeof deliveryAnalyticsSchema>;
