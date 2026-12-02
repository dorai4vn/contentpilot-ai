import type { Analytics, Monitor } from "./monitor-view";

/** Asia/Dubai has no DST (UTC+4): start of the current Dubai calendar day as an ISO instant. */
export function dubaiDayStartIso(now: number): string {
  const OFFSET = 4 * 3_600_000;
  const local = new Date(now + OFFSET);
  return new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate()) - OFFSET).toISOString();
}

/** A KPI value is either a real measured number or unknown (null). Unknown is never rendered as 0. */
export type Kpi = { value: number | null; source: string; window: string };

export type OverviewKpis = { collected: Kpi; pending: Kpi; published: Kpi; failed: Kpi };

export function buildKpis(input: {
  collectedToday: number | null;
  pending: number | null;
  monitor: Monitor | null;
  analytics: Analytics | null;
  fn12Configured: boolean;
}): OverviewKpis {
  const dubaiToday = input.analytics ? input.analytics.days.find((day) => day.day === dubaiDateOf(input.analytics!.server_now)) ?? null : null;
  return {
    collected: { value: input.collectedToday, source: "Tin RSS đã ghi nhận (stories)", window: "Hôm nay, giờ Dubai" },
    pending: { value: input.pending, source: "Yêu cầu duyệt đang chờ (posts)", window: "Hiện tại, chưa hết hạn" },
    published: {
      value: input.fn12Configured && input.monitor ? input.monitor.confirmed_today : null,
      source: "Lượt gửi thành công của Auto Post (deliveries, chỉ chế độ Auto, chưa gồm Semi)", window: "Hôm nay, giờ Dubai",
    },
    failed: {
      value: input.fn12Configured && dubaiToday ? dubaiToday.failed : null,
      source: "Lượt gửi lỗi của Auto Post (deliveries, chỉ chế độ Auto; chưa gồm lượt chưa rõ kết quả)", window: "Hôm nay, giờ Dubai",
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
