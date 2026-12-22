import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.hoisted(() => vi.fn());
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ rpc }) }));

import { parseAnalyticsFilters, deliveryAnalyticsSchema } from "@/lib/validation/analytics";

import { getAnalyticsRequestDay, getDeliveryAnalytics } from "./queries";

import { CH, HUB, WS, payload } from "./fixtures";

const TODAY = "2026-12-22";

describe("getAnalyticsRequestDay", () => {
  it("uses the Dubai date at the server boundary, including midnight", () => {
    const now = vi.spyOn(Date, "now");
    try {
      now.mockReturnValue(Date.parse("2026-12-22T19:59:59Z"));
      expect(getAnalyticsRequestDay()).toBe("2026-12-22");
      now.mockReturnValue(Date.parse("2026-12-22T20:00:00Z"));
      expect(getAnalyticsRequestDay()).toBe("2026-12-23");
    } finally { now.mockRestore(); }
  });
});

describe("parseAnalyticsFilters", () => {
  it("defaults to the last 7 Dubai days", () => {
    const { filters, invalid } = parseAnalyticsFilters({}, TODAY);
    expect(filters).toEqual({ from: "2026-12-16", to: TODAY, platform: null, channel: null, page: 1 });
    expect(invalid).toBe(false);
  });
  it("accepts 1 and 31 day windows, rejects 0/32 days, reversed, and non-calendar dates (falls back, flags invalid)", () => {
    expect(parseAnalyticsFilters({ from: "2026-12-22", to: "2026-12-22" }, TODAY).invalid).toBe(false);
    expect(parseAnalyticsFilters({ from: "2026-11-22", to: "2026-12-22" }, TODAY).invalid).toBe(false);
    for (const bad of [{ from: "2026-11-21", to: "2026-12-22" }, { from: "2026-12-22", to: "2026-12-21" }, { from: "2026-02-30", to: "2026-03-01" }, { from: "x", to: "2026-12-22" }, { from: "2026-12-22" }, { from: "infinity", to: "2026-12-22" }]) {
      const r = parseAnalyticsFilters(bad, TODAY);
      expect(r.invalid).toBe(true);
      expect(r.filters.to).toBe(TODAY);
    }
  });
  it("validates platform, channel uuid and page bounds", () => {
    expect(parseAnalyticsFilters({ platform: "discord", channel: CH, page: "3" }, TODAY).filters).toMatchObject({ platform: "discord", channel: CH, page: 3 });
    for (const bad of [{ platform: "x" }, { channel: "nope" }, { page: "0" }, { page: "501" }, { page: "1.5" }, { page: "abc" }]) expect(parseAnalyticsFilters(bad, TODAY).invalid).toBe(true);
  });
});

describe("deliveryAnalyticsSchema", () => {
  it("accepts the RPC payload and the viewer-restricted mode", () => {
    expect(deliveryAnalyticsSchema.safeParse(payload()).success).toBe(true);
    expect(deliveryAnalyticsSchema.safeParse(payload({ mode: { semi_authorized: null, unprovable: null, restricted: true } })).success).toBe(true);
  });
  it.each([
    ["wrong schema", { schema: "x" }], ["claims ok coverage", { coverage: { ...payload().coverage, status: "ok" } }], ["claims continuity", { coverage: { ...payload().coverage, continuity: "proven" } }],
    ["negative count", { window: { ...payload().window, cancelled: -1 } }], ["confirmed mismatch", { window: { ...payload().window, confirmed: { total: 9, sent: 2, reconciled_sent: 1 } } }],
    ["mode mismatch", { mode: { semi_authorized: 1, unprovable: 1 } }], ["half-null mode", { mode: { semi_authorized: 1, unprovable: null } }], ["missing state", { snapshot: { as_of: "x", by_state: { held: 1 } } }],
  ])("rejects malformed: %s", (_n, over) => expect(deliveryAnalyticsSchema.safeParse(payload(over)).success).toBe(false));
  it("rejects null / non-object payloads", () => { expect(deliveryAnalyticsSchema.safeParse(null).success).toBe(false); expect(deliveryAnalyticsSchema.safeParse("x").success).toBe(false); });
});

describe("getDeliveryAnalytics", () => {
  const f = { from: "2026-12-16", to: "2026-12-22", platform: null, channel: null, page: 1 };
  beforeEach(() => rpc.mockReset());
  it("makes exactly one RPC call with the validated filters", async () => {
    rpc.mockResolvedValue({ data: payload(), error: null });
    await getDeliveryAnalytics(WS, HUB, f);
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("cp09_delivery_analytics", { p_workspace_id: WS, p_hub_id: HUB, p_from: f.from, p_to: f.to, p_platform: null, p_channel_id: null, p_page: 1 });
  });
  it("throws a generic error on RPC error (no DB message), malformed payload, or echoed scope/window that differs from the request", async () => {
    rpc.mockResolvedValue({ data: null, error: { code: "42501", message: "secret db detail" } });
    await expect(getDeliveryAnalytics(WS, HUB, f)).rejects.toThrow("Could not load analytics");
    rpc.mockResolvedValue({ data: { schema: "bad" }, error: null });
    await expect(getDeliveryAnalytics(WS, HUB, f)).rejects.toThrow("Could not load analytics");
    rpc.mockResolvedValue({ data: payload(), error: null });
    await expect(getDeliveryAnalytics(WS, HUB, { ...f, platform: "discord" })).rejects.toThrow("Could not load analytics");
    await expect(getDeliveryAnalytics(WS, HUB, { ...f, to: "2026-12-21" })).rejects.toThrow("Could not load analytics");
    await expect(getDeliveryAnalytics(WS, "99999999-9999-4999-8999-999999999999", f)).rejects.toThrow("Could not load analytics");
  });
});
