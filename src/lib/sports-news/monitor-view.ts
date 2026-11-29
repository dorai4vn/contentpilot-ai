import { z } from "zod";

import { feedKey, sportsFeeds } from "./sources";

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
    const age = Date.parse(monitorData.server_now) - Date.parse(latest.heartbeat_at);
    return { status: age > STALE_AFTER_MS ? "stale" : "running", run: latest };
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
export function stageStates(run: MonitorRun): Record<string, StageState> {
  const result: Record<string, StageState> = {};
  const index = STAGES.findIndex(([key]) => key === run.stage);
  STAGES.forEach(([key], position) => {
    if (!run.finished_at) { result[key] = position < index ? "done" : position === index ? "active" : "pending"; return; }
    if (run.stage !== "done") { result[key] = index < 0 ? "skipped" : position < index ? "done" : position === index ? "interrupted" : "skipped"; return; }
    const proven = typeof run.counters[STAGE_EVIDENCE[key] ?? ""] === "number" || run.events.some((event) => event.stage === key);
    result[key] = proven ? "done" : "skipped";
  });
  return result;
}

export type SourceRow = { id: string; label: string; state: "ok" | "failed" | "fetching" | "not-recorded" | "retired"; accepted: number | null; durationMs: number | null; failure: string | null };

/** One row per configured source (stable id = URL hash). Unsettled sources are "fetching" only while the collect stage is really active. */
export function sourceRows(run: MonitorRun): SourceRow[] {
  const fetching = !run.finished_at && run.stage === "collect";
  const used = new Set<number>();
  const rows: SourceRow[] = sportsFeeds.map((source, position) => {
    const id = feedKey(source.url);
    const found = run.feeds.find((feed, at) => !used.has(at) && (feed.feed_key ? feed.feed_key === id : feed.feed_index === position));
    if (found) used.add(run.feeds.indexOf(found));
    return { id, label: feedLabel(position), state: found ? found.state : fetching ? "fetching" : "not-recorded",
      accepted: found?.accepted_count ?? null, durationMs: found?.duration_ms ?? null, failure: found?.failure_code ?? null };
  });
  run.feeds.forEach((feed, at) => { if (!used.has(at)) rows.push({ id: feed.feed_key ?? `idx${feed.feed_index}`, label: "Nguồn đã thay đổi cấu hình", state: "retired", accepted: feed.accepted_count, durationMs: feed.duration_ms, failure: feed.failure_code }); });
  return rows;
}

export const FAILURE_LABELS: Record<string, string> = {
  timeout: "Hết thời gian chờ", http: "Máy chủ trả lỗi", too_large: "Phản hồi quá lớn", network: "Lỗi mạng", parse: "Lỗi đọc RSS", other: "Lỗi không xác định",
};

export function feedLabel(index: number): string {
  const feed = sportsFeeds[index];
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
];

export const EVENT_LABELS: Record<string, string> = {
  all_feeds_unavailable: "Mọi nguồn RSS không truy cập được", no_articles_today: "Không có bài trong ngày",
  no_new_candidates: "Không có ứng viên mới", nothing_selected: "Không có bài được chọn", fallback_selection: "Chọn bài điểm cao nhất (dưới ngưỡng)",
  stopped_automation_off: "Dừng vì Auto Post đã tắt",
};
export const REASON_LABELS: Record<string, string> = {
  all_feeds_unavailable: "Mọi nguồn RSS lỗi", feeds_unavailable: "Một số nguồn RSS lỗi", item_failures: "Có bài xử lý lỗi",
  automation_off: "Auto Post đã tắt", worker_error: "Worker gặp lỗi", delivery_error: "Giao bài gặp lỗi", time_budget: "Hết ngân sách thời gian",
};
