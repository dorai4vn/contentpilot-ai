import "server-only";

import { createClient } from "@/lib/supabase/server";

/**
 * CP08 Phase 7 (#163) — Semi pending approvals on the existing "Bài chờ duyệt" surface. Runs as the signed-in user: RLS on `cp08_approvals`
 * (HUB manager read) and the Phase 2 RPCs `cp08_approve` / `cp08_reject_approval` / `cp08_approve_bulk` decide. The client only ever sends approval ids:
 * revision / channel / snapshot / content hash are re-read from the row here and passed to the RPC, which re-validates them again. No content,
 * hash or credential is returned to the UI, and DB errors never leave this module.
 */
export const CP08_APPROVAL_PAGE_SIZE = 50;

export type PendingApproval = { id: string; hubId: string; channelName: string; platform: "telegram" | "discord" | "facebook"; revision: number; createdAt: string; /** exact-revision rendered text (read-only), null = not readable */ preview: string | null };
export type ApprovalOutcome = { approvalId: string; result: "approved" | "rejected" | "refused" | "failed"; reason?: string; selfApproved?: boolean };

/** One bounded page (+1 to know whether a next page exists), oldest first, stable (created_at, id). */
export async function listPendingApprovals(workspaceId: string, page: number): Promise<{ items: PendingApproval[]; hasMore: boolean }> {
  const supabase = await createClient();
  const from = (page - 1) * CP08_APPROVAL_PAGE_SIZE;
  const { data, error } = await supabase.from("cp08_approvals").select("id, hub_id, variant_id, channel_id, platform, revision, created_at")
    .eq("workspace_id", workspaceId).eq("status", "pending").order("created_at").order("id").range(from, from + CP08_APPROVAL_PAGE_SIZE);
  if (error) throw new Error("Could not load approvals");
  const rows = data ?? [];
  const pageRows = rows.slice(0, CP08_APPROVAL_PAGE_SIZE);
  const ids = [...new Set(pageRows.map((r) => r.channel_id))];
  const names = new Map<string, string>();
  if (ids.length) {
    const ch = await supabase.from("social_channels").select("id, name").eq("workspace_id", workspaceId).in("id", ids);
    for (const c of ch.data ?? []) names.set(c.id, c.name);
  }
  const previews = await readPreviews(supabase, workspaceId, pageRows);
  return {
    items: pageRows.map((r) => ({ id: r.id, hubId: r.hub_id, channelName: names.get(r.channel_id) ?? "Kênh", platform: r.platform, revision: r.revision, createdAt: r.created_at,
      preview: previews.get(`${r.hub_id}:${r.variant_id}:${r.revision}`) ?? null })),
    hasMore: rows.length > CP08_APPROVAL_PAGE_SIZE,
  };
}

/** Read-only EXACT revision text (variant_id + revision + workspace + HUB) as the user: cv_variant_revisions is HUB-viewer RLS (CP06).
 *  Only rendered_text (never hash/prompt); unreadable => absent ("Không xem được nội dung"), never a guessed text. */
async function readPreviews(supabase: Awaited<ReturnType<typeof createClient>>, workspaceId: string, rows: { variant_id: string }[]) {
  const previews = new Map<string, string>();
  const variantIds = [...new Set(rows.map((r) => r.variant_id))];
  if (variantIds.length) {
    const rv = await supabase.from("cv_variant_revisions").select("variant_id, revision, hub_id, rendered_text").eq("workspace_id", workspaceId).in("variant_id", variantIds);
    if (!rv.error) for (const v of rv.data ?? []) previews.set(`${v.hub_id}:${v.variant_id}:${v.revision}`, v.rendered_text);
  }
  return previews;
}

/** Exact bindings re-read from the pending rows of this workspace (RLS). Rows that are missing / not pending are absent.
 *  `readable` = the exact revision text is readable by this user; approval is refused otherwise (a crafted request cannot approve blind). */
async function bindingsFor(workspaceId: string, ids: string[]) {
  const supabase = await createClient();
  const { data, error } = await supabase.from("cp08_approvals").select("id, hub_id, variant_id, revision, channel_id, snapshot_id, content_sha256")
    .eq("workspace_id", workspaceId).eq("status", "pending").in("id", ids);
  if (error) return null;
  const rows = data ?? [];
  const previews = await readPreviews(supabase, workspaceId, rows);
  return rows.map((r) => ({ ...r, readable: previews.has(`${r.hub_id}:${r.variant_id}:${r.revision}`) }));
}

const outcomeOf = (approvalId: string, r: { result?: unknown; reason?: unknown; self_approved?: unknown }): ApprovalOutcome =>
  r.result === "approved" ? { approvalId, result: "approved", selfApproved: r.self_approved === true }
    : r.result === "rejected" ? { approvalId, result: "rejected" }
    : r.result === "refused" ? { approvalId, result: "refused", reason: typeof r.reason === "string" ? r.reason : "error" }
    : { approvalId, result: "failed" };

export async function approveOne(workspaceId: string, approvalId: string): Promise<ApprovalOutcome> {
  const b = await bindingsFor(workspaceId, [approvalId]);
  if (!b) return { approvalId, result: "failed" };
  const row = b[0];
  if (!row) return { approvalId, result: "refused", reason: "not_pending" };
  if (!row.readable) return { approvalId, result: "refused", reason: "unreadable_revision" };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("cp08_approve", { p_approval_id: row.id, p_revision: row.revision, p_channel_id: row.channel_id, p_snapshot_id: row.snapshot_id, p_content_sha256: row.content_sha256 });
  if (error) return { approvalId, result: error.code === "42501" ? "refused" : "failed", reason: error.code === "42501" ? "not_allowed" : undefined };
  return outcomeOf(approvalId, (data ?? {}) as object);
}

export async function rejectOne(workspaceId: string, approvalId: string): Promise<ApprovalOutcome> {
  const b = await bindingsFor(workspaceId, [approvalId]);
  if (!b) return { approvalId, result: "failed" };
  if (!b[0]) return { approvalId, result: "refused", reason: "not_pending" };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("cp08_reject_approval", { p_approval_id: approvalId });
  if (error) return { approvalId, result: error.code === "42501" ? "refused" : "failed", reason: error.code === "42501" ? "not_allowed" : undefined };
  const r = (data ?? {}) as { result?: unknown; status?: unknown };
  // cp08_approval_close reports the closed state; anything other than a clean rejection is shown as refused, never as success.
  return r.result === "rejected" || r.status === "rejected" ? { approvalId, result: "rejected" } : { approvalId, result: "refused", reason: "not_pending" };
}

/** Current page only (<= 50): one `cp08_approve_bulk` call with exact per-item bindings; per-item outcomes come back, ids not found stay "refused". */
export async function approveBulk(workspaceId: string, approvalIds: string[], page: number): Promise<ApprovalOutcome[] | null> {
  // Current-page binding: only ids on the same bounded page/ordering the user was shown are eligible; anything else is refused and never sent to the RPC.
  let onPage: Set<string>;
  try { onPage = new Set((await listPendingApprovals(workspaceId, page)).items.map((i) => i.id)); } catch { return null; }
  const eligible = approvalIds.filter((id) => onPage.has(id));
  const all = eligible.length ? await bindingsFor(workspaceId, eligible) : [];
  if (!all) return null;
  const b = all.filter((x) => x.readable);
  const unreadable = new Set(all.filter((x) => !x.readable).map((x) => x.id));
  const sendable = new Set(b.map((x) => x.id));
  const missing = approvalIds.filter((id) => !sendable.has(id)).map((approvalId): ApprovalOutcome => ({ approvalId, result: "refused",
    reason: unreadable.has(approvalId) ? "unreadable_revision" : onPage.has(approvalId) ? "not_pending" : "out_of_page" }));
  if (b.length === 0) return approvalIds.map((id) => missing.find((m) => m.approvalId === id)!);
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("cp08_approve_bulk", { p_items: b.map((x) => ({ approval_id: x.id, revision: x.revision, channel_id: x.channel_id, snapshot_id: x.snapshot_id, content_sha256: x.content_sha256 })) });
  if (error) return null;
  const list = ((data ?? {}) as { items?: { approval_id?: string; result?: string; reason?: string; self_approved?: boolean }[] }).items ?? [];
  // Fail closed: exactly one outcome per requested id, in input order. Duplicate / unexpected / missing RPC items are never counted as approved.
  const sent = new Set(b.map((x) => x.id));
  const seen = new Map<string, ApprovalOutcome | null>();
  for (const i of Array.isArray(list) ? list : []) {
    const id = typeof i?.approval_id === "string" ? i.approval_id : "";
    if (!sent.has(id)) continue;
    seen.set(id, seen.has(id) ? null : outcomeOf(id, i));
  }
  const refused = new Map(missing.map((m) => [m.approvalId, m]));
  return approvalIds.map((id): ApprovalOutcome => refused.get(id) ?? seen.get(id) ?? { approvalId: id, result: "failed" });
}

/** Human message for a refused reason (closed set; unknown = generic). */
export const REFUSAL_MESSAGES: Record<string, string> = {
  not_open: "Yêu cầu đã được xử lý.",
  not_pending: "Yêu cầu không còn ở trạng thái chờ duyệt.",
  out_of_page: "Yêu cầu không nằm trong trang hiện tại. Hãy tải lại trang.",
  binding_mismatch: "Phiên bản đã thay đổi so với lúc hiển thị (không khớp). Hãy tải lại.",
  revision_not_active: "Phiên bản này không còn là phiên bản hiện hành (đã cũ).",
  qc_required: "Chưa đạt kiểm tra chất lượng (QC) cho đúng phiên bản này.",
  revision_author_unresolved: "Không xác định được tác giả phiên bản nên không thể duyệt.",
  unreadable_revision: "Không xem được nội dung đúng phiên bản này nên không thể duyệt (vẫn có thể từ chối). Hãy mở Content Studio kiểm tra.",
  not_allowed: "Bạn không có quyền duyệt yêu cầu này.",
  invalid_item: "Mục không hợp lệ.",
  deadlock_detected: "Hệ thống bận, thử lại sau.",
  lock_unavailable: "Hệ thống bận, thử lại sau.",
};
export const refusalMessage = (reason?: string) => (reason && REFUSAL_MESSAGES[reason]) || "Yêu cầu bị từ chối. Vui lòng thử lại.";

/** Read-only counts for the cross-surface summaries (real numbers from RLS-visible rows; null = unreadable, never invented). */
export async function hubAutomationSummary(workspaceId: string, hubId: string, canManage: boolean): Promise<{ hubStopped: boolean | null; semi: number | null; auto: number | null; pendingApprovals: number | null }> {
  const supabase = await createClient();
  const count = async (q: PromiseLike<{ count: number | null; error: unknown }>) => { const r = await q; return r.error ? null : r.count; };
  const base = () => supabase.from("cp08_channel_automation").select("channel_id", { count: "exact", head: true }).eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("participates", true);
  const [stop, semi, auto, pending] = await Promise.all([
    supabase.from("cp08_stops").select("active").eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("scope_kind", "hub").maybeSingle(),
    count(base().eq("configured_mode", "semi")),
    count(base().eq("configured_mode", "auto")),
    // cp08_approvals RLS is manager-only: a viewer would read 0 rows even when approvals are pending, so a viewer gets unknown (null), never a fake 0.
    canManage ? count(supabase.from("cp08_approvals").select("id", { count: "exact", head: true }).eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("status", "pending")) : Promise.resolve(null),
  ]);
  return { hubStopped: stop.error || !stop.data ? null : stop.data.active, semi, auto, pendingApprovals: pending };
}
