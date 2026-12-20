"use client";

import { useEffect, useRef, useState, useTransition } from "react";

import { timeToMinutes } from "@/lib/channel-automation/layers";
import { bulkSignature } from "@/lib/validation/channel-automation";

import type { AutomationFilters } from "@/lib/validation/channel-automation";

import { buttonClass, inputClass } from "../../_components/ui";
import { bulkApplyAction, type BulkState } from "./actions";

/**
 * Current-page bulk only (explicit patch: every field defaults to "Giữ nguyên" and only touched fields are sent): collects the checked rows of THIS page (native `form="ca-bulk"` checkboxes, one form, one id). No select-all across pages.
 * < sm: the same form is a bottom sheet opened by a toggle (aria-expanded, Esc closes, focus returns to the toggle). >= sm: an inline bar.
 * The page filters are sent with the ids so the server re-derives the SAME page and refuses ids outside it.
 */
export function BulkBar({ workspaceId, hubId, page, filters = {}, isOwner = false }: { workspaceId: string; hubId: string; page: number; filters?: AutomationFilters; isOwner?: boolean }) {
  const [part, setPart] = useState(""); // "" = keep
  const [mode, setMode] = useState("");
  const [optIn, setOptIn] = useState<"" | "off" | "on">(""); // "" = keep (key omitted), "off" = explicit false, "on" = explicit true (Owner + Auto)
  const [confirmedSig, setConfirmedSig] = useState("");
  const [selection, setSelection] = useState<string[]>([]);
  const [sched, setSched] = useState<"" | "set" | "clear">("");
  const [start, setStart] = useState("");
  const [end, setEnd] = useState("");
  const [days, setDays] = useState<number | null>(null);
  const [gap, setGap] = useState("");
  const [quota, setQuota] = useState("");
  const [state, setState] = useState<BulkState | null>(null);
  const [open, setOpen] = useState(false);
  const [pending, run] = useTransition();
  const toggle = useRef<HTMLButtonElement>(null);
  const form = useRef<HTMLFormElement>(null);
  const readSelection = () => (form.current ? new FormData(form.current).getAll("channel").map(String) : []);
  // The checkboxes live in the rows (native form="ca-bulk"), outside React state: mirror them on every change event.
  useEffect(() => { const sync = (e: Event) => { if ((e.target as HTMLInputElement | null)?.name === "channel") { setSelection(readSelection()); setConfirmedSig(""); } }; document.addEventListener("change", sync); return () => document.removeEventListener("change", sync); }, []);
  const patch: Record<string, unknown> = {};
  if (part) patch.participates = part === "1";
  if (mode) patch.configured_mode = mode;
  if (optIn) patch.auto_persistent_opt_in = optIn === "on";
  if (sched === "clear") { patch.window_start_min = null; patch.window_end_min = null; }
  const [ws, we] = [timeToMinutes(start), timeToMinutes(end)];
  const schedBad = sched === "set" && (ws === null || we === null || ws >= we); // never turns a half-typed schedule into a "clear"
  if (sched === "set" && !schedBad) { patch.window_start_min = ws; patch.window_end_min = we; }
  if (days !== null) patch.days_mask = days;
  if (gap !== "") patch.min_gap_minutes = Number(gap);
  if (quota !== "") patch.daily_quota = Number(quota);
  const entersAuto = mode === "auto" || optIn === "on";
  const confirmAuto = confirmedSig === bulkSignature(selection, patch);
  const resetIntent = () => { setPart(""); setMode(""); setOptIn(""); setConfirmedSig(""); setSched(""); setStart(""); setEnd(""); setDays(null); setGap(""); setQuota(""); document.querySelectorAll<HTMLInputElement>('input[name="channel"][form="ca-bulk"]').forEach((c) => { c.checked = false; }); setSelection([]); };
  const close = () => { setOpen(false); toggle.current?.focus(); };
  return (
    <div className="fixed inset-x-0 bottom-0 z-30 border-t border-slate-200 bg-white shadow-lg dark:border-slate-700 dark:bg-slate-900 sm:static sm:z-auto sm:border-0 sm:bg-transparent sm:shadow-none sm:dark:bg-transparent" data-testid="ca-bulk-sheet"
      onKeyDown={(e) => { if (e.key === "Escape" && open) close(); }}>
      <button ref={toggle} type="button" aria-expanded={open} aria-controls="ca-bulk" onClick={() => setOpen((o) => !o)}
        className={`${buttonClass.secondary} min-h-11 w-full rounded-none sm:hidden`} data-testid="ca-bulk-toggle">{open ? "Đóng hàng loạt" : "Hàng loạt cho trang này"}</button>
      <form ref={form} id="ca-bulk" aria-label="Áp dụng hàng loạt cho trang hiện tại" data-testid="ca-bulk"
        className={`${open ? "flex" : "hidden"} max-h-[60vh] flex-wrap items-center gap-3 overflow-y-auto p-3 text-sm sm:flex sm:rounded-xl sm:border sm:border-slate-200 sm:bg-white sm:dark:border-slate-700 sm:dark:bg-slate-900`}
        onChangeCapture={(e) => { if (!(e.target instanceof HTMLElement) || e.target.dataset.testid !== "ca-bulk-confirm-auto") setConfirmedSig(""); }}
        onSubmit={(e) => { e.preventDefault(); // checkbox value = "<channelId>|<displayed config version, 0 = none>": the version the user saw is what the RPC checks.
          const selected = new FormData(e.currentTarget).getAll("channel").map(String);
          const items = selected.map((v) => { const [channelId, ver] = v.split("|"); return { channelId, expectedVersion: Number(ver) > 0 ? Number(ver) : null }; });
          if (pending || !items.length || schedBad || !Object.keys(patch).length) return;
          const confirmedNow = confirmedSig === bulkSignature(selected, patch);
          if (entersAuto && !confirmedNow) { setSelection(selected); setConfirmedSig(""); return; }
          run(async () => { const res = await bulkApplyAction(workspaceId, { hubId, page, items, patch, filters, autoConfirmed: confirmedNow }); setState(res); resetIntent(); }); }}>
        <span className="w-full font-medium">Hàng loạt (chỉ các kênh đã chọn ở trang này, tối đa 50)</span>
        <p className="w-full text-xs text-slate-600 dark:text-slate-400">Mặc định mọi trường là “Giữ nguyên”; chỉ trường bạn đổi mới được gửi, giá trị riêng của từng kênh được giữ. Cấu hình Auto chưa phải là đã được phép gửi; Emergency Stop cấp trên vẫn chặn.</p>
        <label className="text-sm">Tham gia<select className={`${inputClass} min-h-11 w-auto`} value={part} onChange={(e) => setPart(e.target.value)} data-testid="ca-bulk-part"><option value="">Giữ nguyên</option><option value="1">Tham gia</option><option value="0">Không tham gia</option></select></label>
        <label className="text-sm">Mode<select className={`${inputClass} min-h-11 w-auto`} value={mode} onChange={(e) => { setMode(e.target.value); if (e.target.value !== "auto" && optIn === "on") setOptIn(""); }} data-testid="ca-bulk-target"><option value="">Giữ nguyên</option><option value="semi">Semi</option><option value="off">Off</option>{isOwner ? <option value="auto">Auto (Owner)</option> : null}</select></label>
        <label className="text-sm">Lịch<select className={`${inputClass} min-h-11 w-auto`} value={sched} onChange={(e) => setSched(e.target.value as "" | "set" | "clear")}><option value="">Giữ nguyên</option><option value="set">Đặt giờ</option><option value="clear">Xóa giờ</option></select></label>
        {sched === "set" ? <><label className="text-sm">Từ (giờ Dubai)<input type="time" required className={`${inputClass} min-h-11`} value={start} onChange={(e) => setStart(e.target.value)} /></label>
          <label className="text-sm">Đến<input type="time" required className={`${inputClass} min-h-11`} value={end} onChange={(e) => setEnd(e.target.value)} /></label></> : null}
        <fieldset className="text-sm"><legend>Ngày (T2 = bit 0)</legend>
          <label className="mr-2"><input type="checkbox" checked={days !== null} onChange={(e) => setDays(e.target.checked ? 0 : null)} /> Đổi</label>
          {days !== null ? ["T2", "T3", "T4", "T5", "T6", "T7", "CN"].map((d, i) => <label key={d} className="mr-2"><input type="checkbox" checked={((days >> i) & 1) === 1} onChange={(e) => setDays(e.target.checked ? days | (1 << i) : days & ~(1 << i))} />{d}</label>) : <span className="text-xs">Giữ nguyên</span>}</fieldset>
        <label className="text-sm">Cách tối thiểu (phút, 5–1440)<input type="number" min={5} max={1440} className={`${inputClass} min-h-11 w-24`} value={gap} placeholder="Giữ nguyên" onChange={(e) => setGap(e.target.value)} /></label>
        <label className="text-sm">Quota/ngày (0–120)<input type="number" min={0} max={120} className={`${inputClass} min-h-11 w-24`} value={quota} placeholder="Giữ nguyên" onChange={(e) => setQuota(e.target.value)} /></label>
        <label className="text-sm">Auto liên tục<select className={`${inputClass} min-h-11 w-auto`} value={optIn} onChange={(e) => setOptIn(e.target.value as "" | "off" | "on")} data-testid="ca-bulk-optin"><option value="">Giữ nguyên</option><option value="off">Tắt opt-in</option>{isOwner && mode === "auto" ? <option value="on">Opt-in (Owner, không giới hạn 8 giờ)</option> : null}</select></label>
        {isOwner && entersAuto ? <label className="w-full text-sm font-medium"><input type="checkbox" checked={confirmAuto} onChange={(e) => setConfirmedSig(e.target.checked ? bulkSignature(selection, patch) : "")} data-testid="ca-bulk-confirm-auto" /> Tôi (Owner) xác nhận đưa các kênh đã chọn vào cấu hình Auto</label> : null}
        <button type="submit" disabled={pending || schedBad || selection.length === 0 || Object.keys(patch).length === 0 || (entersAuto && !confirmAuto)} className={`${buttonClass.secondary} min-h-11`}>{pending ? "Đang áp dụng…" : "Áp dụng cho kênh đã chọn"}</button>
        {state ? <div role={state.ok ? "status" : "alert"} className="w-full" data-testid="ca-bulk-result"><p>{state.message}</p>
          {state.outcomes?.length ? <ul className="mt-1 list-disc pl-5">{state.outcomes.map((o) => <li key={o.channelId}>{o.channelId.slice(0, 8)}: {o.result}</li>)}</ul> : null}</div> : null}
      </form>
    </div>
  );
}
