"use client";

import Link from "next/link";
import { useActionState } from "react";

import { Badge, buttonClass } from "@/app/w/_components/ui";
import type { FacebookConnectPage } from "@/lib/channels/queries";

import { addFacebookPagesAction, type ChannelActionState } from "../actions";

const REASON: Record<NonNullable<FacebookConnectPage["reason"]>, string> = {
  token_invalid: "Facebook không cấp token cho Page này",
  scope_missing: "Chưa cho phép quyền đăng bài cho Page này",
  page_task_missing: "Tài khoản không có quyền tạo nội dung trên Page",
};

/** FB2 Page picker: tick verified Pages, add them to the HUB (channels start with sending OFF). */
export function FacebookPicker({ workspaceId, hubId, sessionId, pages, existing }: {
  workspaceId: string; hubId: string; sessionId: string; pages: FacebookConnectPage[]; existing: string[];
}) {
  const [state, action, pending] = useActionState<ChannelActionState, FormData>((p, fd) => addFacebookPagesAction(workspaceId, hubId, sessionId, p, fd), {});
  const back = `/w/${workspaceId}/hubs/${hubId}/channels`;
  if (state.ok) {
    return (
      <div className="space-y-3" data-testid="facebook-picker-done">
        <p role="status" className="text-sm text-emerald-700">{state.message}</p>
        <Link href={back} className={buttonClass.primary}>Về trang Kênh</Link>
      </div>
    );
  }
  if (pages.length === 0) {
    return <p className="text-sm text-slate-600" data-testid="facebook-picker-empty">Tài khoản Facebook này không quản lý Page nào, hoặc chưa chọn Page nào khi cho phép.</p>;
  }
  return (
    <form action={action} className="space-y-4" data-testid="facebook-picker">
      <ul className="divide-y divide-slate-100">
        {pages.map((p) => (
          <li key={p.page_id} className="flex items-start gap-3 py-3">
            <input type="checkbox" name="pageId" value={p.page_id} disabled={!p.eligible || pending} defaultChecked={p.eligible}
              className="mt-1 h-4 w-4" aria-label={`Chọn ${p.name}`} data-testid="facebook-picker-page" />
            <div className="min-w-0">
              <p className="font-medium text-slate-900 [overflow-wrap:anywhere]">{p.name}</p>
              <div className="mt-1 flex flex-wrap gap-2">
                {p.eligible ? <Badge tone="emerald">Đủ quyền đăng</Badge> : <Badge tone="amber">Thiếu quyền: {REASON[p.reason ?? "token_invalid"]}</Badge>}
                {existing.includes(p.page_id) ? <Badge tone="neutral">Đã có trong HUB (sẽ cập nhật token)</Badge> : null}
              </div>
            </div>
          </li>
        ))}
      </ul>
      {state.error ? <p role="alert" className="text-sm text-red-600">{state.error}</p> : null}
      <div className="flex flex-wrap gap-2">
        <button type="submit" disabled={pending || !pages.some((p) => p.eligible)} className={buttonClass.primary}>{pending ? "Đang thêm…" : "Thêm vào HUB"}</button>
        <Link href={back} className={buttonClass.secondary}>Hủy</Link>
      </div>
      <p className="text-xs text-slate-500">Kênh mới ở trạng thái tắt gửi. Owner bật gửi từng kênh ở trang Kênh.</p>
    </form>
  );
}
