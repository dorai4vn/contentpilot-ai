"use server";

import { revalidatePath } from "next/cache";

import { assignBrand, createProfile, currentRules, getProfile, restoreDefaults, saveRevision, setHubEditorialDisabled, setProfileStatus, toggleRule, type ProfileWriteError } from "@/lib/content-profiles/queries";
import { FIELD_KEYS, type FieldKey, type ProfileRules } from "@/lib/content-profiles/types";
import { brandKeySchema, createProfileSchema, parseFieldInput } from "@/lib/validation/content-profiles";
import { uuidSchema } from "@/lib/validation/content";

import { loadWorkspace } from "../../../../_lib/load";

export type ProfileActionState = { error?: string; ok?: boolean; message?: string };

const MESSAGES: Record<ProfileWriteError, string> = {
  forbidden: "Bạn không có quyền thực hiện thao tác này (một số thao tác chỉ dành cho Owner).",
  not_found: "Không tìm thấy mục được chọn trong HUB này.",
  duplicate: "Đối tượng này đã có hồ sơ.",
  invalid: "Dữ liệu không hợp lệ, hoặc hồ sơ/kênh liên quan đã lưu trữ.",
  limit: "Đã đạt giới hạn hồ sơ của HUB.",
  conflict: "Hồ sơ đã được người khác thay đổi. Hãy tải lại trang rồi thử lại.",
  failed: "Không thể hoàn tất thao tác. Vui lòng thử lại.",
};

/** Server Actions are public endpoints: session + workspace are re-checked; the HUB role is enforced by RLS/RPC in the database. */
async function scope(workspaceId: string, hubId: string) {
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubId}/profiles`);
  const hub = uuidSchema.safeParse(hubId);
  return hub.success ? { ws: workspace.id, hub: hub.data } : null;
}
const done = (ws: string, hub: string, e?: ProfileWriteError, message?: string): ProfileActionState => {
  if (e) return { error: MESSAGES[e] };
  revalidatePath(`/w/${ws}/hubs/${hub}/profiles`);
  return { ok: true, message };
};
const bad = (msg: string): ProfileActionState => ({ error: msg });
const notFound = bad(MESSAGES.not_found);

export async function createProfileAction(workspaceId: string, hubId: string, _p: ProfileActionState, fd: FormData): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return notFound;
  const str = (k: string) => { const v = fd.get(k); return typeof v === "string" && v.trim() ? v.trim() : null; };
  const parsed = createProfileSchema.safeParse({ scope: str("scope"), platform: str("platform"), brandKey: str("brandKey"), channelId: str("channelId"), name: str("name") ?? "", usePreset: fd.get("usePreset") === "on" });
  if (!parsed.success) return bad(parsed.error.issues[0]?.message ?? MESSAGES.invalid);
  const r = await createProfile(s.ws, s.hub, parsed.data);
  return done(s.ws, s.hub, r.error, "Đã tạo hồ sơ (cấu hình, chưa ảnh hưởng việc đăng bài).");
}

/**
 * Ordinary edit. The server rebuilds the rules from the CURRENT revision and replaces only the submitted VALUES: the mandatory/enabled flags
 * and Owner-locked entries are never taken from the browser. (The database enforces the same rules independently.)
 */
export async function saveProfileAction(workspaceId: string, hubId: string, profileId: string, expected: number, _p: ProfileActionState, fd: FormData): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(profileId);
  if (!s || !id.success) return notFound;
  const profile = await getProfile(s.ws, s.hub, id.data);
  if (!profile) return notFound;
  if (profile.currentRevision !== expected) return bad(MESSAGES.conflict);
  const prev = await currentRules(s.ws, s.hub, profile);
  if (!prev) return bad(MESSAGES.failed);
  const fields: Record<string, unknown> = { ...prev.fields };
  for (const key of FIELD_KEYS) {
    const raw = fd.get(`f_${key}`);
    if (typeof raw !== "string") continue; // field not rendered/locked in the form
    const existing = prev.fields[key];
    if (existing && (existing.mandatory || !existing.enabled)) continue; // Owner-controlled: never rewritten here
    const p = parseFieldInput(key as FieldKey, raw);
    if (!p.ok) return bad(`Giá trị không hợp lệ cho "${key}".`);
    if (p.value === null) delete fields[key];
    else fields[key] = { value: p.value, mandatory: false, enabled: true };
  }
  const rules = { ...prev, fields } as ProfileRules;
  const r = await saveRevision(s.ws, s.hub, id.data, expected, rules);
  return done(s.ws, s.hub, r.error, "Đã lưu thành revision mới.");
}

export async function toggleRuleAction(workspaceId: string, hubId: string, profileId: string, expected: number, field: string, kind: "enabled" | "mandatory", on: boolean): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(profileId);
  if (!s || !id.success || !(FIELD_KEYS as readonly string[]).includes(field)) return notFound;
  const r = await toggleRule(s.ws, s.hub, id.data, expected, field, kind, on);
  return done(s.ws, s.hub, r.error, "Đã cập nhật quy tắc biên tập (revision mới).");
}

/** "Disable ALL editorial rules" needs an explicit confirmation field; re-enabling needs none. System rules are not affected. */
export async function hubEditorialAction(workspaceId: string, hubId: string, expected: number, disabled: boolean, _p: ProfileActionState, fd: FormData): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); if (!s) return notFound;
  if (disabled && fd.get("confirm") !== "on") return bad("Hãy đánh dấu xác nhận trước khi tắt tất cả quy tắc biên tập.");
  const r = await setHubEditorialDisabled(s.ws, s.hub, expected, disabled);
  return done(s.ws, s.hub, r.error, disabled ? "Đã tắt tất cả quy tắc biên tập của HUB (quy tắc hệ thống vẫn áp dụng)." : "Đã bật lại quy tắc biên tập theo trạng thái từng rule.");
}

export async function restoreDefaultsAction(workspaceId: string, hubId: string, profileId: string, expected: number, _p: ProfileActionState, fd: FormData): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(profileId);
  if (!s || !id.success) return notFound;
  if (fd.get("confirm") !== "on") return bad("Hãy đánh dấu xác nhận trước khi khôi phục mặc định.");
  const r = await restoreDefaults(s.ws, s.hub, id.data, expected);
  return done(s.ws, s.hub, r.error, "Đã khôi phục mặc định (revision mới; lịch sử được giữ).");
}

export async function profileStatusAction(workspaceId: string, hubId: string, profileId: string, status: "active" | "archived"): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(profileId);
  if (!s || !id.success) return notFound;
  return done(s.ws, s.hub, (await setProfileStatus(s.ws, s.hub, id.data, status)).error, status === "archived" ? "Đã lưu trữ hồ sơ." : "Đã khôi phục hồ sơ.");
}

export async function assignBrandAction(workspaceId: string, hubId: string, channelId: string, _p: ProfileActionState, fd: FormData): Promise<ProfileActionState> {
  const s = await scope(workspaceId, hubId); const id = uuidSchema.safeParse(channelId);
  if (!s || !id.success) return notFound;
  const raw = String(fd.get("brandKey") ?? "").trim();
  let brand: string | null = null;
  if (raw) { const p = brandKeySchema.safeParse(raw); if (!p.success) return bad(p.error.issues[0]?.message ?? MESSAGES.invalid); brand = p.data; }
  return done(s.ws, s.hub, (await assignBrand(s.ws, s.hub, id.data, brand)).error, brand ? "Đã gán brand cho kênh." : "Đã bỏ brand của kênh.");
}
