import { describe, expect, it } from "vitest";

import { AUTOMATION_PAGE_SIZE, automationFiltersSchema, automationPageSchema, bulkSignature, channelConfigSchema, saveConfigInputSchema } from "./channel-automation";

const ok = { participates: true, configured_mode: "semi", auto_persistent_opt_in: false, window_start_min: 60, window_end_min: 120, days_mask: 31, min_gap_minutes: 60, daily_quota: 10 };

describe("channel automation validation", () => {
  it("page size is bounded to <= 100 and page falls back to 1", () => {
    expect(AUTOMATION_PAGE_SIZE).toBeLessThanOrEqual(100);
    expect(automationPageSchema.parse("abc")).toBe(1);
    expect(automationPageSchema.parse("3")).toBe(3);
  });
  it("accepts a valid config and rejects out-of-contract values", () => {
    expect(channelConfigSchema.safeParse(ok).success).toBe(true);
    for (const bad of [{ daily_quota: 121 }, { min_gap_minutes: 4 }, { days_mask: 128 }, { configured_mode: "on" }, { window_end_min: null },
      { window_start_min: 120, window_end_min: 60 }, { participates: false }, { auto_persistent_opt_in: true }]) {
      expect(channelConfigSchema.safeParse({ ...ok, ...bad }).success, JSON.stringify(bad)).toBe(false);
    }
  });
  it("filters sanitize the search text and drop invalid enum values instead of failing", () => {
    expect(automationFiltersSchema.parse({ q: "  a%b_c,(d)*\\ ", platform: "bogus", status: "archived", mode: "auto" })).toEqual({ q: "a b c d", platform: undefined, status: "archived", mode: "auto" });
    expect(automationFiltersSchema.parse({ q: "%%" }).q).toBeUndefined();
    expect(automationFiltersSchema.parse({ q: "x".repeat(200) }).q).toHaveLength(60);
    expect(automationFiltersSchema.parse({})).toEqual({});
  });
  it("group and parent filters are strict: valid kept, malformed => 'invalid' (never silently dropped)", () => {
    const g = "11111111-1111-4111-8111-111111111111";
    expect(automationFiltersSchema.parse({ group: g, parent: "not_blocked" })).toMatchObject({ group: g, parent: "not_blocked" });
    expect(automationFiltersSchema.parse({ group: "x", parent: "y" })).toMatchObject({ group: "invalid", parent: "invalid" });
    expect(automationFiltersSchema.parse({ group: "", parent: "" })).toEqual({});
    expect(automationFiltersSchema.parse({ group: ["a"] }).group).toBeUndefined();
  });
  it("save input needs uuids and a null/positive expected version", () => {
    const id = "33333333-3333-4333-8333-333333333333";
    expect(saveConfigInputSchema.safeParse({ hubId: id, channelId: id, expectedVersion: null, config: ok }).success).toBe(true);
    expect(saveConfigInputSchema.safeParse({ hubId: id, channelId: "x", expectedVersion: 0, config: ok }).success).toBe(false);
  });
});

describe("bulkSignature (Auto confirmation binding)", () => {
  const patch = { configured_mode: "auto" };
  it("is order-independent for the same selection + patch", () => expect(bulkSignature(["b|1", "a|2"], patch)).toBe(bulkSignature(["a|2", "b|1"], patch)));
  it("changes when a target, its displayed version, or the patch changes (confirmation lapses)", () => {
    const base = bulkSignature(["a|2"], patch);
    expect(bulkSignature(["a|2", "b|1"], patch)).not.toBe(base);
    expect(bulkSignature(["a|3"], patch)).not.toBe(base);
    expect(bulkSignature(["a|2"], { ...patch, auto_persistent_opt_in: true })).not.toBe(base);
    expect(bulkSignature([], {})).not.toBe(""); // an empty stored confirmation never matches
  });
});
