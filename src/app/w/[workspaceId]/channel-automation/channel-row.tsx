"use client";

import { useState, useTransition } from "react";

import { describeLayers, describeQuota, minutesToTime, stopKey, timeToMinutes } from "@/lib/channel-automation/layers";
import type { AutomationRow } from "@/lib/channel-automation/queries";

import { Badge, buttonClass, inputClass } from "../../_components/ui";
import { saveChannelAutomationAction, type SaveState } from "./actions";
import { StopControl } from "./stop-control";

const DAYS = ["T2", "T3", "T4", "T5", "T6", "T7", "CN"]; // days_mask bit 0 = Monday (Asia/Dubai), as in the Phase 4/5 RPCs
const tone = { neutral: "neutral", amber: "amber", red: "red" } as const;
const touch = "min-h-11"; // >= 44px touch target

/** Renders the three layers read-only, plus the editable configuration only when `canWrite` (manager). Viewer = no controls. */
export function ChannelRow({ workspaceId, hubId, row, canWrite, isOwner }: { workspaceId: string; hubId: string; row: AutomationRow; canWrite: boolean; isOwner: boolean }) {
  const layers = describeLayers(row);
  const c = row.config;
  const [participates, setParticipates] = useState(c?.participates ?? false);
  const [mode, setMode] = useState<"off" | "semi" | "auto">(c?.configured_mode ?? "off");
  const [persistent, setPersistent] = useState(c?.auto_persistent_opt_in ?? false);
  const [start, setStart] = useState(minutesToTime(c?.window_start_min ?? null));
  const [end, setEnd] = useState(minutesToTime(c?.window_end_min ?? null));
  const [days, setDays] = useState(c?.days_mask ?? 0);
  const [gap, setGap] = useState(c?.min_gap_minutes ?? 60);
  const [quota, setQuota] = useState(c?.daily_quota ?? 0);
  const [version, setVersion] = useState<number | null>(c?.version ?? null);
  const [state, setState] = useState<SaveState | null>(null);
  const [pending, start_] = useTransition();
  // Entering Auto / persistent opt-in is an Owner act (server enforces); the UI only hides the option for others.
  const canPickAuto = isOwner || (c?.configured_mode === "auto");

  const save = () => start_(async () => {
    const s = await saveChannelAutomationAction(workspaceId, {
      hubId, channelId: row.id, expectedVersion: version,
      config: { participates, configured_mode: mode, auto_persistent_opt_in: persistent, window_start_min: timeToMinutes(start), window_end_min: timeToMinutes(end),
        days_mask: days, min_gap_minutes: gap, daily_quota: quota },
    });
    setState(s);
    if (s.ok && s.version) setVersion(s.version);
  });

  return (
    <li className="rounded-xl border border-slate-200 dark:border-slate-700 bg-white dark:bg-slate-900 p-4 shadow-card" data-testid={`ca-row-${row.id}`}>
      <div className="flex flex-wrap items-center gap-2">
        {canWrite ? <input type="checkbox" form="ca-bulk" name="channel" value={`${row.id}|${c?.version ?? 0}`} aria-label={`Chọn ${row.name} để áp dụng hàng loạt`} className="h-5 w-5" data-testid={`ca-select-${row.id}`} /> : null}
        <h3 className="font-medium text-slate-900 dark:text-slate-100">{row.name}</h3>
        <Badge>{row.platform}</Badge>
        {row.status === "archived" ? <Badge tone="amber">Đã lưu trữ</Badge> : null}
      </div>
      <dl className="mt-3 grid gap-3 text-sm sm:grid-cols-3">
        <div data-testid="ca-layer-config"><dt className="text-xs font-medium text-slate-500 dark:text-slate-400">1 · Cấu hình theo kênh</dt><dd className="mt-1 text-slate-800 dark:text-slate-200">{layers.config.label}</dd></div>
        <div data-testid="ca-layer-effective"><dt className="text-xs font-medium text-slate-500 dark:text-slate-400">2 · Mode hiệu lực (chỉ đọc)</dt><dd className="mt-1"><Badge tone={tone[layers.effective.tone]}>{layers.effective.label}</Badge></dd></div>
        <div data-testid="ca-layer-blocks"><dt className="text-xs font-medium text-slate-500 dark:text-slate-400">3 · Chặn do cấp trên (chỉ đọc)</dt>
          <dd className="mt-1 text-slate-800 dark:text-slate-200">
            {layers.blocks.reasons.length ? layers.blocks.reasons.map((r) => <Badge key={r} tone="red">Bị chặn bởi {r}</Badge>) : layers.blocks.unknown ? "Không xác định" : "Không có chặn"}
            {layers.blocks.reasons.length && layers.blocks.unknown ? <span className="ml-1 text-slate-600 dark:text-slate-400">· một phần không xác định</span> : null}
          </dd></div>
      </dl>
      <p className="mt-2 text-xs text-slate-500 dark:text-slate-400">Hạn mức/lịch hiện lưu (cấu hình): {c ? `${c.daily_quota}/ngày, cách tối thiểu ${c.min_gap_minutes} phút` : "—"}. <span data-testid="ca-quota-effective">{describeQuota(row.effective)}.</span> Stop cấp HUB/nhóm chỉ đọc tại dòng kênh.</p>
      <div className="mt-2"><StopControl key={stopKey(row.channelStop)} workspaceId={workspaceId} hubId={hubId} kind="channel" stop={row.channelStop} canSet={canWrite} canClear={canWrite} label="Stop kênh" /></div>
      {canWrite ? (
        <form className="mt-3 grid gap-3 border-t border-slate-100 dark:border-slate-800 pt-3 sm:grid-cols-2 lg:grid-cols-4" onSubmit={(e) => { e.preventDefault(); save(); }} aria-label={`Cấu hình ${row.name}`}>
          <label className={`flex items-center gap-2 text-sm ${touch}`}><input type="checkbox" className="h-5 w-5" checked={participates} onChange={(e) => { setParticipates(e.target.checked); if (!e.target.checked) { setMode("off"); setPersistent(false); } }} />Tham gia automation</label>
          <label className="text-sm">Mode cấu hình
            <select className={`${inputClass} ${touch}`} value={mode} disabled={!participates} onChange={(e) => { const m = e.target.value as typeof mode; setMode(m); if (m !== "auto") setPersistent(false); }}>
              <option value="off">Off</option><option value="semi">Semi</option>{canPickAuto ? <option value="auto">Auto</option> : null}
            </select></label>
          {mode === "auto" && isOwner ? <label className={`flex items-center gap-2 text-sm ${touch}`}><input type="checkbox" className="h-5 w-5" checked={persistent} onChange={(e) => setPersistent(e.target.checked)} />Opt-in Auto liên tục</label> : null}
          <label className="text-sm">Từ (giờ Dubai)<input type="time" className={`${inputClass} ${touch}`} value={start} onChange={(e) => setStart(e.target.value)} /></label>
          <label className="text-sm">Đến<input type="time" className={`${inputClass} ${touch}`} value={end} onChange={(e) => setEnd(e.target.value)} /></label>
          <label className="text-sm">Cách tối thiểu (phút)<input type="number" min={5} max={1440} className={`${inputClass} ${touch}`} value={gap} onChange={(e) => setGap(Number(e.target.value))} /></label>
          <label className="text-sm">Quota/ngày (0–120)<input type="number" min={0} max={120} className={`${inputClass} ${touch}`} value={quota} onChange={(e) => setQuota(Number(e.target.value))} /></label>
          <fieldset className="sm:col-span-2 lg:col-span-4"><legend className="text-sm">Ngày chạy</legend>
            <div className="mt-1 flex flex-wrap gap-2">{DAYS.map((d, i) => (
              <label key={d} className={`inline-flex items-center gap-1 rounded-lg border border-slate-200 dark:border-slate-700 px-3 text-sm ${touch}`}>
                <input type="checkbox" checked={((days >> i) & 1) === 1} onChange={(e) => setDays(e.target.checked ? days | (1 << i) : days & ~(1 << i))} />{d}</label>))}</div></fieldset>
          <div className="flex flex-wrap items-center gap-3 sm:col-span-2 lg:col-span-4">
            <button type="submit" disabled={pending} className={`${buttonClass.primary} ${touch}`}>{pending ? "Đang lưu…" : "Lưu cấu hình"}</button>
            {state ? <p role={state.ok ? "status" : "alert"} className={`text-sm ${state.ok ? "text-emerald-700 dark:text-emerald-300" : "text-red-700 dark:text-red-300"}`} data-testid={state.conflict ? "ca-conflict" : "ca-save-message"}>{state.message}</p> : null}
          </div>
        </form>
      ) : null}
    </li>
  );
}
