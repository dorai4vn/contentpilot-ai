"use client";

import { Lock } from "lucide-react";
import Link from "next/link";
import { useActionState, useState } from "react";

import { Badge, buttonClass, inputClass } from "@/app/w/_components/ui";
import type { ContentProfile } from "@/lib/content-profiles/queries";
import { CTA_MODES, EMOJI_MODES, FORMATS, HOOKS, TONES, type FieldKey, type ProfileRules } from "@/lib/content-profiles/types";
import type { Platform } from "@/lib/validation/channels";

import {
  assignBrandAction, createProfileAction, hubEditorialAction, profileStatusAction, restoreDefaultsAction, saveProfileAction, toggleRuleAction, type ProfileActionState,
} from "./actions";

export const FIELD_LABELS: Record<FieldKey, string> = {
  language: "Ngôn ngữ (vd. vi)", audience: "Khán giả", tone: "Giọng điệu", hook: "Kiểu mở bài", target_length: "Độ dài mục tiêu (không phải giới hạn cứng)", format: "Định dạng",
  emoji: "Emoji", hashtags_max: "Số hashtag tối đa", cta: "Lời kêu gọi (CTA)", preferred_terms: "Thuật ngữ ưu tiên (phân tách bằng dấu phẩy)", avoided_terms: "Thuật ngữ tránh (phân tách bằng dấu phẩy)",
};
const ENUMS: Partial<Record<FieldKey, readonly string[]>> = { tone: TONES, hook: HOOKS, format: FORMATS, emoji: EMOJI_MODES, cta: CTA_MODES };
const ORDER = Object.keys(FIELD_LABELS) as FieldKey[];

function Msg({ state }: { state: ProfileActionState }) {
  if (state.error) return <p role="alert" className="text-xs text-red-600 [overflow-wrap:anywhere]">{state.error}</p>;
  if (state.message) return <p role="status" className="text-xs text-emerald-700 [overflow-wrap:anywhere]">{state.message}</p>;
  return null;
}
const show = (v: unknown) => (Array.isArray(v) ? v.join(", ") : v == null ? "" : String(v));

export function CreateProfileForm({ workspaceId, hubId, isOwner, channels, initialScope }: {
  workspaceId: string; hubId: string; isOwner: boolean; channels: { id: string; name: string; platform: Platform }[]; initialScope: ContentProfile["scope"];
}) {
  const [scope, setScope] = useState<ContentProfile["scope"]>(initialScope);
  const [state, action, pending] = useActionState<ProfileActionState, FormData>((p, fd) => createProfileAction(workspaceId, hubId, p, fd), {});
  return (
    <form action={action} className="space-y-3" data-testid="profile-create-form" key={state.ok ? "done" : "form"}>
      <div className="grid gap-3 sm:grid-cols-3">
        <label className="block"><span className="text-xs font-medium text-slate-500">Phạm vi</span>
          <select name="scope" value={scope} onChange={(e) => setScope(e.target.value as ContentProfile["scope"])} className={`${inputClass} mt-1`} disabled={pending}>
            {isOwner ? <option value="hub">HUB (chung)</option> : null}<option value="platform">Platform</option><option value="brand">Brand</option><option value="channel">Channel</option>
          </select></label>
        {scope === "platform" ? (
          <label className="block"><span className="text-xs font-medium text-slate-500">Nền tảng</span>
            <select name="platform" className={`${inputClass} mt-1`} disabled={pending}><option value="telegram">Telegram</option><option value="discord">Discord</option><option value="facebook">Facebook Page</option></select></label>
        ) : null}
        {scope === "brand" ? (
          <label className="block"><span className="text-xs font-medium text-slate-500">Brand (khóa)</span>
            <input name="brandKey" required maxLength={40} className={`${inputClass} mt-1`} placeholder="vd. acme-football" disabled={pending} /></label>
        ) : null}
        {scope === "channel" ? (
          <label className="block"><span className="text-xs font-medium text-slate-500">Kênh</span>
            <select name="channelId" required className={`${inputClass} mt-1`} disabled={pending}>
              {channels.map((c) => <option key={c.id} value={c.id}>{c.name} ({c.platform})</option>)}</select></label>
        ) : null}
        <label className="block"><span className="text-xs font-medium text-slate-500">Tên hồ sơ</span>
          <input name="name" required maxLength={100} className={`${inputClass} mt-1`} disabled={pending} /></label>
      </div>
      {scope === "platform" ? <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="usePreset" defaultChecked /> Dùng preset biên tập đề xuất của nền tảng (giá trị mặc định đề xuất, không phải bắt buộc của nền tảng)</label> : null}
      <Msg state={state} />
      <button type="submit" disabled={pending} className={buttonClass.primary} data-testid="profile-create-submit">{pending ? "Đang tạo…" : "Tạo hồ sơ"}</button>
    </form>
  );
}

export function ProfileEditor({ workspaceId, hubId, profile, rules, canEdit, isOwner }: {
  workspaceId: string; hubId: string; profile: ContentProfile; rules: ProfileRules; canEdit: boolean; isOwner: boolean;
}) {
  const [state, action, pending] = useActionState<ProfileActionState, FormData>((p, fd) => saveProfileAction(workspaceId, hubId, profile.id, profile.currentRevision, p, fd), {});
  const [toggleState, setToggleState] = useState<ProfileActionState>({});
  const [restoreState, restoreAction, restoring] = useActionState<ProfileActionState, FormData>((p, fd) => restoreDefaultsAction(workspaceId, hubId, profile.id, profile.currentRevision, p, fd), {});
  const archived = profile.status === "archived";
  const editable = canEdit && !archived;
  return (
    <div className="space-y-4" data-testid="profile-editor">
      <form action={action} className="space-y-3" key={`${profile.id}-${profile.currentRevision}`}>
        <div className="grid gap-3 sm:grid-cols-2">
          {ORDER.map((key) => {
            const entry = rules.fields[key];
            const locked = !!entry && (entry.mandatory || !entry.enabled);
            const options = ENUMS[key];
            const name = `f_${key}`;
            const disabled = !editable || locked || pending;
            return (
              <div key={key} className="space-y-1" data-testid={`rule-${key}`}>
                <label className="flex flex-wrap items-center gap-1.5 text-xs font-medium text-slate-500" htmlFor={name}>
                  {FIELD_LABELS[key]}
                  {entry?.mandatory ? <Badge tone="indigo"><Lock size={11} aria-hidden /> Bắt buộc (Owner)</Badge> : null}
                  {entry && !entry.enabled ? <Badge tone="amber">Đã tắt (Owner)</Badge> : null}
                </label>
                {options ? (
                  <select id={name} name={disabled ? undefined : name} defaultValue={show(entry?.value)} disabled={disabled} className={inputClass}>
                    <option value="">— không đặt —</option>{options.map((o) => <option key={o} value={o}>{o}</option>)}
                  </select>
                ) : (
                  <input id={name} name={disabled ? undefined : name} defaultValue={show(entry?.value)} disabled={disabled} className={inputClass}
                    inputMode={key === "target_length" || key === "hashtags_max" ? "numeric" : undefined} maxLength={key === "audience" ? 200 : 400} />
                )}
                {isOwner && entry ? (
                  <div className="flex flex-wrap gap-2 pt-0.5">
                    <button type="button" className={buttonClass.secondary} data-testid={`toggle-enabled-${key}`} disabled={archived}
                      onClick={async () => setToggleState(await toggleRuleAction(workspaceId, hubId, profile.id, profile.currentRevision, key, "enabled", !entry.enabled))}>
                      {entry.enabled ? "Tắt rule" : "Bật rule"}</button>
                    <button type="button" className={buttonClass.secondary} data-testid={`toggle-mandatory-${key}`} disabled={archived}
                      onClick={async () => setToggleState(await toggleRuleAction(workspaceId, hubId, profile.id, profile.currentRevision, key, "mandatory", !entry.mandatory))}>
                      {entry.mandatory ? "Bỏ bắt buộc" : "Đặt bắt buộc"}</button>
                  </div>
                ) : null}
              </div>
            );
          })}
        </div>
        <Msg state={state} /><Msg state={toggleState} />
        {editable ? <button type="submit" disabled={pending} className={buttonClass.primary} data-testid="profile-save">{pending ? "Đang lưu…" : "Lưu revision mới"}</button>
          : <p className="text-xs text-slate-500" data-testid="profile-readonly">{archived ? "Hồ sơ đã lưu trữ." : "Bạn chỉ có quyền xem hồ sơ này."}</p>}
      </form>
      {isOwner && !archived ? (
        <form action={restoreAction} className="flex flex-wrap items-center gap-3 border-t border-slate-200 pt-3" data-testid="restore-form">
          <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="confirm" /> Xác nhận: tạo revision mới với giá trị preset mặc định (xóa mandatory/tắt rule của revision hiện tại; lịch sử giữ nguyên)</label>
          <button type="submit" disabled={restoring} className={buttonClass.secondary} data-testid="restore-submit">{restoring ? "Đang khôi phục…" : "Khôi phục mặc định"}</button>
          <Msg state={restoreState} />
        </form>
      ) : null}
      {canEdit && (isOwner || profile.scope !== "hub") ? <ArchiveButton workspaceId={workspaceId} hubId={hubId} profile={profile} /> : null}
    </div>
  );
}

function ArchiveButton({ workspaceId, hubId, profile }: { workspaceId: string; hubId: string; profile: ContentProfile }) {
  const [state, setState] = useState<ProfileActionState>({});
  const archived = profile.status === "archived";
  return (
    <div className="flex items-center gap-3">
      <button type="button" className={buttonClass.secondary} data-testid="profile-status-toggle"
        onClick={async () => setState(await profileStatusAction(workspaceId, hubId, profile.id, archived ? "active" : "archived"))}>{archived ? "Khôi phục hồ sơ" : "Lưu trữ hồ sơ"}</button>
      <Msg state={state} />
    </div>
  );
}

/** Owner-only master switch with explicit confirmation to disable. Never touches system rules. */
export function HubEditorialSwitch({ workspaceId, hubId, disabled, expected }: { workspaceId: string; hubId: string; disabled: boolean; expected: number }) {
  const [state, action, pending] = useActionState<ProfileActionState, FormData>((p, fd) => hubEditorialAction(workspaceId, hubId, expected, !disabled, p, fd), {});
  return (
    <form action={action} className="space-y-2" data-testid="hub-editorial-switch">
      <p className="text-sm text-slate-700 dark:text-slate-200">
        Trạng thái: <strong data-testid="hub-editorial-state">{disabled ? "TẤT CẢ quy tắc biên tập đang TẮT" : "Quy tắc biên tập đang bật theo từng rule"}</strong>.
        Công tắc này chỉ ảnh hưởng quy tắc biên tập của mọi scope trong HUB; trạng thái từng rule được giữ nguyên để bật lại. Quy tắc hệ thống (giới hạn kỹ thuật, an toàn, Emergency Stop, dedup, duyệt…) luôn áp dụng.
      </p>
      {!disabled ? <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="confirm" data-testid="hub-editorial-confirm" /> Tôi hiểu: mọi quy tắc biên tập (kể cả bắt buộc) của HUB sẽ không còn hiệu lực trong hồ sơ hiệu lực.</label> : null}
      <Msg state={state} />
      <button type="submit" disabled={pending} className={disabled ? buttonClass.primary : buttonClass.secondary} data-testid="hub-editorial-submit">
        {pending ? "Đang cập nhật…" : disabled ? "Bật lại quy tắc biên tập" : "Tắt TẤT CẢ quy tắc biên tập"}</button>
    </form>
  );
}

export function BrandForm({ workspaceId, hubId, channelId, current, canEdit }: { workspaceId: string; hubId: string; channelId: string; current: string | null; canEdit: boolean }) {
  const [state, action, pending] = useActionState<ProfileActionState, FormData>((p, fd) => assignBrandAction(workspaceId, hubId, channelId, p, fd), {});
  if (!canEdit) return <span className="text-xs text-slate-500">{current ?? "—"}</span>;
  return (
    <form action={action} className="flex flex-wrap items-center gap-2" data-testid={`brand-form-${channelId}`}>
      <input name="brandKey" defaultValue={current ?? ""} maxLength={40} aria-label="Brand của kênh" placeholder="(chưa gán)" className={`${inputClass} max-w-[12rem]`} disabled={pending} />
      <button type="submit" disabled={pending} className={buttonClass.secondary}>Gán</button>
      <Msg state={state} />
    </form>
  );
}

export function ScopeLink({ href, active, children }: { href: string; active: boolean; children: React.ReactNode }) {
  return <Link href={href} aria-current={active ? "page" : undefined} className={`rounded-md px-3 py-1.5 text-sm font-medium ${active ? "bg-indigo-600 text-white" : "bg-slate-100 text-slate-700 hover:bg-slate-200"}`}>{children}</Link>;
}
