import { z } from "zod";

import { feedKey, sportsFeeds, type SportsFeedSource } from "./sources";

/** Pure view-model for the FN12 Automation Live Monitor. Reads only what the database really recorded. */
const counters = z.record(z.string(), z.number());
const run = z.object({
  id: z.string(),
  kind: z.enum(["scan", "tick_delivery", "delivery_only"]),
  configured_mode: z.enum(["off", "semi", "auto"]),
  scan_seq: z.number().nullable(),
  is_retry: z.boolean(),
  stage: z.string(),
  started_at: z.string(),
  heartbeat_at: z.string(),
  finished_at: z.string().nullable(),
  outcome: z.enum(["completed", "partial", "failed", "stopped"]).nullable(),
  reason: z.string().nullable(),
  counters,
  feeds: z.array(z.object({ feed_index: z.number(), state: z.enum(["ok", "failed"]), duration_ms: z.number(), accepted_count: z.number().nullable(), feed_key: z.string().nullable().default(null), failure_code: z.string().nullable().default(null) })),
  events: z.array(z.object({ at: z.string(), stage: z.string(), code: z.string(), data: counters })),
});
const monitor = z.object({
  server_now: z.string(),
  confirmed_today: z.number(),
  attempts_today: z.number(),
  scan_status: z.string().nullable(),
  scan_retries: z.number().nullable(),
  runs: z.array(run),
});
export type MonitorRun = z.infer<typeof run>;
export type Monitor = z.infer<typeof monitor>;

/** A worker run lasts at most the cron maxDuration (180s); no heartbeat for 5 minutes means it is no longer alive. */
export const STALE_AFTER_MS = 5 * 60 * 1000;
/** begin_sports_scan tolerates 10 minutes of scheduler jitter. */
const GATE_JITTER_MS = 10 * 60 * 1000;

/** True when an unfinished run has not sent a heartbeat for STALE_AFTER_MS (judged on the server clock). */
export function isStale(run: MonitorRun, serverNow: string): boolean {
  return !run.finished_at && Date.parse(serverNow) - Date.parse(run.heartbeat_at) > STALE_AFTER_MS;
}

export function parseMonitor(data: unknown): Monitor | null {
  const parsed = monitor.safeParse(data);
  return parsed.success ? parsed.data : null;
}

export type LiveStatus = "no-data" | "error" | "off" | "running" | "stale" | "idle" | "completed" | "partial" | "failed" | "stopped";

/** monitorData === null means the read failed or the payload was malformed: shown as unavailable, never as "no data". */
export function liveStatus(monitorData: Monitor | null, configuredMode: "off" | "semi" | "auto"): { status: LiveStatus; run: MonitorRun | null } {
  const latest = monitorData?.runs[0] ?? null;
  if (configuredMode === "off") return { status: "off", run: latest };
  if (!monitorData) return { status: "error", run: null };
  if (!latest) return { status: "no-data", run: null };
  if (!latest.finished_at) {
    return { status: isStale(latest, monitorData.server_now) ? "stale" : "running", run: latest };
  }
  return { status: latest.outcome ?? "idle", run: latest };
}

/** The actual RSS scan is shown separately from approved-delivery ticks. */
export function splitRuns(monitorData: Monitor | null): { scan: MonitorRun | null; delivery: MonitorRun | null } {
  const runs = monitorData?.runs ?? [];
  return { scan: runs.find((item) => item.kind === "scan") ?? null, delivery: runs.find((item) => item.kind !== "scan") ?? null };
}

/**
 * Earliest time the existing gate (begin_sports_scan) may start the next scan; null/unknown when Off. Not a countdown:
 * ticks come from the scheduler. Mirrors the gate: regular = last + interval - 10min; a failed scan with < 2 retries may
 * also retry at last + 2h - 10min, whichever is earlier. A time already in the past means "eligible on the next tick".
 */
export function nextEligibleScan(
  mode: "off" | "semi" | "auto", lastScanAt: string | null, intervalHours: number,
  gate: { scanStatus?: string | null; scanRetries?: number | null; now?: string } = {},
): { kind: "unknown" | "next-tick" | "at"; at?: string; retry?: boolean } {
  if (mode === "off") return { kind: "unknown" };
  if (!lastScanAt) return { kind: "next-tick" };
  const last = Date.parse(lastScanAt);
  if (!Number.isFinite(last)) return { kind: "unknown" };
  const regular = last + intervalHours * 3_600_000 - GATE_JITTER_MS;
  const retryAt = gate.scanStatus === "failed" && typeof gate.scanRetries === "number" && gate.scanRetries < 2 ? last + 2 * 3_600_000 - GATE_JITTER_MS : null;
  const retry = retryAt !== null && retryAt < regular;
  const at = retry ? retryAt : regular;
  if (gate.now && Date.parse(gate.now) >= at) return { kind: "next-tick", retry };
  return { kind: "at", at: new Date(at).toISOString(), retry };
}

export type StageState = "done" | "active" | "pending" | "skipped" | "interrupted";
/** Counter that proves each stage actually ran (only recorded when measured). */
const STAGE_EVIDENCE: Record<string, string> = { deliver: "claimed", collect: "feedsTotal", filter: "today", assess: "assessed", draft: "drafted", publish: "autoPublished" };

/**
 * Per-stage state from evidence, not from run.stage === "done". Unfinished runs: earlier stages are done, current is active.
 * Finished without "done" (failed/stopped): stages before the last recorded stage done, that stage interrupted, rest skipped.
 * Completed/partial: a stage is done only if its measured counter exists (or an event was recorded for it); otherwise skipped
 * (e.g. early no-articles exit, all feeds failed, or Semi never running auto publish).
 */
export function stageStates(run: MonitorRun, stale = false): Record<string, StageState> {
  const result: Record<string, StageState> = {};
  const index = STAGES.findIndex(([key]) => key === run.stage);
  STAGES.forEach(([key], position) => {
    // A stale run (no heartbeat) is not active: its last recorded stage is shown as interrupted, later stages as not reached.
    if (!run.finished_at && stale) { result[key] = index < 0 ? "skipped" : position < index ? "done" : position === index ? "interrupted" : "skipped"; return; }
    if (!run.finished_at) { result[key] = position < index ? "done" : position === index ? "active" : "pending"; return; }
    if (run.stage !== "done") { result[key] = index < 0 ? "skipped" : position < index ? "done" : position === index ? "interrupted" : "skipped"; return; }
    const proven = typeof run.counters[STAGE_EVIDENCE[key] ?? ""] === "number" || run.events.some((event) => event.stage === key);
    result[key] = proven ? "done" : "skipped";
  });
  return result;
}

export type SourceRow = { id: string; label: string; state: "ok" | "failed" | "fetching" | "not-recorded" | "retired"; accepted: number | null; durationMs: number | null; failure: string | null };

/** One row per configured source (stable id = URL hash). Unsettled sources are "fetching" only while the collect stage is really active. */
export function sourceRows(run: MonitorRun, stale = false, sources: readonly SportsFeedSource[] = sportsFeeds, labels?: ReadonlyMap<string, string>): SourceRow[] {
  const fetching = !run.finished_at && !stale && run.stage === "collect";
  const used = new Set<number>();
  const rows: SourceRow[] = sources.map((source, position) => {
    const id = feedKey(source.url);
    const found = run.feeds.find((feed, at) => !used.has(at) && (feed.feed_key ? feed.feed_key === id : feed.feed_index === position));
    if (found) used.add(run.feeds.indexOf(found));
    return { id, label: feedLabel(position, sources), state: found ? found.state : fetching ? "fetching" : "not-recorded",
      accepted: found?.accepted_count ?? null, durationMs: found?.duration_ms ?? null, failure: found?.failure_code ?? null };
  });
  run.feeds.forEach((feed, at) => { if (!used.has(at)) rows.push({ id: feed.feed_key ?? `idx${feed.feed_index}`, label: (feed.feed_key ? labels?.get(feed.feed_key) : undefined) ?? "Nguồn đã thay đổi cấu hình", state: "retired", accepted: feed.accepted_count, durationMs: feed.duration_ms, failure: feed.failure_code }); });
  return rows;
}

export const FAILURE_LABELS: Record<string, string> = {
  timeout: "Hết thời gian chờ", http: "Máy chủ trả lỗi", too_large: "Phản hồi quá lớn", network: "Lỗi mạng", parse: "Lỗi đọc RSS", other: "Lỗi không xác định",
};

export function feedLabel(index: number, sources: readonly SportsFeedSource[] = sportsFeeds): string {
  const feed = sources[index];
  return feed ? (feed.section ? `${feed.name} · ${feed.section}` : feed.name) : `Nguồn ${index + 1}`;
}

export const STAGES = [
  ["deliver", "Giao bài đã duyệt"], ["collect", "Thu thập RSS"], ["filter", "Lọc & loại trùng"],
  ["assess", "Chấm điểm"], ["draft", "Viết & ảnh"], ["publish", "Đăng tự động"],
] as const;

export const COUNTER_LABELS: [string, string][] = [
  ["collected", "RSS nhận được"], ["today", "Trong ngày"], ["football", "Bóng đá"], ["candidates", "Ứng viên mới"],
  ["assessed", "Đã chấm"], ["selected", "Được chọn"], ["drafted", "Đã viết"], ["imagesAccepted", "Ảnh đạt"], ["imagesRejected", "Ảnh loại"],
  ["autoPublished", "Đã đăng"], ["autoPublishFailures", "Đăng lỗi"], ["itemFailures", "Lỗi bài"], ["semanticDuplicates", "Trùng sự kiện"],
  ["followUps", "Tin cập nhật"], ["belowThreshold", "Dưới ngưỡng"], ["claimed", "Bài đã duyệt nhận"], ["delivered", "Đã giao"],
  ["deliveryFailures", "Giao lỗi"], ["staleSkipped", "Bỏ vì cũ"],
  ["autoAttempted", "Bài thử gửi tự động"], ["autoDelivered", "Tự động: đã gửi"], ["autoDeliveryFailed", "Tự động: gửi lỗi"],
  ["autoImageRejected", "Tự động: ảnh bị chặn"], ["autoClaimDenied", "Tự động: bị từ chối giữ chỗ"], ["autoErrored", "Tự động: lỗi chưa rõ"],
];

export const EVENT_LABELS: Record<string, string> = {
  all_feeds_unavailable: "Mọi nguồn RSS không truy cập được", sources_read_failed: "Không đọc được cấu hình nguồn RSS — bỏ qua lượt quét", sources_legacy_schema: "Cấu hình nguồn chưa áp dụng — dùng 11 nguồn mặc định", no_articles_today: "Không có bài trong ngày",
  no_new_candidates: "Không có ứng viên mới", nothing_selected: "Không có bài được chọn", fallback_selection: "Chọn bài điểm cao nhất (dưới ngưỡng)",
  stopped_automation_off: "Dừng vì Auto Post đã tắt",
};
export const REASON_LABELS: Record<string, string> = {
  all_feeds_unavailable: "Mọi nguồn RSS lỗi", feeds_unavailable: "Một số nguồn RSS lỗi", item_failures: "Có bài xử lý lỗi",
  automation_off: "Auto Post đã tắt", worker_error: "Worker gặp lỗi", delivery_error: "Giao bài gặp lỗi", time_budget: "Hết ngân sách thời gian",
};

// ---------------------------------------------------------------------------------------------------------------------
// FN12-D Publication Analytics view-model. Only stored/measured numbers; unmeasured = null (never 0).
// ---------------------------------------------------------------------------------------------------------------------
const measured = z.object({ sum: z.number(), runs: z.number() });
const analytics = z.object({
  server_now: z.string(),
  time_zone: z.string(),
  telemetry_since: z.string().nullable(),
  days: z.array(z.object({
    day: z.string(), confirmed: z.number(), attempts: z.number(), failed: z.number(), uncertain: z.number(), sending: z.number(),
    scans: z.number(), scans_finished: z.number(), outcomes: z.record(z.string(), z.number()),
    coverage: z.enum(["none", "partial"]), counters: z.record(z.string(), measured),
  })),
  scans: z.array(z.object({
    id: z.string(), scan_seq: z.number().nullable(), is_retry: z.boolean(), started_at: z.string(), finished_at: z.string().nullable(),
    outcome: z.enum(["completed", "partial", "failed", "stopped"]).nullable(), counters: z.record(z.string(), z.number()),
    confirmed: z.number(), failed: z.number(), uncertain: z.number(), sending: z.number(),
  })),
});
export type Analytics = z.infer<typeof analytics>;
export type AnalyticsDay = Analytics["days"][number];
export type AnalyticsScan = Analytics["scans"][number];

export function parseAnalytics(data: unknown): Analytics | null {
  const parsed = analytics.safeParse(data);
  return parsed.success ? parsed.data : null;
}

/** Overlapping stage counts (each measured on its own). Never summed into exclusive categories. */
export const FUNNEL_KEYS: [string, string][] = [
  ["collected", "RSS nhận được"], ["today", "Trong ngày"], ["football", "Bóng đá"], ["candidates", "Ứng viên mới"],
  ["assessed", "Đã chấm"], ["selected", "Được chọn"], ["drafted", "Đã viết"], ["imagesAccepted", "Ảnh đạt"], ["autoDelivered", "Gửi thành công (đo theo lượt)"],
];
/** Reasons a candidate did not progress. Each is measured independently and they may overlap, so they are NOT totals of each other. */
export const SKIP_KEYS: [string, string][] = [
  ["semanticDuplicates", "Trùng sự kiện"], ["belowThreshold", "Dưới ngưỡng"], ["imagesRejected", "Ảnh bị loại khi viết"], ["itemFailures", "Lỗi xử lý bài"], ["staleSkipped", "Bài duyệt quá cũ"],
];
/** Per-draft auto-publish fates: provably mutually exclusive (one per attempted draft) when ALL are measured in the same run. */
export const AUTO_FATE_KEYS: [string, string][] = [
  ["autoDelivered", "Đã gửi"], ["autoDeliveryFailed", "Gửi lỗi (đã giữ chỗ)"], ["autoImageRejected", "Ảnh bị chặn (không giữ chỗ)"],
  ["autoClaimDenied", "Bị từ chối giữ chỗ (hạn mức/điều kiện)"], ["autoErrored", "Lỗi giữa chừng (chưa rõ kết quả)"],
];

export type MeasuredValue = { value: number; runs: number } | null;
/** Sum over the runs that measured the key; null (unknown) when no finished run measured it. */
export function measuredCounter(day: AnalyticsDay, key: string): MeasuredValue {
  const entry = day.counters[key];
  return entry ? { value: entry.sum, runs: entry.runs } : null;
}

/** autoAttempted must equal the sum of the five fates in a single run; otherwise the breakdown is not shown as exclusive. */
export function exclusiveFates(counters: Record<string, number>): Record<string, number> | null {
  if (typeof counters.autoAttempted !== "number" || AUTO_FATE_KEYS.some(([key]) => typeof counters[key] !== "number")) return null;
  const total = AUTO_FATE_KEYS.reduce((sum, [key]) => sum + (counters[key] ?? 0), 0);
  return total === counters.autoAttempted ? Object.fromEntries(AUTO_FATE_KEYS.map(([key]) => [key, counters[key] ?? 0])) : null;
}

export const COVERAGE_TEXT = { none: "Chưa có dữ liệu telemetry cho ngày này", partial: "Telemetry có thể chưa đầy đủ (không xác nhận được toàn bộ ngày)" } as const;
