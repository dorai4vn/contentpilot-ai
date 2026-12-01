import { describe, expect, it } from "vitest";

import { exclusiveFates, feedLabel, isStale, liveStatus, measuredCounter, nextEligibleScan, parseAnalytics, parseMonitor, sourceRows, splitRuns, stageStates, STALE_AFTER_MS } from "./monitor-view";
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

describe("FN12 stale scans are never shown as active", () => {
  const old = new Date(NOW - STALE_AFTER_MS - 1000).toISOString();
  it("a stale collect run shows its last stage interrupted and unsettled sources as not recorded, not fetching", () => {
    const stale = monitor([run({ stage: "collect", heartbeat_at: old, feeds: [{ feed_index: 0, state: "ok", duration_ms: 5, accepted_count: 1, feed_key: feedKey(sportsFeeds[0].url), failure_code: null }] })])!;
    expect(isStale(stale.runs[0], stale.server_now)).toBe(true);
    expect(stageStates(stale.runs[0], true)).toMatchObject({ deliver: "done", collect: "interrupted", filter: "skipped" });
    const rows = sourceRows(stale.runs[0], true);
    expect(rows[0].state).toBe("ok");
    expect(rows.slice(1).every((row) => row.state === "not-recorded")).toBe(true);
    // the same run with a fresh heartbeat is genuinely active
    expect(sourceRows(monitor([run({ stage: "collect" })])!.runs[0])[0].state).toBe("fetching");
    expect(stageStates(monitor([run({ stage: "collect" })])!.runs[0]).collect).toBe("active");
  });
});

describe("FN12 retry-aware next scan mirrors begin_sports_scan", () => {
  const at = (iso: string, extra: Record<string, unknown> = {}) => nextEligibleScan("auto", "2026-11-29T08:00:00Z", 6, { now: iso, ...extra });
  it("a failed scan with retries left is eligible 2h-10min after it (earlier than the interval); otherwise the regular time", () => {
    expect(at("2026-11-29T08:30:00Z", { scanStatus: "failed", scanRetries: 1 })).toMatchObject({ kind: "at", at: "2026-11-29T09:50:00.000Z", retry: true });
    expect(at("2026-11-29T08:30:00Z", { scanStatus: "failed", scanRetries: 2 })).toMatchObject({ kind: "at", at: "2026-11-29T13:50:00.000Z", retry: false });
    expect(at("2026-11-29T08:30:00Z", { scanStatus: "claimed", scanRetries: 0 })).toMatchObject({ at: "2026-11-29T13:50:00.000Z", retry: false });
    expect(at("2026-11-29T08:30:00Z", { scanStatus: "done", scanRetries: 0 })).toMatchObject({ retry: false });
  });
  it("with a 2h interval the regular gate wins (not a retry); never a past time; unknown when Off", () => {
    expect(nextEligibleScan("auto", "2026-11-29T08:00:00Z", 2, { scanStatus: "failed", scanRetries: 0, now: "2026-11-29T08:10:00Z" })).toMatchObject({ kind: "at", retry: false });
    expect(at("2026-11-29T10:00:00Z", { scanStatus: "failed", scanRetries: 0 })).toMatchObject({ kind: "next-tick", retry: true });
    expect(nextEligibleScan("off", "2026-11-29T08:00:00Z", 2).kind).toBe("unknown");
  });
});

describe("FN12-D analytics view-model", () => {
  const day = (over: Record<string, unknown> = {}) => ({ day: "2026-11-29", confirmed: 3, attempts: 5, failed: 1, uncertain: 0, sending: 1, scans: 4, scans_finished: 3, outcomes: { completed: 3 }, coverage: "partial", counters: { drafted: { sum: 6, runs: 3 } }, ...over });
  const payload = (days: unknown[], scans: unknown[] = []) => ({ server_now: new Date(NOW).toISOString(), time_zone: "Asia/Dubai", telemetry_since: null, days, scans });
  it("parses real payloads, rejects malformed ones, and keeps unmeasured keys null (never 0)", () => {
    const parsed = parseAnalytics(payload([day()]))!;
    expect(measuredCounter(parsed.days[0], "drafted")).toEqual({ value: 6, runs: 3 });
    expect(measuredCounter(parsed.days[0], "imagesRejected")).toBeNull();
    expect(parseAnalytics({ days: "x" })).toBeNull();
    expect(parseAnalytics(payload([day({ coverage: "invented" })]))).toBeNull();
    expect(parseAnalytics(payload([day({ coverage: "full" })]))).toBeNull(); // full coverage can never be proven
  });
  it("shows exclusive auto fates only when all are measured and sum to the attempts", () => {
    const ok = { autoAttempted: 4, autoDelivered: 1, autoDeliveryFailed: 1, autoImageRejected: 1, autoClaimDenied: 1, autoErrored: 0 };
    expect(exclusiveFates(ok)).toMatchObject({ autoDelivered: 1, autoErrored: 0 });
    expect(exclusiveFates({ ...ok, autoAttempted: 5 })).toBeNull();
    expect(exclusiveFates({ autoAttempted: 2, autoDelivered: 2 })).toBeNull(); // partially measured: not exclusive
    expect(exclusiveFates({ autoPublished: 2, autoPublishFailures: 1 })).toBeNull(); // legacy overlapping counters are never reinterpreted
  });
});
