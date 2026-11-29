import { describe, expect, it } from "vitest";

import { feedLabel, liveStatus, nextEligibleScan, parseMonitor, STALE_AFTER_MS } from "./monitor-view";
import { sportsFeeds } from "./sources";

const NOW = Date.parse("2026-11-29T10:00:00Z");
const run = (over: Record<string, unknown> = {}) => ({
  id: "r1", kind: "scan", configured_mode: "auto", scan_seq: 3, is_retry: false, stage: "collect",
  started_at: new Date(NOW - 60_000).toISOString(), heartbeat_at: new Date(NOW - 10_000).toISOString(),
  finished_at: null, outcome: null, reason: null, counters: {}, feeds: [], events: [], ...over,
});
const monitor = (runs: unknown[]) => parseMonitor({ server_now: new Date(NOW).toISOString(), confirmed_today: 2, attempts_today: 3, scan_status: "done", scan_retries: 0, runs });

describe("FN12 live status", () => {
  it("is no-data without runs, and Off when configured Off (independent of actual runs)", () => {
    expect(liveStatus(monitor([]), "auto").status).toBe("no-data");
    expect(liveStatus(null, "semi").status).toBe("no-data");
    expect(liveStatus(monitor([run()]), "off").status).toBe("off");
  });
  it("distinguishes running from a stale heartbeat using the server clock", () => {
    expect(liveStatus(monitor([run()]), "auto").status).toBe("running");
    const old = new Date(NOW - STALE_AFTER_MS - 1000).toISOString();
    expect(liveStatus(monitor([run({ heartbeat_at: old })]), "auto").status).toBe("stale");
  });
  it("reports the recorded terminal outcome", () => {
    for (const outcome of ["completed", "partial", "failed", "stopped"] as const) {
      expect(liveStatus(monitor([run({ finished_at: new Date(NOW).toISOString(), outcome })]), "auto").status).toBe(outcome);
    }
  });
  it("rejects malformed monitor data instead of guessing", () => {
    expect(parseMonitor({ runs: [{}] })).toBeNull();
    expect(parseMonitor([{ starts_at: "x" }])).toBeNull();
  });
});

describe("FN12 next eligible scan", () => {
  it("never invents a time when Off, follows the gate (interval minus 10 min jitter) otherwise", () => {
    expect(nextEligibleScan("off", "2026-11-29T08:00:00Z", 2).kind).toBe("unknown");
    expect(nextEligibleScan("auto", null, 2).kind).toBe("next-tick");
    expect(nextEligibleScan("semi", "2026-11-29T08:00:00Z", 4)).toEqual({ kind: "at", at: "2026-11-29T11:50:00.000Z" });
  });
});

describe("FN12 feed labels", () => {
  it("come from the real configured sources only", () => {
    expect(feedLabel(0)).toBe(`${sportsFeeds[0].name} · ${sportsFeeds[0].section}`);
    expect(feedLabel(99)).toBe("Nguồn 100");
  });
});
