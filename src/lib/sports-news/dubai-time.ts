/** Asia/Dubai has no DST (UTC+4). Pure helpers, no I/O, safe for server and client. */
const OFFSET_MS = 4 * 3_600_000;
const pad = (n: number) => String(n).padStart(2, "0");

/** Epoch ms of an ISO string, or null when missing/invalid. */
export function epochOf(iso: unknown): number | null {
  if (typeof iso !== "string") return null;
  const ms = Date.parse(iso);
  return Number.isFinite(ms) ? ms : null;
}

/** "DD/MM HH:mm" in Dubai time, or null for an invalid instant. */
export function formatDubaiStamp(epoch: number | null): string | null {
  if (epoch === null || !Number.isFinite(epoch)) return null;
  const d = new Date(epoch + OFFSET_MS);
  if (Number.isNaN(d.getTime())) return null;
  return `${pad(d.getUTCDate())}/${pad(d.getUTCMonth() + 1)} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
}

/** "HH:mm" in Dubai time, or null for an invalid instant. */
export function formatDubaiClock(epoch: number): string | null {
  const stamp = formatDubaiStamp(epoch);
  return stamp ? stamp.slice(6) : null;
}

/** Full date for the accessible tooltip, e.g. "03/12/2026". */
export function formatDubaiDate(epoch: number): string | null {
  if (!Number.isFinite(epoch)) return null;
  const d = new Date(epoch + OFFSET_MS);
  if (Number.isNaN(d.getTime())) return null;
  return `${pad(d.getUTCDate())}/${pad(d.getUTCMonth() + 1)}/${d.getUTCFullYear()}`;
}

export type ActivityEntry =
  | { kind: "news"; key: string; label: string; at: string; epoch: number | null }
  | { kind: "mode"; key: string; label: string; at: string; epoch: number | null };

/**
 * Merge real news rows and real mode-change events into one newest-first list by actual epoch.
 * Stable for ties (input order: news first, then events). Invalid timestamps sort last, keep their label and show no time.
 * Bounded; nothing is invented. Returns null only when BOTH sources are unreadable (null).
 */
export function buildActivity(
  news: { source_url: string; title: string; created_at: string }[] | null,
  events: { from_mode: string; to_mode: string; created_at: string }[] | null,
  limit = 12,
): ActivityEntry[] | null {
  if (news === null && events === null) return null;
  const all: ActivityEntry[] = [
    ...(news ?? []).map((n, i): ActivityEntry => ({ kind: "news", key: `n-${i}-${n.source_url}`, label: n.title, at: n.created_at, epoch: epochOf(n.created_at) })),
    ...(events ?? []).map((e, i): ActivityEntry => ({ kind: "mode", key: `m-${i}-${e.created_at}`, label: `Chế độ ${e.from_mode.toUpperCase()} → ${e.to_mode.toUpperCase()}`, at: e.created_at, epoch: epochOf(e.created_at) })),
  ];
  return all
    .map((entry, index) => ({ entry, index }))
    .sort((a, b) => {
      if (a.entry.epoch === null || b.entry.epoch === null) {
        if (a.entry.epoch === b.entry.epoch) return a.index - b.index;
        return a.entry.epoch === null ? 1 : -1;
      }
      return b.entry.epoch - a.entry.epoch || a.index - b.index;
    })
    .slice(0, limit)
    .map((x) => x.entry);
}
