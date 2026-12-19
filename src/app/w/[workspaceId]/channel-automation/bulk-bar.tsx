"use client";

import { useState, useTransition } from "react";

import { buttonClass, inputClass } from "../../_components/ui";
import { bulkLowerAction, type BulkState } from "./actions";

/** Current-page bulk only: collects the checked rows of THIS page (native `form="ca-bulk"` checkboxes). No select-all across pages; lowering only. */
export function BulkBar({ workspaceId, hubId, page }: { workspaceId: string; hubId: string; page: number }) {
  const [target, setTarget] = useState<"off" | "semi">("semi");
  const [state, setState] = useState<BulkState | null>(null);
  const [pending, run] = useTransition();
  return (
    <form id="ca-bulk" aria-label="Áp dụng hàng loạt cho trang hiện tại" className="flex flex-wrap items-center gap-3 rounded-xl border border-slate-200 dark:border-slate-700 bg-white dark:bg-slate-900 p-3 text-sm" data-testid="ca-bulk"
      onSubmit={(e) => { e.preventDefault(); // checkbox value = "<channelId>|<displayed config version, 0 = none>": the version the user saw is what the RPC checks.
        const items = new FormData(e.currentTarget).getAll("channel").map(String).map((v) => { const [channelId, ver] = v.split("|"); return { channelId, expectedVersion: Number(ver) > 0 ? Number(ver) : null }; });
        run(async () => setState(await bulkLowerAction(workspaceId, { hubId, page, items, target }))); }}>
      <span className="font-medium">Hàng loạt (chỉ các kênh đã chọn ở trang này, tối đa 50)</span>
      <select aria-label="Mode áp dụng" className={`${inputClass} min-h-11 w-auto`} value={target} onChange={(e) => setTarget(e.target.value as "off" | "semi")}><option value="semi">Semi</option><option value="off">Off</option></select>
      <button type="submit" disabled={pending} className={`${buttonClass.secondary} min-h-11`}>{pending ? "Đang áp dụng…" : "Áp dụng cho kênh đã chọn"}</button>
      {state ? <div role={state.ok ? "status" : "alert"} className="w-full" data-testid="ca-bulk-result"><p>{state.message}</p>
        {state.outcomes?.length ? <ul className="mt-1 list-disc pl-5">{state.outcomes.map((o) => <li key={o.channelId}>{o.channelId.slice(0, 8)}: {o.result}</li>)}</ul> : null}</div> : null}
    </form>
  );
}
