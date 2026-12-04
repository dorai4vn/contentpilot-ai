/** CP02 pure mapping from stored rows to what the Newsroom shows. Nothing here invents a value: absent evidence stays absent. */
import type { NewsroomStatus } from "./newsroom-query";

export type RequestRow = { post_id: string; status: string; expires_at: string };
export type DeliveryRow = { post_id: string; status: string };
export type PublicationBadge = { key: NewsroomStatus | "sending" | "expired"; label: string };

const PRECEDENCE: PublicationBadge[] = [
  { key: "sent", label: "Đã gửi" },
  { key: "failed", label: "Gửi lỗi" },
  { key: "sending", label: "Đang gửi" },
  { key: "pending", label: "Chờ duyệt" },
  { key: "approved", label: "Đã duyệt" },
  { key: "expired", label: "Hết hạn duyệt" },
  { key: "rejected", label: "Từ chối" },
  { key: "cancelled", label: "Đã huỷ" },
];

/**
 * Distinct publication states of one post, most advanced first, from its real request/delivery rows.
 * An empty list means "no request exists" (the UI says so), never "published".
 * A pending request past `expires_at` is "expired" (same rule as the approvals queue).
 */
export function publicationBadges(requests: RequestRow[], deliveries: DeliveryRow[], now: number): PublicationBadge[] {
  const present = new Set<string>();
  for (const r of requests) {
    if (r.status === "pending") present.add(Date.parse(r.expires_at) > now ? "pending" : "expired");
    else if (r.status === "approved" || r.status === "rejected" || r.status === "cancelled") present.add(r.status);
  }
  for (const d of deliveries) {
    if (d.status === "succeeded") present.add("sent");
    else if (d.status === "failed") present.add("failed");
    else if (d.status === "queued" || d.status === "sending") present.add("sending");
  }
  // Once a delivery succeeded, the "approved" request that produced it is implied; keep the list short.
  if (present.has("sent")) present.delete("approved");
  return PRECEDENCE.filter((b) => present.has(b.key));
}

export type ScoreEvidence = {
  reason: string | null;
  decision: string | null;
  rubricVersion: string | null;
  threshold: number | null;
  components: { label: string; value: number }[];
  freshness: number | null;
  publishedAt: string | null;
};

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const str = (v: unknown, max = 500): string | null => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : null);
const obj = (v: unknown): Record<string, unknown> => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {});

const DECISION_LABELS: Record<string, string> = {
  threshold_met: "Đạt ngưỡng",
  highest_below_threshold: "Cao nhất lượt quét nhưng dưới ngưỡng",
  below_threshold: "Dưới ngưỡng",
};
export const decisionLabel = (decision: string | null) => (decision ? (DECISION_LABELS[decision] ?? null) : null);

/** Score evidence exactly as the worker stored it in `sports_news_items.assessment`; null when no assessment was stored. */
export function scoreEvidence(assessment: unknown): ScoreEvidence | null {
  const a = obj(assessment);
  if (!Object.keys(a).length) return null;
  const c = obj(a.components);
  const pick = (label: string, key: string) => { const v = num(c[key] ?? a[key]); return v === null ? [] : [{ label, value: v }]; };
  const components = [
    ...pick("Cầu thủ", "playerPopularity"), ...pick("CLB/đội", "teamPopularity"), ...pick("Giải đấu", "competitionPopularity"),
    ...pick("Tầm quan trọng", "eventImportance"), ...pick("Tương tác", "engagement"),
  ];
  return {
    reason: str(a.reason), decision: str(a.decision, 40), rubricVersion: str(a.rubricVersion, 40), threshold: num(a.threshold),
    components, freshness: num(c.freshness ?? a.freshness), publishedAt: str(a.publishedAt, 40),
  };
}

export type DedupEntry = { decision: "duplicate" | "follow_up"; source_url: string; created_at: string; reasons: { code: string }[]; role: "skipped_duplicate" | "this_item" };

export const DEDUP_REASON_LABELS: Record<string, string> = {
  same_event_key: "Cùng sự kiện", same_event_cluster: "Cùng cụm sự kiện", same_team_pair: "Cùng cặp đội", same_person: "Cùng cầu thủ/HLV",
  same_person_alias: "Cùng người (khớp họ + CLB)", same_match_report: "Bản tin lại về cùng trận", stale_preview_after_result: "Nhận định đăng sau kết quả",
  no_new_information: "Không có thông tin mới", same_run_weaker_report: "Bản yếu hơn trong cùng lượt quét", score_changed: "Tỷ số thay đổi",
  event_type_changed: "Từ nhận định sang kết quả", status_upgraded: "Tin đồn → chính thức", new_material_facts: "Có dữ kiện mới",
  fact_changed: "Dữ kiện thay đổi", same_run_follow_up: "Diễn biến tiếp theo trong cùng lượt quét",
};

export function parseReasonCodes(reasons: unknown): { code: string }[] {
  return Array.isArray(reasons) ? reasons.flatMap((r) => { const code = str(obj(r).code, 60); return code ? [{ code }] : []; }) : [];
}
