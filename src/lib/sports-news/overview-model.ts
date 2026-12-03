import type { Analytics, AnalyticsDay, Monitor } from "./monitor-view";

/** Asia/Dubai has no DST (UTC+4): start of the current Dubai calendar day as an ISO instant. */
export function dubaiDayStartIso(now: number): string {
  const OFFSET = 4 * 3_600_000;
  const local = new Date(now + OFFSET);
  return new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate()) - OFFSET).toISOString();
}

/** A KPI value is either a real measured number or unknown (null). Unknown is never rendered as 0. */
/** `caption` is the short visible line; `detail` is the full metric definition, exposed via title/sr-only only. */
export type Kpi = { value: number | null; caption: string; detail: string };

export type OverviewKpis = { collected: Kpi; pending: Kpi; published: Kpi; failed: Kpi };

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const validInstant = (iso: unknown): iso is string => typeof iso === "string" && Number.isFinite(Date.parse(iso));

/**
 * CP01 read-boundary guard (the shared FN12 parser is deliberately left unchanged). Analytics are trusted only when they
 * declare the Asia/Dubai window and carry a parseable server clock; anything else is unknown (null), never a number.
 */
export function guardAnalytics(analytics: Analytics | null): Analytics | null {
  if (!analytics || analytics.time_zone !== "Asia/Dubai" || !validInstant(analytics.server_now)) return null;
  if (analytics.days.some((day) => !DAY_RE.test(day.day))) return null;
  return analytics;
}

/** confirmed_today = SUCCEEDED Auto deliveries whose started_at falls on the Asia/Dubai day (SQL: get_sports_automation_monitor). */
export function guardMonitor(monitor: Monitor | null): Monitor | null {
  if (!monitor || !validInstant(monitor.server_now) || !Number.isFinite(monitor.confirmed_today) || monitor.confirmed_today < 0) return null;
  return monitor;
}

/** The Dubai-today analytics row, or null when analytics are untrusted or the row is absent (the RPC emits every day, so absent = unknown). */
export function dubaiTodayRow(analytics: Analytics | null): AnalyticsDay | null {
  const safe = guardAnalytics(analytics);
  return safe ? safe.days.find((day) => day.day === dubaiDateOf(safe.server_now)) ?? null : null;
}

export function buildKpis(input: {
  collectedToday: number | null;
  pending: number | null;
  monitor: Monitor | null;
  analytics: Analytics | null;
  fn12Configured: boolean;
}): OverviewKpis {
  const dubaiToday = dubaiTodayRow(input.analytics);
  const monitor = guardMonitor(input.monitor);
  return {
    collected: { value: input.collectedToday, caption: "Tin RSS hôm nay", detail: "Số tin RSS được thu thập trong ngày hôm nay." },
    pending: { value: input.pending, caption: "Đang chờ duyệt", detail: "Số yêu cầu đang chờ duyệt tại thời điểm hiện tại, chưa hết hạn." },
    published: {
      value: input.fn12Configured && monitor ? monitor.confirmed_today : null,
      caption: "Auto Post · Hôm nay", detail: "Chỉ tính lượt Auto Post xuất bản thành công trong ngày hôm nay; không gồm Semi.",
    },
    failed: {
      value: input.fn12Configured && dubaiToday ? dubaiToday.failed : null,
      caption: "Auto Post · Hôm nay", detail: "Chỉ tính lượt Auto Post xuất bản lỗi trong ngày hôm nay; không gồm Semi và các lượt chưa rõ kết quả.",
    },
  };
}

export function dubaiDateOf(iso: string): string {
  return new Date(Date.parse(iso) + 4 * 3_600_000).toISOString().slice(0, 10);
}

export type ActionItem = { key: string; label: string; detail: string; href: string };
export type ActionPanel = {
  items: ActionItem[];
  /** Sources that could not be read (pending / failed / uncertain). Non-empty => never claim "nothing to do". */
  unknown: ("pending" | "failed" | "uncertain")[];
  /** "clear" only when every relevant source is KNOWN and zero. */
  state: "clear" | "actionable" | "unknown" | "partial";
};

/**
 * Only real, actionable items from measured data. `autoApplicable=false` (Auto Post not configured for this workspace)
 * means failed/uncertain deliveries cannot exist, so those sources are not relevant (not "unknown").
 */
export function buildActionPanel(input: {
  workspaceId: string; pending: number | null; failed: number | null; uncertain: number | null; autoApplicable?: boolean;
}): ActionPanel {
  const base = `/w/${input.workspaceId}`;
  const autoApplicable = input.autoApplicable ?? true;
  const items: ActionItem[] = [];
  if (input.pending && input.pending > 0) items.push({ key: "pending", label: `${input.pending} yêu cầu chờ duyệt`, detail: "Xem và duyệt đúng phiên bản trước khi gửi", href: `${base}/approvals` });
  if (input.failed && input.failed > 0) items.push({ key: "failed", label: `${input.failed} lượt gửi lỗi hôm nay`, detail: "Xem chi tiết ở Auto Post", href: `${base}/automation` });
  if (input.uncertain && input.uncertain > 0) items.push({ key: "uncertain", label: `${input.uncertain} lượt gửi chưa rõ kết quả`, detail: "Cần đối soát, không gửi lại tự động", href: `${base}/automation` });
  const unknown: ActionPanel["unknown"] = [];
  if (input.pending === null) unknown.push("pending");
  if (autoApplicable && input.failed === null) unknown.push("failed");
  if (autoApplicable && input.uncertain === null) unknown.push("uncertain");
  const relevant = autoApplicable ? 3 : 1;
  const state = unknown.length === 0 ? (items.length ? "actionable" : "clear") : items.length ? "partial" : unknown.length === relevant ? "unknown" : "partial";
  return { items, unknown, state };
}

/** Mode read from the database. `null` = unknown (read failed / unexpected value); never defaulted to Off. */
export type AutomationMode = "off" | "semi" | "auto";
export function parseMode(value: unknown): AutomationMode | null {
  return value === "off" || value === "semi" || value === "auto" ? value : null;
}
