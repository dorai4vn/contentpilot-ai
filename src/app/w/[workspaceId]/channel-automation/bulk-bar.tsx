"use client";

import { useRef, useState, useTransition } from "react";

import type { AutomationFilters } from "@/lib/validation/channel-automation";

import { buttonClass, inputClass } from "../../_components/ui";
import { bulkLowerAction, type BulkState } from "./actions";

/**
 * Current-page bulk only: collects the checked rows of THIS page (native `form="ca-bulk"` checkboxes, one form, one id). No select-all across pages; lowering only.
 * < sm: the same form is a bottom sheet opened by a toggle (aria-expanded, Esc closes, focus returns to the toggle). >= sm: an inline bar.
 * The page filters are sent with the ids so the server re-derives the SAME page and refuses ids outside it.
 */
export function BulkBar({ workspaceId, hubId, page, filters = {} }: { workspaceId: string; hubId: string; page: number; filters?: AutomationFilters }) {
  const [target, setTarget] = useState<"off" | "semi">("semi");
  const [state, setState] = useState<BulkState | null>(null);
  const [open, setOpen] = useState(false);
  const [pending, run] = useTransition();
  const toggle = useRef<HTMLButtonElement>(null);
  const close = () => { setOpen(false); toggle.current?.focus(); };
  return (
    <div className="fixed inset-x-0 bottom-0 z-30 border-t border-slate-200 bg-white shadow-lg dark:border-slate-700 dark:bg-slate-900 sm:static sm:z-auto sm:border-0 sm:bg-transparent sm:shadow-none sm:dark:bg-transparent" data-testid="ca-bulk-sheet"
      onKeyDown={(e) => { if (e.key === "Escape" && open) close(); }}>
      <button ref={toggle} type="button" aria-expanded={open} aria-controls="ca-bulk" onClick={() => setOpen((o) => !o)}
        className={`${buttonClass.secondary} min-h-11 w-full rounded-none sm:hidden`} data-testid="ca-bulk-toggle">{open ? "Đóng hàng loạt" : "Hàng loạt cho trang này"}</button>
      <form id="ca-bulk" aria-label="Áp dụng hàng loạt cho trang hiện tại" data-testid="ca-bulk"
        className={`${open ? "flex" : "hidden"} max-h-[60vh] flex-wrap items-center gap-3 overflow-y-auto p-3 text-sm sm:flex sm:rounded-xl sm:border sm:border-slate-200 sm:bg-white sm:dark:border-slate-700 sm:dark:bg-slate-900`}
        onSubmit={(e) => { e.preventDefault(); // checkbox value = "<channelId>|<displayed config version, 0 = none>": the version the user saw is what the RPC checks.
          const items = new FormData(e.currentTarget).getAll("channel").map(String).map((v) => { const [channelId, ver] = v.split("|"); return { channelId, expectedVersion: Number(ver) > 0 ? Number(ver) : null }; });
          run(async () => setState(await bulkLowerAction(workspaceId, { hubId, page, items, target, filters }))); }}>
        <span className="font-medium">Hàng loạt (chỉ các kênh đã chọn ở trang này, tối đa 50)</span>
        <label className="sr-only" htmlFor="ca-bulk-target">Mode áp dụng</label>
        <select id="ca-bulk-target" className={`${inputClass} min-h-11 w-auto`} value={target} onChange={(e) => setTarget(e.target.value as "off" | "semi")}><option value="semi">Semi</option><option value="off">Off</option></select>
        <button type="submit" disabled={pending} className={`${buttonClass.secondary} min-h-11`}>{pending ? "Đang áp dụng…" : "Áp dụng cho kênh đã chọn"}</button>
        <p className="w-full text-xs text-slate-600 dark:text-slate-400">Chỉ hạ xuống Off/Semi cho tham gia và mode. Lịch, tần suất và quota hiện có được giữ nguyên; lên Auto là thao tác riêng của Owner trên từng kênh.</p>
        {state ? <div role={state.ok ? "status" : "alert"} className="w-full" data-testid="ca-bulk-result"><p>{state.message}</p>
          {state.outcomes?.length ? <ul className="mt-1 list-disc pl-5">{state.outcomes.map((o) => <li key={o.channelId}>{o.channelId.slice(0, 8)}: {o.result}</li>)}</ul> : null}</div> : null}
      </form>
    </div>
  );
}
