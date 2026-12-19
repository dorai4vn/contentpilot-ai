"use server";

import { revalidatePath } from "next/cache";

import { saveChannelConfig, type SaveResult } from "@/lib/channel-automation/queries";
import { saveConfigInputSchema } from "@/lib/validation/channel-automation";

import { loadWorkspace } from "../../_lib/load";

export type SaveState = { ok: boolean; message: string; version?: number | null; conflict?: boolean };

const MESSAGES: Record<SaveResult["result"], string> = {
  created: "Đã lưu cấu hình.", updated: "Đã lưu cấu hình.", unchanged: "Không có thay đổi.",
  conflict: "Cấu hình đã được người khác thay đổi. Hãy tải lại trang trước khi lưu.",
  forbidden: "Bạn không có quyền thay đổi cấu hình này (bật Auto chỉ dành cho Owner).",
  invalid: "Cấu hình không hợp lệ.", failed: "Không thể lưu cấu hình. Vui lòng thử lại.",
};

/** Public endpoint: session + workspace membership re-checked (requireUser via loadWorkspace); manager/Owner rules are enforced by the RPC. */
export async function saveChannelAutomationAction(workspaceId: string, input: unknown): Promise<SaveState> {
  await loadWorkspace(workspaceId, `/w/${workspaceId}/channel-automation`);
  const parsed = saveConfigInputSchema.safeParse(input);
  if (!parsed.success) return { ok: false, message: parsed.error.issues[0]?.message ?? MESSAGES.invalid };
  const r = await saveChannelConfig(parsed.data.channelId, parsed.data.expectedVersion, parsed.data.config);
  if (r.result === "created" || r.result === "updated") revalidatePath(`/w/${workspaceId}/channel-automation`);
  return { ok: r.result === "created" || r.result === "updated" || r.result === "unchanged", message: MESSAGES[r.result], version: r.version, conflict: r.result === "conflict" };
}
