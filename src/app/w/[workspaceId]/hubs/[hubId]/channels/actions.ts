"use server";

import { revalidatePath } from "next/cache";

import { CredentialKeyError, decryptCredential } from "@/lib/channels/crypto";
import {
  changeGroupMembers, consumeFacebookConnectSession, createChannel, facebookChannelsByPage, readFacebookConnectSession, recordFacebookPublishVerified, createGroup, grantHubMember, renameChannel, renameGroup, revokeChannelCredential, revokeHubMember,
  runChannelHealthCheck, saveChannelCredential, setChannelEnabled, setChannelsStatus, setFacebookAppReview, setFanoutCap, setGroupStatus,
  type ChannelEnableCode, type ChannelWriteError,
} from "@/lib/channels/queries";
import { bulkIdsSchema, channelCreateSchema, facebookPageIdsSchema, channelRenameSchema, credentialTokenSchema, fanoutCapSchema, groupCreateSchema } from "@/lib/validation/channels";
import { uuidSchema } from "@/lib/validation/content";

import { loadWorkspace } from "../../../../_lib/load";

export type ChannelActionState = { error?: string; ok?: boolean; message?: string };

const MESSAGES: Record<ChannelWriteError, string> = {
  forbidden: "Bạn không có quyền thực hiện thao tác này trên HUB.",
  not_found: "Không tìm thấy mục được chọn trong HUB này.",
  duplicate: "Mục này đã tồn tại trong HUB.",
  invalid: "Dữ liệu không hợp lệ cho thao tác này.",
  limit: "Đã đạt giới hạn của HUB.",
  conflict: "Có thay đổi đồng thời, vui lòng thử lại.",
  key_missing: "Chưa cấu hình khóa mã hóa trên máy chủ nên không thể lưu hoặc dùng token.",
  cooldown: "Vừa kiểm tra xong, vui lòng chờ vài giây rồi thử lại.",
  failed: "Không thể hoàn tất thao tác. Vui lòng thử lại.",
};

/**
 * Server Actions are public endpoints. Session + workspace membership are re-checked (foreign workspace -> 404); the HUB
 * grant itself is enforced by RLS/RPC in the database for every call, never by this UI layer.
 */
async function scope(workspaceId: string, hubId: string) {
  const { workspace, user } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubId}/channels`);
  const hub = uuidSchema.safeParse(hubId);
  return hub.success ? { ws: workspace.id, hub: hub.data, user: user.id } : null;
}
const result = (ws: string, hub: string, e?: ChannelWriteError, message?: string): ChannelActionState => {
  if (e) return { error: MESSAGES[e] };
  revalidatePath(`/w/${ws}/hubs/${hub}/channels`);
  return { ok: true, message };
};
const bad = (msg: string): ChannelActionState => ({ error: msg });

export async function createChannelAction(workspaceId: string, hubId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return bad(MESSAGES.not_found);
  const parsed = channelCreateSchema.safeParse({ platform: fd.get("platform"), name: fd.get("name") ?? "", targetRef: fd.get("targetRef") ?? "" });
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  // FB2: Facebook Pages come only from "Kết nối Facebook" (verified token); no hand-typed Page id + pasted token.
  if (parsed.data.platform === "facebook") return bad("Thêm Facebook Page bằng nút \"Kết nối Facebook\".");
  const r = await createChannel(s.ws, s.hub, parsed.data);
  return result(s.ws, s.hub, r.error, "Đã thêm kênh (đang tắt, chưa có token).");
}

export async function renameChannelAction(workspaceId: string, hubId: string, channelId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success) return bad(MESSAGES.not_found);
  const parsed = channelRenameSchema.safeParse({ name: fd.get("name") ?? "" });
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  return result(s.ws, s.hub, (await renameChannel(s.ws, s.hub, id.data, parsed.data.name)).error);
}

/** The token is read from the form, encrypted on the server and never returned, logged or placed in a URL. */
export async function saveCredentialAction(workspaceId: string, hubId: string, channelId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success) return bad(MESSAGES.not_found);
  const parsed = credentialTokenSchema.safeParse(fd.get("token") ?? "");
  if (!parsed.success) return bad("Token không hợp lệ.");
  return result(s.ws, s.hub, (await saveChannelCredential(s.ws, s.hub, id.data, parsed.data)).error, "Đã lưu token (mã hóa, không thể xem lại).");
}

export async function revokeCredentialAction(workspaceId: string, hubId: string, channelId: string): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success) return bad(MESSAGES.not_found);
  return result(s.ws, s.hub, (await revokeChannelCredential(s.ws, s.hub, id.data)).error, "Đã thu hồi token.");
}

const HEALTH_TEXT: Record<string, string> = {
  unauthorized: "Token không được chấp nhận.", target_not_found: "Không tìm thấy kênh/Page với ID này.", target_forbidden: "Bot chưa có quyền đọc kênh này.",
  rate_limited: "Nền tảng đang giới hạn tốc độ.", network_error: "Không kết nối được tới nền tảng.", platform_error: "Nền tảng báo lỗi.",
  unexpected_response: "Phản hồi không như mong đợi.", invalid_credential: "Token hoặc ID kênh sai định dạng.", publish_not_permitted: "Bot chưa có quyền đăng ở kênh này.",
};
export async function healthCheckAction(workspaceId: string, hubId: string, channelId: string): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success) return bad(MESSAGES.not_found);
  const r = await runChannelHealthCheck(s.ws, s.hub, id.data);
  if (r.error) return bad(MESSAGES[r.error]);
  revalidatePath(`/w/${s.ws}/hubs/${s.hub}/channels`);
  const h = r.result;
  return { ok: true, message: h?.code ? HEALTH_TEXT[h.code] ?? "Kiểm tra chưa đạt." : "Đã kiểm tra: đọc được danh tính và kênh (không gửi bài)." };
}

export async function bulkChannelsAction(workspaceId: string, hubId: string, ids: string[], status: "active" | "archived"): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return bad(MESSAGES.not_found);
  const parsed = bulkIdsSchema.safeParse(ids);
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  const r = await setChannelsStatus(s.ws, s.hub, parsed.data, status);
  return result(s.ws, s.hub, r.error, `Đã cập nhật ${r.count ?? 0} kênh.`);
}

export async function createGroupAction(workspaceId: string, hubId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return bad(MESSAGES.not_found);
  const parsed = groupCreateSchema.safeParse({ name: fd.get("name") ?? "", platform: fd.get("platform") ?? "", brand: fd.get("brand") ?? "" });
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  return result(s.ws, s.hub, (await createGroup(s.ws, s.hub, parsed.data)).error, "Đã tạo nhóm.");
}

export async function renameGroupAction(workspaceId: string, hubId: string, groupId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const g = uuidSchema.safeParse(groupId);
  if (!s || !g.success) return bad(MESSAGES.not_found);
  const parsed = channelRenameSchema.safeParse({ name: fd.get("name") ?? "" });
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  return result(s.ws, s.hub, (await renameGroup(s.ws, s.hub, g.data, parsed.data.name)).error, "Đã đổi tên nhóm.");
}

export async function groupStatusAction(workspaceId: string, hubId: string, groupId: string, status: "active" | "archived"): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const g = uuidSchema.safeParse(groupId);
  if (!s || !g.success || (status !== "active" && status !== "archived")) return bad(MESSAGES.not_found);
  return result(s.ws, s.hub, (await setGroupStatus(s.ws, s.hub, g.data, status)).error, status === "archived" ? "Đã lưu trữ nhóm." : "Đã khôi phục nhóm.");
}

export async function groupMembersAction(workspaceId: string, hubId: string, groupId: string, ids: string[], action: "add" | "remove"): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const g = uuidSchema.safeParse(groupId);
  if (!s || !g.success) return bad(MESSAGES.not_found);
  const parsed = bulkIdsSchema.safeParse(ids);
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  const r = await changeGroupMembers(s.ws, s.hub, g.data, parsed.data, action);
  return result(s.ws, s.hub, r.error, `Đã cập nhật ${r.count ?? 0} kênh trong nhóm.`);
}

export async function grantAccessAction(workspaceId: string, hubId: string, userId: string, role: "viewer" | "manager"): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const u = uuidSchema.safeParse(userId);
  if (!s || !u.success || (role !== "viewer" && role !== "manager")) return bad(MESSAGES.invalid);
  return result(s.ws, s.hub, (await grantHubMember(s.ws, s.hub, u.data, role)).error, "Đã cấp quyền.");
}

export async function revokeAccessAction(workspaceId: string, hubId: string, userId: string): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const u = uuidSchema.safeParse(userId);
  if (!s || !u.success) return bad(MESSAGES.invalid);
  return result(s.ws, s.hub, (await revokeHubMember(s.ws, s.hub, u.data)).error, "Đã thu hồi quyền.");
}

const ENABLE_MESSAGES: Record<ChannelEnableCode, string> = {
  channel_ineligible: "Kênh chưa đủ điều kiện gửi: cần đang hoạt động, có token và HUB đang hoạt động.",
  channel_failing: "Kênh đang bị đánh dấu lỗi. Hãy sửa token hoặc quyền đăng, kiểm tra kết nối lại rồi bật.",
  route_not_dynamic: "Tuyến gửi của HUB chưa chuyển sang Social Channel (trang Auto Post).",
  fanout_cap_reached: "Đã đạt giới hạn số kênh bật trong HUB. Tắt bớt kênh hoặc tăng giới hạn.",
  facebook_app_review_pending: "Facebook chưa qua App Review nên chưa bật gửi được. Kênh vẫn được giữ, bật lại sau khi App Review được duyệt.",
};
/** Multi-channel (#203): Owner-only send switch of one channel; the database enforces Owner, cap, eligibility and route. */
export async function channelEnabledAction(workspaceId: string, hubId: string, channelId: string, enabled: boolean): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success || typeof enabled !== "boolean") return bad(MESSAGES.not_found);
  const r = await setChannelEnabled(s.ws, id.data, enabled);
  if (r.code) return bad(ENABLE_MESSAGES[r.code] ?? MESSAGES.failed);
  return result(s.ws, s.hub, r.error, enabled ? "Đã bật gửi cho kênh." : "Đã tắt gửi cho kênh.");
}
/** Owner-only cap of enabled channels per HUB (applies to every HUB of the workspace). */
export async function fanoutCapAction(workspaceId: string, hubId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return bad(MESSAGES.not_found);
  const parsed = fanoutCapSchema.safeParse(fd.get("cap") ?? "");
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  const r = await setFanoutCap(s.ws, parsed.data);
  return result(s.ws, s.hub, r.error, `Đã đổi giới hạn từ ${r.previous ?? "?"} thành ${parsed.data} kênh bật mỗi HUB.`);
}
/** Owner-only Meta App Review flag of the workspace (Facebook channels can be enabled only when approved). */
export async function facebookReviewAction(workspaceId: string, hubId: string, approved: boolean): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId);
  if (!s || typeof approved !== "boolean") return bad(MESSAGES.not_found);
  const r = await setFacebookAppReview(s.ws, approved);
  if (r.code) return bad("Còn kênh Facebook đang bật gửi. Tắt các kênh đó trước rồi mới bỏ xác nhận App Review.");
  return result(s.ws, s.hub, r.error, approved ? "Đã xác nhận App Review: có thể bật gửi kênh Facebook." : "Đã bỏ xác nhận App Review: kênh Facebook không bật gửi được nữa.");
}

/**
 * Facebook Connect (FB2) "Thêm vào HUB": only Pages of the caller's own pending session that were verified eligible. A new
 * Page becomes a channel (sending OFF); an existing active channel of the same Page keeps its id and gets the new token.
 * Each stored token is marked publish-verified (the Graph check at connect time). The session is consumed at the end.
 */
export async function addFacebookPagesAction(workspaceId: string, hubId: string, sessionId: string, _prev: ChannelActionState, fd: FormData): Promise<ChannelActionState> {
  const s = await scope(workspaceId, hubId); const sid = uuidSchema.safeParse(sessionId);
  if (!s || !sid.success) return bad(MESSAGES.not_found);
  const ids = facebookPageIdsSchema.safeParse(fd.getAll("pageId"));
  if (!ids.success) return bad(ids.error.issues[0]?.message ?? MESSAGES.invalid);
  const session = await readFacebookConnectSession(s.ws, s.hub, sid.data);
  if (!session) return bad("Phiên kết nối đã hết hạn. Bấm \"Kết nối Facebook\" để làm lại.");
  let tokens: Record<string, unknown>;
  try {
    tokens = JSON.parse(decryptCredential(session.ciphertext, { purpose: "fbconnect", workspaceId: s.ws, hubId: s.hub, userId: s.user })) as Record<string, unknown>;
  } catch (e) {
    return bad(e instanceof CredentialKeyError ? MESSAGES.key_missing : MESSAGES.failed);
  }
  const existing = await facebookChannelsByPage(s.ws, s.hub);
  if (!existing) return bad(MESSAGES.failed);
  let added = 0, updated = 0, skipped = 0;
  for (const pageId of ids.data) {
    const page = session.pages.find((p) => p.page_id === pageId && p.eligible);
    const token = tokens[pageId];
    const known = existing.get(pageId);
    if (!page || typeof token !== "string" || known?.status === "archived") { skipped += 1; continue; }
    let channelId = known?.id;
    if (!channelId) {
      const created = await createChannel(s.ws, s.hub, { platform: "facebook", name: page.name.slice(0, 100).trim() || `Facebook Page ${pageId}`, targetRef: pageId });
      if (!created.id) { skipped += 1; continue; }
      channelId = created.id;
    }
    const saved = await saveChannelCredential(s.ws, s.hub, channelId, token);
    if (saved.error || !saved.version || (await recordFacebookPublishVerified(s.ws, s.hub, channelId, saved.version)).error) { skipped += 1; continue; }
    if (known) updated += 1; else added += 1;
  }
  // Keep the session when something was skipped, so the user can retry the rest without a new Facebook round trip (it expires anyway).
  if (skipped === 0) await consumeFacebookConnectSession(s.ws, s.hub, sid.data);
  return result(s.ws, s.hub, undefined,
    `Đã thêm ${added} kênh mới (đang tắt gửi), cập nhật token ${updated} kênh${skipped ? `, bỏ qua ${skipped} Page (có thể thử lại)` : ""}.`);
}
