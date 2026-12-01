/**
 * Pure model of the image-gate status shown in the approval UI (no I/O; unit-testable and client-safe).
 *
 * Source of truth is the database RPC get_publish_request_image_gates. "unknown" is the fail-closed state: it is
 * used when the RPC could not be read or returned nothing for a request, and it blocks APPROVAL of external
 * destinations (never rejection/cancel). Internal destinations and manual posts are "not_applicable".
 */

export const IMAGE_GATE_REASONS = [
  "no_image",
  "image_source_invalid",
  "image_duplicate",
  "image_invalid",
  "evidence_missing",
  "evidence_stale",
  "unverified",
] as const;
export type ImageGateReason = (typeof IMAGE_GATE_REASONS)[number];

export type ImageGate =
  | { status: "ok" | "not_applicable" | "unknown" }
  | { status: "blocked"; reason: ImageGateReason };

export const UNKNOWN_GATE: ImageGate = { status: "unknown" };

export type ImageGateItem = { request_id: string; post_version: number; destination_id: string };

/** Vietnamese, factual and non-technical. Only reasons the database actually measured are named. */
export const IMAGE_GATE_REASON_LABELS: Record<ImageGateReason, string> = {
  no_image: "Bản tin không có ảnh.",
  image_source_invalid: "Ảnh trong bài nguồn không hợp lệ.",
  image_duplicate: "Ảnh trùng với một bài khác đã dùng trong workspace.",
  image_invalid: "Ảnh không đọc được hoặc không đạt kiểm tra chất lượng.",
  evidence_missing: "Ảnh chưa được xác minh (chưa có bằng chứng ảnh đạt chuẩn).",
  evidence_stale: "Bằng chứng ảnh đã cũ hoặc không khớp ảnh hiện tại.",
  unverified: "Không xác minh được ảnh của bản tin này.",
};

export const IMAGE_GATE_UNKNOWN_LABEL =
  "Chưa xác minh được trạng thái ảnh (không đọc được dữ liệu). Hệ thống chặn phê duyệt lên kênh ngoài để an toàn.";

/** Short Vietnamese explanation of why approval is blocked; null when approval is not blocked by the gate. */
export function imageGateMessage(gate: ImageGate, external: boolean): string | null {
  if (gate.status === "blocked") return IMAGE_GATE_REASON_LABELS[gate.reason];
  if (gate.status === "unknown" && external) return IMAGE_GATE_UNKNOWN_LABEL;
  return null;
}

/** True when APPROVAL must be refused. Rejection / cancellation never depend on this. */
export function approvalBlockedByGate(gate: ImageGate, external: boolean): boolean {
  return gate.status === "blocked" || (gate.status === "unknown" && external);
}

const isReason = (v: unknown): v is ImageGateReason => IMAGE_GATE_REASONS.includes(v as ImageGateReason);

/** Validates RPC output; anything unexpected is dropped (the request then stays "unknown"). */
export function parseImageGateRows(data: unknown): Map<string, ImageGate> {
  const out = new Map<string, ImageGate>();
  if (!Array.isArray(data)) return out;
  for (const row of data) {
    if (typeof row !== "object" || row === null) continue;
    const { request_id: id, gate, reason } = row as Record<string, unknown>;
    if (typeof id !== "string") continue;
    if (gate === "ok" || gate === "not_applicable") out.set(id, { status: gate });
    else if (gate === "blocked") out.set(id, { status: "blocked", reason: isReason(reason) ? reason : "unverified" });
  }
  return out;
}
