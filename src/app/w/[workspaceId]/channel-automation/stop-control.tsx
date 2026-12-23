"use client";

import { useState, useTransition } from "react";

import type { StopRow } from "@/lib/channel-automation/queries";

import { Badge, buttonClass, inputClass } from "../../_components/ui";
import { setStopAction, type SaveState } from "./actions";

const REASONS: [string, string][] = [["owner_stop", "Owner dừng"], ["incident", "Sự cố"], ["maintenance", "Bảo trì"], ["quota_review", "Rà soát quota"], ["provider_issue", "Lỗi nhà cung cấp"], ["other", "Khác"]];

/** Set/clear for exactly one scope row (HUB or channel). Controls render only where the viewer may act; the RPC re-checks (OD-3: HUB stop cleared by Owner only). */
export function StopControl({ workspaceId, hubId, kind, stop, canSet, canClear, label }: {
  workspaceId: string; hubId: string; kind: "hub" | "channel"; stop: StopRow | null; canSet: boolean; canClear: boolean; label: string;
}) {
  const [active, setActive] = useState(stop?.active ?? false);
  const [version, setVersion] = useState(stop?.version ?? 0);
  const [reason, setReason] = useState("incident");
  const [state, setState] = useState<SaveState | null>(null);
  const [pending, run] = useTransition();
  if (!stop) return <p className="text-sm text-slate-600 dark:text-slate-400" data-testid={`ca-stop-${kind}-unknown`}>{label}: không xác định (chưa đọc được trạng thái Stop).</p>;
  const act = (set: boolean) => run(async () => {
    const s = await setStopAction(workspaceId, { hubId, scopeKind: kind, scopeId: stop.scopeId, expectedVersion: version, set, reason: set ? reason : undefined });
    setState(s);
    if (s.ok && s.version) { setActive(set); setVersion(s.version); }
  });
  const allowed = active ? canClear : canSet;
  return (
    <div className="flex flex-wrap items-center gap-2 text-sm" data-testid={`ca-stop-${kind}`}>
      <span className="font-medium">{label}:</span>
      {active ? <Badge tone="red">Đang dừng</Badge> : <Badge>Không dừng</Badge>}
      {active && stop.reasonCode ? <span className="text-slate-600 dark:text-slate-400">Lý do: {REASONS.find((r) => r[0] === stop.reasonCode)?.[1] ?? "Khác"}{stop.setAt ? ` · ${new Date(stop.setAt).toLocaleString("vi-VN", { timeZone: "Asia/Dubai" })}` : ""}</span> : null}
      {allowed ? (
        <>
          {!active ? <select aria-label={`Lý do Stop ${label}`} className={`${inputClass} min-h-11 w-auto`} value={reason} onChange={(e) => setReason(e.target.value)}>{REASONS.map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select> : null}
          <button type="button" disabled={pending} onClick={() => act(!active)} className={`${active ? buttonClass.secondary : buttonClass.danger} min-h-11`}>{pending ? "Đang xử lý…" : active ? "Gỡ Stop" : "Đặt Stop"}</button>
        </>
      ) : active ? <span className="text-slate-600 dark:text-slate-400">Chỉ Owner gỡ được Stop này.</span> : null}
      {state ? <p role={state.ok ? "status" : "alert"} className={`w-full text-sm ${state.ok ? "text-emerald-700 dark:text-emerald-300" : "text-red-700 dark:text-red-300"}`} data-testid={state.conflict ? "ca-stop-conflict" : "ca-stop-message"}>{state.message}</p> : null}
    </div>
  );
}
