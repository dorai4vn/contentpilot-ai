"use client";

import Link from "next/link";
import { useActionState, useState } from "react";

import { Badge, buttonClass, inputClass } from "@/app/w/_components/ui";

import { archiveHubAction, createHubAction, updateHubAction, type HubActionState } from "./hub-actions";

export type HubRow = { id: string; name: string; slug: string; description: string | null; status: "active" | "archived"; inert: boolean };

/** Display copy of the legacy Football HUB. Presentation only: the stored name/description are never overwritten. */
export const FOOTBALL_HUB_TITLE = "Football HUB";
export const FOOTBALL_HUB_DESCRIPTION = "Quản lý và đăng tải tin tức bóng đá.";
export const hubDisplayName = (hub: Pick<HubRow, "name" | "inert">) => (hub.inert ? hub.name : FOOTBALL_HUB_TITLE);
export const hubDisplayDescription = (hub: Pick<HubRow, "description" | "inert">) => (hub.inert ? hub.description : FOOTBALL_HUB_DESCRIPTION);

/** "HUB active" and "Auto Post" are two different things: the second is only claimed for HUBs that cannot run it. */
export function hubStateLabel(hub: Pick<HubRow, "status" | "inert">): { label: string; tone: "emerald" | "neutral" | "indigo" } {
  return hub.status === "archived" ? { label: "Đã lưu trữ", tone: "neutral" } : { label: "HUB đang hoạt động", tone: "emerald" };
}

function CreateHubForm({ workspaceId }: { workspaceId: string }) {
  const [state, action, pending] = useActionState<HubActionState, FormData>(
    (prev, fd) => createHubAction(workspaceId, prev, fd), {});
  return (
    <form action={action} className="space-y-3" data-testid="hub-create-form" key={state.ok ? "done" : "form"}>
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="block"><span className="text-xs font-medium text-slate-500">Tên HUB</span>
          <input name="name" required maxLength={100} disabled={pending} className={`${inputClass} mt-1`} placeholder="Ví dụ: eSports, Showbiz, Phim ảnh" /></label>
        <label className="block"><span className="text-xs font-medium text-slate-500">Mã định danh (tuỳ chọn)</span>
          <input name="slug" maxLength={40} disabled={pending} className={`${inputClass} mt-1`} placeholder="Tự động tạo từ tên HUB" /></label>
      </div>
      <label className="block"><span className="text-xs font-medium text-slate-500">Mô tả (tuỳ chọn)</span>
        <input name="description" maxLength={1000} disabled={pending} className={`${inputClass} mt-1`} placeholder="Mô tả chủ đề và định hướng nội dung" /></label>
      {state.error ? <p role="alert" className="text-xs text-red-600" data-testid="hub-create-error">{state.error}</p> : null}
      {state.ok ? <p role="status" className="text-xs text-emerald-700">Đã tạo HUB.</p> : null}
      <button type="submit" disabled={pending} className={buttonClass.primary}>{pending ? "Đang tạo…" : "Tạo HUB"}</button>
    </form>
  );
}

function HubItem({ workspaceId, hub, canManage }: { workspaceId: string; hub: HubRow; canManage: boolean }) {
  const [editing, setEditing] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [error, setError] = useState<string | undefined>();
  const [pending, setPending] = useState(false);
  const [state, action, savePending] = useActionState<HubActionState, FormData>(async (prev, fd) => {
    const result = await updateHubAction(workspaceId, hub.id, prev, fd);
    if (result.ok) setEditing(false);
    return result;
  }, {});
  const status = hubStateLabel(hub);
  const title = hubDisplayName(hub);
  const blurb = hubDisplayDescription(hub);
  const href = hub.inert ? `/w/${workspaceId}/hubs/${hub.id}` : `/w/${workspaceId}/news`;

  async function archive() {
    setPending(true);
    const result = await archiveHubAction(workspaceId, hub.id);
    setPending(false);
    if (result.error) setError(result.error); else setConfirming(false);
  }

  return (
    <li className="min-w-0 py-3" data-testid="hub-item" data-hub-id={hub.id}>
      {editing ? (
        <form action={action} className="space-y-2" data-testid="hub-edit-form">
          <input name="name" required maxLength={100} defaultValue={hub.name} disabled={savePending} aria-label="Tên HUB" className={inputClass} />
          <input name="description" maxLength={1000} defaultValue={hub.description ?? ""} disabled={savePending} aria-label="Mô tả HUB" className={inputClass} />
          {state.error ? <p role="alert" className="text-xs text-red-600">{state.error}</p> : null}
          <div className="flex gap-2">
            <button type="submit" disabled={savePending} className={buttonClass.primary}>{savePending ? "Đang lưu…" : "Lưu"}</button>
            <button type="button" disabled={savePending} className={buttonClass.secondary} onClick={() => setEditing(false)}>Hủy</button>
          </div>
        </form>
      ) : (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
          <div className="min-w-0">
            <p className="flex flex-wrap items-center gap-2 text-sm font-semibold text-slate-900">
              {hub.status === "archived" ? <span className="min-w-0 [overflow-wrap:anywhere]">{title}</span> : <Link href={href} className="min-w-0 hover:underline [overflow-wrap:anywhere]">{title}</Link>}
              <Badge tone={status.tone}>{status.label}</Badge>
              {hub.status === "active" && hub.inert ? <Badge tone="neutral">Auto Post: chưa bật</Badge> : null}
            </p>
            {blurb ? <p className="text-xs text-slate-500 [overflow-wrap:anywhere]" data-testid="hub-description">{blurb}</p> : null}
          </div>
          {canManage && hub.status === "active" ? (
            <div className="flex flex-none flex-wrap gap-2">
              <Link href={`/w/${workspaceId}/hubs/${hub.id}/channels`} className={buttonClass.secondary} data-testid="hub-channels-link">Kênh</Link>
              {hub.inert ? <button type="button" className={buttonClass.secondary} data-testid="hub-edit" onClick={() => setEditing(true)}>Sửa</button> : null}
              {hub.inert ? <button type="button" className={buttonClass.danger} data-testid="hub-archive" onClick={() => setConfirming(true)}>Lưu trữ</button> : null}
            </div>
          ) : null}
        </div>
      )}
      {confirming ? (
        <div role="alertdialog" aria-label="Xác nhận lưu trữ HUB" className="mt-2 rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900" data-testid="hub-archive-confirm">
          <p className="[overflow-wrap:anywhere]">Lưu trữ HUB “{hub.name}”? Dữ liệu được giữ nguyên và không bị xóa; HUB sẽ không nhận thao tác mới.</p>
          <div className="mt-2 flex gap-2">
            <button type="button" disabled={pending} className={buttonClass.warning} onClick={archive}>{pending ? "Đang lưu trữ…" : "Xác nhận lưu trữ"}</button>
            <button type="button" disabled={pending} className={buttonClass.secondary} onClick={() => setConfirming(false)}>Hủy</button>
          </div>
        </div>
      ) : null}
      {error ? <p role="alert" className="mt-1 text-xs text-red-600">{error}</p> : null}
    </li>
  );
}

export function HubManagement({ workspaceId, hubs, canManage }: { workspaceId: string; hubs: HubRow[]; canManage: boolean }) {
  return (
    <div className="space-y-4" data-testid="hub-management">
      <div className="space-y-2 leading-[1.5]">
        <h2 className="text-base font-semibold text-slate-900">Quản lý HUB</h2>
        <p className="text-xs text-slate-500">Tạo và quản lý các HUB nội dung theo từng chủ đề.</p>
        <p className="text-xs text-slate-500" data-testid="hub-new-note">HUB mới chưa được cấu hình kênh và đăng bài tự động.</p>
        <p className="text-xs text-slate-500" data-testid="hub-access-note">Chủ sở hữu (Toàn quyền) quản lý mọi HUB. Quản trị viên chỉ quản lý kênh của HUB được Chủ sở hữu cấp quyền; Thành viên chỉ xem HUB được cấp quyền. Football và Content Studio hiện có vẫn theo quyền của không gian làm việc.</p>
      </div>
      {hubs.length === 0 ? <p className="text-sm text-slate-600" data-testid="hub-empty">Chưa có HUB nào được đăng ký.</p> : (
        <ul className="min-w-0 divide-y divide-slate-100">{hubs.map((h) => <HubItem key={`${h.id}:${h.name}:${h.status}`} workspaceId={workspaceId} hub={h} canManage={canManage} />)}</ul>
      )}
      {canManage ? <CreateHubForm workspaceId={workspaceId} /> : <p className="text-xs text-slate-500">Chỉ Chủ sở hữu hoặc Quản trị viên mới được tạo, sửa hoặc lưu trữ HUB.</p>}
    </div>
  );
}
