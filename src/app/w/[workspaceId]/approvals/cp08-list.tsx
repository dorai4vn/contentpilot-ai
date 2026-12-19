"use client";

import { useState, useTransition } from "react";

import type { PendingApproval } from "@/lib/channel-automation/approvals";

import { Badge, buttonClass } from "../../_components/ui";
import { approveCp08BulkAction, decideCp08Action, type Cp08DecisionState } from "./cp08-actions";

const touch = "min-h-11";

/** Semi pending list (current page only, <= 50). Sends approval ids only; a decision never shows content, hash or credentials. */
export function Cp08ApprovalList({ workspaceId, items, page }: { workspaceId: string; items: PendingApproval[]; page: number }) {
  const [chosen, setSelected] = useState<string[]>([]);
  // Submitted ids are always derived from the rows visible now (page change / revalidation drops stale ids).
  const visible = new Set(items.map((i) => i.id));
  // Unreadable exact revision => never selectable for approval (reject stays); the server re-checks the same rule.
  const readable = new Set(items.filter((i) => i.preview !== null).map((i) => i.id));
  const selected = chosen.filter((id) => visible.has(id) && readable.has(id));
  const [results, setResults] = useState<Record<string, { ok: boolean; message: string }>>({});
  const [banner, setBanner] = useState<Cp08DecisionState | null>(null);
  const [pending, run] = useTransition();
  const absorb = (s: Cp08DecisionState) => {
    setBanner(s);
    setResults((r) => ({ ...r, ...Object.fromEntries((s.outcomes ?? []).map((o) => [o.approvalId, { ok: o.ok, message: o.message }])) }));
    setSelected((cur) => cur.filter((id) => !(s.outcomes ?? []).some((o) => o.approvalId === id && o.ok)));
  };
  const toggle = (id: string) => setSelected((cur) => (cur.includes(id) ? cur.filter((x) => x !== id) : [...cur, id]));
  return (
    <div className="space-y-3" data-testid="cp08-approval-list">
      <div className="flex flex-wrap items-center gap-3 rounded-xl border border-slate-200 bg-white p-3 text-sm dark:border-slate-700 dark:bg-slate-900">
        <button type="button" disabled={pending || selected.length === 0} className={`${buttonClass.primary} ${touch}`} data-testid="cp08-bulk-approve"
          onClick={() => run(async () => absorb(await approveCp08BulkAction(workspaceId, selected, page)))}>
          {pending ? "Đang xử lý…" : `Duyệt ${selected.length} yêu cầu đã chọn`}
        </button>
        <span className="text-slate-600 dark:text-slate-400">Chỉ các yêu cầu của trang này (tối đa 50). Mỗi mục được kiểm tra lại theo đúng phiên bản, kênh và snapshot.</span>
      </div>
      {banner ? <p role={banner.ok ? "status" : "alert"} className={`text-sm ${banner.ok ? "text-emerald-700 dark:text-emerald-300" : "text-red-700 dark:text-red-300"}`} data-testid="cp08-banner">{banner.message}</p> : null}
      <ul className="space-y-3" aria-label="Yêu cầu duyệt Semi">
        {items.map((a) => {
          const r = results[a.id];
          return (
            <li key={a.id} className="rounded-xl border border-slate-200 bg-white p-4 shadow-card dark:border-slate-700 dark:bg-slate-900" data-testid={`cp08-approval-${a.id}`}>
              <div className="flex flex-wrap items-center gap-2">
                <label className={`inline-flex items-center gap-2 ${touch}`}>
                  <input type="checkbox" className="h-5 w-5" checked={selected.includes(a.id)} disabled={a.preview === null} onChange={() => toggle(a.id)} aria-label={`Chọn ${a.channelName} để duyệt hàng loạt`} />
                  <span className="font-medium text-slate-900 dark:text-slate-100">{a.channelName}</span>
                </label>
                <Badge>{a.platform}</Badge>
                <span className="text-sm text-slate-600 dark:text-slate-400">Phiên bản {a.revision} · {new Date(a.createdAt).toLocaleString("vi-VN", { timeZone: "Asia/Dubai" })}</span>
              </div>
              <details className="mt-3 rounded-lg border border-slate-200 p-2 text-sm dark:border-slate-700" data-testid={`cp08-review-${a.id}`}>
                <summary className={`flex cursor-pointer items-center ${touch} font-medium text-slate-800 focus-visible:outline focus-visible:outline-2 focus-visible:outline-indigo-500 dark:text-slate-200`}>Xem nội dung phiên bản {a.revision} (chỉ đọc)</summary>
                {a.preview !== null ? <p className="mt-2 max-h-64 overflow-auto whitespace-pre-wrap break-words text-slate-800 dark:text-slate-200">{a.preview}</p>
                  : <p className="mt-2 text-slate-600 dark:text-slate-400">Không xem được nội dung phiên bản này. Không thể duyệt phiên bản này (vẫn có thể từ chối); hãy mở Content Studio kiểm tra.</p>}
              </details>
              <div className="mt-3 flex flex-wrap items-center gap-2">
                <button type="button" disabled={pending || a.preview === null} data-testid={`cp08-approve-${a.id}`} className={`${buttonClass.primary} ${touch}`} onClick={() => run(async () => absorb(await decideCp08Action(workspaceId, a.id, "approve")))}>Duyệt đúng phiên bản này</button>
                <button type="button" disabled={pending} className={`${buttonClass.danger} ${touch}`} onClick={() => run(async () => absorb(await decideCp08Action(workspaceId, a.id, "reject")))}>Từ chối</button>
              </div>
              {r ? <p role={r.ok ? "status" : "alert"} className={`mt-2 text-sm ${r.ok ? "text-emerald-700 dark:text-emerald-300" : "text-red-700 dark:text-red-300"}`} data-testid={`cp08-result-${a.id}`}>{r.message}</p> : null}
            </li>
          );
        })}
      </ul>
    </div>
  );
}
