"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { CP08_APPROVAL_PAGE_SIZE, approveBulk, approveOne, refusalMessage, rejectOne, type ApprovalOutcome } from "@/lib/channel-automation/approvals";
import { uuidSchema } from "@/lib/validation/content";

import { loadWorkspace } from "../../_lib/load";

export type Cp08DecisionState = { ok: boolean; message: string; outcomes?: { approvalId: string; ok: boolean; message: string }[] };

const path = (w: string) => `/w/${w}/approvals`;
const idsSchema = z.array(uuidSchema).min(1).max(CP08_APPROVAL_PAGE_SIZE).refine((a) => new Set(a).size === a.length);

const describe = (o: ApprovalOutcome) =>
  o.result === "approved" ? (o.selfApproved ? "Đã duyệt (tự duyệt: người duyệt cũng là tác giả; QC vẫn bắt buộc)." : "Đã duyệt đúng phiên bản.")
    : o.result === "rejected" ? "Đã từ chối."
    : o.result === "refused" ? refusalMessage(o.reason)
    : "Không thể xử lý. Vui lòng thử lại.";

/** Public endpoints: session + workspace re-checked first; the client sends approval ids only — bindings are re-read from the row and re-validated by the RPC. */
export async function decideCp08Action(workspaceId: string, approvalId: unknown, decision: "approve" | "reject"): Promise<Cp08DecisionState> {
  const { workspace } = await loadWorkspace(workspaceId, path(workspaceId));
  const id = uuidSchema.safeParse(approvalId);
  if (!id.success || (decision !== "approve" && decision !== "reject")) return { ok: false, message: "Yêu cầu không hợp lệ." };
  const o = await (decision === "approve" ? approveOne : rejectOne)(workspace.id, id.data);
  if (o.result === "approved" || o.result === "rejected") revalidatePath(path(workspace.id));
  return { ok: o.result === "approved" || o.result === "rejected", message: describe(o), outcomes: [{ approvalId: o.approvalId, ok: o.result === "approved" || o.result === "rejected", message: describe(o) }] };
}

export async function approveCp08BulkAction(workspaceId: string, approvalIds: unknown, page: unknown): Promise<Cp08DecisionState> {
  const { workspace } = await loadWorkspace(workspaceId, path(workspaceId));
  const ids = idsSchema.safeParse(approvalIds);
  if (!ids.success) return { ok: false, message: "Chọn từ 1 đến 50 yêu cầu của trang hiện tại." };
  const pg = z.number().int().min(1).max(500).safeParse(page);
  if (!pg.success) return { ok: false, message: "Yêu cầu không hợp lệ." };
  const outcomes = await approveBulk(workspace.id, ids.data, pg.data);
  if (!outcomes) return { ok: false, message: "Không thể duyệt hàng loạt. Vui lòng thử lại." };
  revalidatePath(path(workspace.id));
  const ok = outcomes.filter((o) => o.result === "approved").length;
  return { ok: ok === outcomes.length, message: `Đã duyệt ${ok}/${outcomes.length} yêu cầu.`, outcomes: outcomes.map((o) => ({ approvalId: o.approvalId, ok: o.result === "approved", message: describe(o) })) };
}

