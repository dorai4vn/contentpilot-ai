"use server";

import { revalidatePath } from "next/cache";

import { bulkApply, channelInContext, saveChannelConfig, writeStop, type BulkOutcome, type SaveResult, type StopResult } from "@/lib/channel-automation/queries";
import { bulkInputSchema, patchEntersAuto, saveConfigInputSchema, stopInputSchema } from "@/lib/validation/channel-automation";

import { loadWorkspace } from "../../_lib/load";

export type SaveState = { ok: boolean; message: string; version?: number | null; conflict?: boolean };
export type BulkState = { ok: boolean; message: string; outcomes?: BulkOutcome[] };

const MESSAGES: Record<SaveResult["result"], string> = {
  created: "Đã lưu cấu hình.", updated: "Đã lưu cấu hình.", unchanged: "Không có thay đổi.",
  conflict: "Cấu hình đã được người khác thay đổi. Hãy tải lại trang trước khi lưu.",
  forbidden: "Bạn không có quyền thay đổi cấu hình này (bật Auto chỉ dành cho Owner).",
  invalid: "Cấu hình không hợp lệ.", failed: "Không thể lưu cấu hình. Vui lòng thử lại.",
};
const NOT_FOUND = "Không tìm thấy kênh trong HUB này.";
const STOP_MESSAGES: Record<StopResult["result"], string> = {
  stopped: "Đã đặt Emergency Stop.", cleared: "Đã gỡ Emergency Stop.", unchanged: "Không có thay đổi.",
  conflict: "Trạng thái Stop đã thay đổi. Hãy tải lại trang.",
  forbidden: "Bạn không có quyền với phạm vi Stop này (gỡ Stop HUB/nhóm chỉ dành cho Owner).",
  invalid: "Yêu cầu không hợp lệ.", notfound: NOT_FOUND, failed: "Không thể cập nhật Stop. Vui lòng thử lại.",
};

const page = (workspaceId: string) => `/w/${workspaceId}/channel-automation`;

/** Public endpoint: session + workspace membership re-checked (requireUser via loadWorkspace); workspace+HUB+channel are bound by a user/RLS read; manager/Owner rules are enforced by the RPC. */
export async function saveChannelAutomationAction(workspaceId: string, input: unknown): Promise<SaveState> {
  const { workspace } = await loadWorkspace(workspaceId, page(workspaceId));
  const parsed = saveConfigInputSchema.safeParse(input);
  if (!parsed.success) return { ok: false, message: parsed.error.issues[0]?.message ?? MESSAGES.invalid };
  if (!(await channelInContext(workspace.id, parsed.data.hubId, parsed.data.channelId))) return { ok: false, message: NOT_FOUND };
  const r = await saveChannelConfig(parsed.data.channelId, parsed.data.expectedVersion, parsed.data.config);
  if (r.result === "created" || r.result === "updated") revalidatePath(page(workspace.id));
  return { ok: r.result === "created" || r.result === "updated" || r.result === "unchanged", message: MESSAGES[r.result], version: r.version, conflict: r.result === "conflict" };
}

/** Set/clear the HUB or channel Stop row. Parent scopes are never writable from a channel row (UI) and OD-3 is re-enforced by the RPC. */
export async function setStopAction(workspaceId: string, input: unknown): Promise<SaveState> {
  const { workspace } = await loadWorkspace(workspaceId, page(workspaceId));
  const parsed = stopInputSchema.safeParse(input);
  if (!parsed.success) return { ok: false, message: STOP_MESSAGES.invalid };
  const d = parsed.data;
  if (d.scopeKind === "hub" && d.scopeId !== d.hubId) return { ok: false, message: STOP_MESSAGES.notfound };
  const r = await writeStop(workspace.id, d.hubId, d.scopeKind, d.scopeId, d.expectedVersion, d.set, d.reason);
  if (r.result === "stopped" || r.result === "cleared") revalidatePath(page(workspace.id));
  return { ok: r.result === "stopped" || r.result === "cleared" || r.result === "unchanged", message: STOP_MESSAGES[r.result], version: r.version, conflict: r.result === "conflict" };
}

/** Current-page bulk (<= 50), explicit touched-key patch; Auto entry is Owner-only + explicit confirmation; per-item outcomes, no cross-page select-all. */
export async function bulkApplyAction(workspaceId: string, input: unknown): Promise<BulkState> {
  const { workspace } = await loadWorkspace(workspaceId, page(workspaceId));
  const parsed = bulkInputSchema.safeParse(input);
  if (!parsed.success) return { ok: false, message: "Chọn từ 1 đến 50 kênh của trang hiện tại." };
  if (patchEntersAuto(parsed.data.patch) && !(workspace.role === "owner" && parsed.data.autoConfirmed)) return { ok: false, message: "Bật Auto hoặc Auto liên tục chỉ dành cho Owner và cần xác nhận rõ ràng." };
  const outcomes = await bulkApply(workspace.id, parsed.data.hubId, parsed.data.page, parsed.data.items, parsed.data.patch, parsed.data.filters);
  if (!outcomes) return { ok: false, message: "Không thể áp dụng hàng loạt. Vui lòng thử lại." };
  revalidatePath(page(workspace.id));
  const ok = outcomes.filter((o) => o.result === "created" || o.result === "updated" || o.result === "unchanged").length;
  return { ok: ok === outcomes.length, message: `Đã áp dụng ${ok}/${outcomes.length} kênh.`, outcomes };
}
