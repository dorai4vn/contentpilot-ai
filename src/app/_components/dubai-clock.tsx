"use client";

import { useSyncExternalStore } from "react";

import { formatDubaiClock, formatDubaiDate } from "@/lib/sports-news/dubai-time";

/** One shared 1s ticker (client only, no network). Snapshot is the minute so React re-renders once per minute. */
function subscribe(listener: () => void) {
  const id = setInterval(listener, 1000);
  return () => clearInterval(id);
}
const minute = () => Math.floor(Date.now() / 60_000);
/** Server and hydration snapshot: null => neutral placeholder, avoiding a hydration mismatch. */
const serverMinute = () => null;

export function DubaiClock() {
  const m = useSyncExternalStore<number | null>(subscribe, minute, serverMinute);
  const epoch = m === null ? null : m * 60_000;
  const time = epoch === null ? null : formatDubaiClock(epoch);
  const date = epoch === null ? null : formatDubaiDate(epoch);
  const tip = time && date ? `Giờ Dubai (Asia/Dubai, UTC+4) · ${date}` : "Giờ Dubai (Asia/Dubai, UTC+4)";
  return (
    <span className="dubai-clock" data-testid="dubai-clock" title={tip} role="timer" aria-label={time ? `${tip} · ${time}` : tip}>
      <span aria-hidden="true">Dubai</span>
      <span className="dubai-clock-time" suppressHydrationWarning>{time ?? "--:--"}</span>
    </span>
  );
}
