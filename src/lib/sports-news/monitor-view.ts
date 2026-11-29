import { z } from "zod";

import { sportsFeeds } from "./sources";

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
  feeds: z.array(z.object({ feed_index: z.number(), state: z.enum(["ok", "failed"]), duration_ms: z.number(), accepted_count: z.number().nullable() })),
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

export type LiveStatus = "no-data" | "off" | "running" | "stale" | "idle" | "completed" | "partial" | "failed" | "stopped";

export function liveStatus(monitorData: Monitor | null, configuredMode: "off" | "semi" | "auto"): { status: LiveStatus; run: MonitorRun | null } {
  const latest = monitorData?.runs[0] ?? null;
  if (configuredMode === "off") return { status: "off", run: latest };
  if (!monitorData || !latest) return { status: "no-data", run: null };
  if (!latest.finished_at) {
    const age = Date.parse(monitorData.server_now) - Date.parse(latest.heartbeat_at);
    return { status: age > STALE_AFTER_MS ? "stale" : "running", run: latest };
  }
  return { status: latest.outcome ?? "idle", run: latest };
}

/** Earliest time the existing gate may start the next scan (null when unknown or Off). Not a countdown: ticks come from the scheduler. */
export function nextEligibleScan(mode: "off" | "semi" | "auto", lastScanAt: string | null, intervalHours: number): { kind: "unknown" | "next-tick" | "at"; at?: string } {
  if (mode === "off") return { kind: "unknown" };
  if (!lastScanAt) return { kind: "next-tick" };
  return { kind: "at", at: new Date(Date.parse(lastScanAt) + intervalHours * 3_600_000 - GATE_JITTER_MS).toISOString() };
}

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
