import { describe, expect, it } from "vitest";

import { buildActionPanel, buildKpis, dubaiDateOf, dubaiDayStartIso, parseMode } from "./overview-model";
import type { Analytics, Monitor } from "./monitor-view";

const monitor = { server_now: "2026-12-01T10:00:00Z", confirmed_today: 3, attempts_today: 4, scan_status: null, scan_retries: null, runs: [] } as Monitor;
const day = (d: string, failed: number) => ({ day: d, confirmed: 3, attempts: 4, failed, uncertain: 0, sending: 0, scans: 0, scans_finished: 0, outcomes: {}, coverage: "none" as const, counters: {} });
const analytics = { server_now: "2026-12-01T10:00:00Z", time_zone: "Asia/Dubai", telemetry_since: null, days: [day("2026-11-30", 9), day("2026-12-01", 2)], scans: [] } as Analytics;

describe("dubaiDayStartIso", () => {
  it("returns the Dubai midnight (UTC+4) of the current Dubai day", () => {
    expect(dubaiDayStartIso(Date.parse("2026-12-01T10:00:00Z"))).toBe("2026-11-30T20:00:00.000Z");
    expect(dubaiDayStartIso(Date.parse("2026-12-01T21:00:00Z"))).toBe("2026-12-01T20:00:00.000Z");
  });
  it("dubaiDateOf rolls the date at 20:00Z", () => {
    expect(dubaiDateOf("2026-12-01T19:59:00Z")).toBe("2026-12-01");
    expect(dubaiDateOf("2026-12-01T20:00:00Z")).toBe("2026-12-02");
  });
});

describe("buildKpis", () => {
  it("uses measured values and the Dubai-today analytics day", () => {
    const kpis = buildKpis({ collectedToday: 7, pending: 2, monitor, analytics, fn12Configured: true });
    expect([kpis.collected.value, kpis.pending.value, kpis.published.value, kpis.failed.value]).toEqual([7, 2, 3, 2]);
  });
  it("keeps zero as 0 but unknown as null", () => {
    const kpis = buildKpis({ collectedToday: 0, pending: 0, monitor: { ...monitor, confirmed_today: 0 }, analytics: { ...analytics, days: [day("2026-12-01", 0)] }, fn12Configured: true });
    expect([kpis.collected.value, kpis.pending.value, kpis.published.value, kpis.failed.value]).toEqual([0, 0, 0, 0]);
    const unknown = buildKpis({ collectedToday: null, pending: null, monitor: null, analytics: null, fn12Configured: true });
    expect([unknown.collected.value, unknown.pending.value, unknown.published.value, unknown.failed.value]).toEqual([null, null, null, null]);
  });
  it("is unknown (not 0) when FN12 is not configured or today is missing from analytics", () => {
    expect(buildKpis({ collectedToday: 1, pending: 1, monitor, analytics, fn12Configured: false }).published.value).toBeNull();
    expect(buildKpis({ collectedToday: 1, pending: 1, monitor, analytics: { ...analytics, days: [day("2026-11-30", 9)] }, fn12Configured: true }).failed.value).toBeNull();
  });
});

describe("buildActionPanel (QC02 partial data)", () => {
  const panel = (pending: number | null, failed: number | null, uncertain: number | null, autoApplicable = true) =>
    buildActionPanel({ workspaceId: "w1", pending, failed, uncertain, autoApplicable });
  it("lists only real actionable items with workspace-scoped links", () => {
    const result = panel(2, 1, 0);
    expect(result.items.map((i) => [i.key, i.href])).toEqual([["pending", "/w/w1/approvals"], ["failed", "/w/w1/automation"]]);
    expect(result.state).toBe("actionable");
  });
  it("is clear only when every relevant source is known and zero", () => {
    expect(panel(0, 0, 0).state).toBe("clear");
    expect(panel(0, null, null, false).state).toBe("clear"); // Auto not configured: failed/uncertain are not relevant
  });
  it("never claims clear when any source is unknown (all combinations)", () => {
    for (const pending of [0, null]) for (const failed of [0, null]) for (const uncertain of [0, null]) {
      const result = panel(pending, failed, uncertain);
      const anyUnknown = pending === null || failed === null || uncertain === null;
      expect(result.state === "clear").toBe(!anyUnknown);
      expect(result.unknown.length).toBe([pending, failed, uncertain].filter((v) => v === null).length);
    }
    expect(panel(null, null, null).state).toBe("unknown");
    expect(panel(0, null, 0).state).toBe("partial");
  });
  it("keeps known actionable items and flags partial data", () => {
    const result = panel(3, null, null);
    expect(result.items.map((i) => i.key)).toEqual(["pending"]);
    expect(result.state).toBe("partial");
    expect(result.unknown).toEqual(["failed", "uncertain"]);
    expect(panel(null, 2, 0).state).toBe("partial");
    expect(panel(null, 0, 0, false).state).toBe("unknown");
  });
});

describe("parseMode (QC01)", () => {
  it("accepts only the three real modes; anything else is unknown, never off", () => {
    expect(["off", "semi", "auto"].map(parseMode)).toEqual(["off", "semi", "auto"]);
    for (const bad of [undefined, null, "", "AUTO", "paused", 0, {}]) expect(parseMode(bad)).toBeNull();
  });
});
