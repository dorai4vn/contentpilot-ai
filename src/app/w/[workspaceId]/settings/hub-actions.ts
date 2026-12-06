"use server";

import { revalidatePath } from "next/cache";

import { archiveHub, createHub, updateHub, type HubWriteError } from "@/lib/hubs/queries";
import { hubCreateSchema, hubUpdateSchema } from "@/lib/validation/hubs";
import { uuidSchema } from "@/lib/validation/content";

import { loadWorkspace } from "../../_lib/load";

export type HubActionState = { error?: string; ok?: boolean };

const MESSAGES: Record<HubWriteError, string> = {
  forbidden: "Chỉ Chủ sở hữu hoặc Quản trị viên mới được quản lý HUB.",
  not_found: "Không tìm thấy HUB.",
  archived: "HUB đã lưu trữ, không thể chỉnh sửa.",
  duplicate: "Mã HUB đã tồn tại trong không gian làm việc này.",
  limit: "Đã đạt số HUB tối đa của không gian làm việc.",
  invalid: "Không thể thực hiện thao tác với HUB này (ví dụ HUB Football hiện hữu không thể lưu trữ).",
  failed: "Không thể lưu HUB. Vui lòng thử lại.",
};

/**
 * Server Actions are public endpoints: re-verify session + role in the target workspace (foreign id -> 404), validate with
 * zod, then call the Owner/Admin RPC as the user. RLS/RPC remain the final authority.
 */
async function guard(workspaceId: string) {
  const { workspace, permissions } = await loadWorkspace(workspaceId, `/w/${workspaceId}/settings`);
  return permissions.manageProjects ? workspace : null;
}

function done(workspaceId: string): HubActionState {
  revalidatePath(`/w/${workspaceId}`, "layout");
  return { ok: true };
}

export async function createHubAction(workspaceId: string, _prev: HubActionState, formData: FormData): Promise<HubActionState> {
  const workspace = await guard(workspaceId);
  if (!workspace) return { error: MESSAGES.forbidden };
  const parsed = hubCreateSchema.safeParse({
    name: formData.get("name") ?? "",
    slug: (formData.get("slug") as string | null) || undefined,
    description: formData.get("description") ?? "",
  });
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Dữ liệu không hợp lệ." };
  const result = await createHub(workspace.id, parsed.data);
  return "error" in result ? { error: MESSAGES[result.error] } : done(workspace.id);
}

export async function updateHubAction(workspaceId: string, hubId: string, _prev: HubActionState, formData: FormData): Promise<HubActionState> {
  const workspace = await guard(workspaceId);
  if (!workspace) return { error: MESSAGES.forbidden };
  const id = uuidSchema.safeParse(hubId);
  const parsed = hubUpdateSchema.safeParse({ name: formData.get("name") ?? "", description: formData.get("description") ?? "" });
  if (!id.success) return { error: MESSAGES.not_found };
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Dữ liệu không hợp lệ." };
  const result = await updateHub(workspace.id, id.data, parsed.data);
  return result.error ? { error: MESSAGES[result.error] } : done(workspace.id);
}

export async function archiveHubAction(workspaceId: string, hubId: string): Promise<HubActionState> {
  const workspace = await guard(workspaceId);
  if (!workspace) return { error: MESSAGES.forbidden };
  const id = uuidSchema.safeParse(hubId);
  if (!id.success) return { error: MESSAGES.not_found };
  const result = await archiveHub(workspace.id, id.data);
  return result.error ? { error: MESSAGES[result.error] } : done(workspace.id);
}
