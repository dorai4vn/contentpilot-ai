import { describe, expect, it } from "vitest";

import { feedLabel, liveStatus, nextEligibleScan, parseMonitor, sourceRows, splitRuns, stageStates, STALE_AFTER_MS } from "./monitor-view";
import { feedKey, sportsFeeds } from "./sources";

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
    expect(liveStatus(null, "semi").status).toBe("error"); // read failure is not "no data"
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
    expect(nextEligibleScan("semi", "2026-11-29T08:00:00Z", 4)).toMatchObject({ kind: "at", at: "2026-11-29T11:50:00.000Z" });
  });
});

describe("FN12 feed labels", () => {
  it("come from the real configured sources only", () => {
    expect(feedLabel(0)).toBe(`${sportsFeeds[0].name} · ${sportsFeeds[0].section}`);
    expect(feedLabel(99)).toBe("Nguồn 100");
  });
});

describe("FN12 retry-aware next eligible scan (mirrors begin_sports_scan)", () => {
  it("a failed scan with retries left is eligible at last+2h-10min even with a longer interval", () => {
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 6, { scanStatus: "failed", scanRetries: 0 })).toEqual({ kind: "at", at: "2026-11-29T09:50:00.000Z", retry: true });
  });
  it("no retry after 2 retries, for a done/claimed scan, or when the interval is already 2h", () => {
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 6, { scanStatus: "failed", scanRetries: 2 }).retry).toBe(false);
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 6, { scanStatus: "done", scanRetries: 0 }).at).toBe("2026-11-29T13:50:00.000Z");
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 2, { scanStatus: "failed", scanRetries: 0 }).retry).toBe(false);
  });
  it("never shows a past time: eligible on the next tick", () => {
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 2, { now: "2026-11-29T12:00:00Z" })).toMatchObject({ kind: "next-tick" });
  });
});

describe("FN12 stage evidence (not run.stage === done)", () => {
  const done = (over: Record<string, unknown>) => parseMonitor({ server_now: new Date(NOW).toISOString(), confirmed_today: 0, attempts_today: 0, scan_status: "done", scan_retries: 0, runs: [run({ finished_at: new Date(NOW).toISOString(), outcome: "completed", stage: "done", ...over })] })!.runs[0];
  it("early no-articles exit leaves assess/draft/publish skipped", () => {
    const states = stageStates(done({ counters: { claimed: 0, feedsTotal: 11, today: 0 }, events: [{ at: new Date(NOW).toISOString(), stage: "filter", code: "no_articles_today", data: {} }] }));
    expect(states).toMatchObject({ deliver: "done", collect: "done", filter: "done", assess: "skipped", draft: "skipped", publish: "skipped" });
  });
  it("Semi never executes auto publish", () => {
    const states = stageStates(done({ configured_mode: "semi", counters: { claimed: 0, feedsTotal: 11, today: 5, assessed: 3, drafted: 2 } }));
    expect(states).toMatchObject({ draft: "done", publish: "skipped" });
  });
  it("a failed run marks the last recorded stage interrupted; running runs mark the active stage", () => {
    const failed = parseMonitor({ server_now: new Date(NOW).toISOString(), confirmed_today: 0, attempts_today: 0, scan_status: "failed", scan_retries: 0, runs: [run({ finished_at: new Date(NOW).toISOString(), outcome: "failed", stage: "assess" })] })!.runs[0];
    expect(stageStates(failed)).toMatchObject({ collect: "done", assess: "interrupted", draft: "skipped" });
    expect(stageStates(monitor([run({ stage: "filter" })])!.runs[0])).toMatchObject({ collect: "done", filter: "active", assess: "pending" });
  });
});

describe("FN12 per-source rows", () => {
  it("shows fetching only while collect is active, matches by stable key, flags retired sources", () => {
    const rows = sourceRows(monitor([run({ stage: "collect", feeds: [
      { feed_index: 0, state: "ok", duration_ms: 300, accepted_count: 4, feed_key: feedKey(sportsFeeds[1].url), failure_code: null },
      { feed_index: 1, state: "failed", duration_ms: 8000, accepted_count: null, feed_key: feedKey(sportsFeeds[2].url), failure_code: "timeout" },
      { feed_index: 2, state: "ok", duration_ms: 1, accepted_count: 0, feed_key: "deadbeef", failure_code: null },
    ] })])!.runs[0]);
    expect(rows).toHaveLength(sportsFeeds.length + 1);
    expect(rows[1]).toMatchObject({ state: "ok", accepted: 4 });
    expect(rows[2]).toMatchObject({ state: "failed", failure: "timeout" });
    expect(rows[0].state).toBe("fetching");
    expect(rows.at(-1)?.state).toBe("retired");
    const finished = sourceRows(monitor([run({ stage: "done", finished_at: new Date(NOW).toISOString(), outcome: "completed" })])!.runs[0]);
    expect(finished.every((row) => row.state === "not-recorded")).toBe(true);
  });
  it("splits the current scan from delivery-only ticks", () => {
    const parts = splitRuns(monitor([run({ id: "t", kind: "delivery_only" }), run({ id: "s" })]));
    expect(parts.scan?.id).toBe("s"); expect(parts.delivery?.id).toBe("t");
  });
});
