// Test-only fixture of a valid cp09_delivery_analytics payload (imported by unit tests only).
import { DELIVERY_STATES } from "@/lib/validation/analytics";

export const HUB = "33333333-3333-4333-8333-333333333333";
export const WS = "22222222-2222-4222-8222-222222222222";
export const CH = "44444444-4444-4444-8444-444444444444";

export const payload = (over: Record<string, unknown> = {}) => ({
  schema: "cp09.delivery.v1", source: "cp07_queue", timezone: "Asia/Dubai", from: "2026-12-16", to: "2026-12-22", basis: "observed_rows",
  coverage: { status: "unverified", observed_from: "2026-12-01T00:00:00Z", observed_to: "2026-12-21T00:00:00Z", continuity: "unproven", real_runtime: "unknown", scope: { hub_id: HUB, platform: null, channel_id: null } },
  snapshot: { as_of: "2026-12-22T10:00:00Z", by_state: Object.fromEntries(DELIVERY_STATES.map((s) => [s, 0])) },
  window: { confirmed: { total: 3, sent: 2, reconciled_sent: 1 }, cancelled: 0, attempts: { total: 5, retries: 1, deliveries_attempted: 3, by_outcome: { sent: 3 } }, dead_letters: { total: 0, by_reason: {} } },
  mode: { semi_authorized: 1, unprovable: 2 },
  by_platform: [{ platform: "telegram", confirmed: 3, attempts: 5 }],
  by_brand: { basis: "snapshot_at_delivery", has_more: false, rows: [{ brand_key: null, confirmed: 3, attempts: 5 }] },
  by_channel: { page: 1, has_more: false, rows: [{ channel_id: CH, name: "A", platform: "telegram", sent: 2, reconciled_sent: 1, attempts: 5 }] },
  unavailable: { success_rate: "no_proven_cohort", monetary_cost: "no_price_source", image_ai_calls: "not_instrumented", delivery_mode: "no_per_delivery_provenance" },
  ...over,
});
