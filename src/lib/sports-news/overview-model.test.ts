import { describe, expect, it } from "vitest";

import { buildActionItems, buildKpis, dubaiDateOf, dubaiDayStartIso } from "./overview-model";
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

describe("buildActionItems", () => {
  it("lists only real actionable items with workspace-scoped links", () => {
    const items = buildActionItems({ workspaceId: "w1", pending: 2, failed: 1, uncertain: 0 });
    expect(items.map((i) => [i.key, i.href])).toEqual([["pending", "/w/w1/approvals"], ["failed", "/w/w1/automation"]]);
    expect(buildActionItems({ workspaceId: "w1", pending: 0, failed: null, uncertain: null })).toEqual([]);
  });
});
