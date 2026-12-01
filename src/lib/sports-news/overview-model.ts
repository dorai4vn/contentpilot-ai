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
      source: "Lượt gửi Auto Post thành công (deliveries)", window: "Hôm nay, giờ Dubai",
    },
    failed: {
      value: input.fn12Configured && dubaiToday ? dubaiToday.failed : null,
      source: "Lượt gửi Auto Post lỗi (deliveries)", window: "Hôm nay, giờ Dubai",
    },
  };
}

export function dubaiDateOf(iso: string): string {
  return new Date(Date.parse(iso) + 4 * 3_600_000).toISOString().slice(0, 10);
}

export type ActionItem = { key: string; label: string; detail: string; href: string };

/** Only real, actionable items: pending approvals and failed/uncertain deliveries from measured data. */
export function buildActionItems(input: { workspaceId: string; pending: number | null; failed: number | null; uncertain: number | null }): ActionItem[] {
  const base = `/w/${input.workspaceId}`;
  const items: ActionItem[] = [];
  if (input.pending && input.pending > 0) items.push({ key: "pending", label: `${input.pending} yêu cầu chờ duyệt`, detail: "Xem và duyệt đúng phiên bản trước khi gửi", href: `${base}/approvals` });
  if (input.failed && input.failed > 0) items.push({ key: "failed", label: `${input.failed} lượt gửi lỗi hôm nay`, detail: "Xem chi tiết ở Auto Post", href: `${base}/automation` });
  if (input.uncertain && input.uncertain > 0) items.push({ key: "uncertain", label: `${input.uncertain} lượt gửi chưa rõ kết quả`, detail: "Cần đối soát, không gửi lại tự động", href: `${base}/automation` });
  return items;
}
