/**
 * CP02 Newsroom query parsing. Pure (no I/O): the page passes raw `searchParams`, gets back a validated, bounded
 * query or a list of rejected parameters. Dates are Asia/Dubai calendar days (UTC+4, no DST).
 */
import { sportsFeeds, type SportsFeedSource } from "./sources";

export const NEWSROOM_PAGE_SIZE = 25;
export const NEWSROOM_MAX_SEARCH = 80;
/** Owner-approved scope (CP02 reset): a bounded operational window, never the whole archive. */
export const NEWSROOM_DAY_OPTIONS = [7, 30] as const;
export const NEWSROOM_DEFAULT_DAYS = 7;
export const NEWSROOM_MAX_RANGE_DAYS = 30;

const DUBAI_OFFSET_MS = 4 * 3_600_000;
const DAY_MS = 86_400_000;

/** Publication status filter values; each maps to REAL rows (content_publish_requests / publish_deliveries). */
export const NEWSROOM_STATUSES = ["pending", "approved", "rejected", "cancelled", "sent", "failed"] as const;
export type NewsroomStatus = (typeof NEWSROOM_STATUSES)[number];

export type NewsroomSource = { host: string; origin: string; name: string };

/**
 * Source filter options, one per host (the stored `source_url` is matched by origin prefix). The page passes the
 * workspace's configured sources (built-in + custom, list_sports_rss_sources); without them, the built-in catalogue.
 */
export function newsroomSources(feeds: readonly SportsFeedSource[] = sportsFeeds): NewsroomSource[] {
  const byHost = new Map<string, NewsroomSource>();
  for (const feed of feeds) {
    let url: URL;
    try { url = new URL(feed.url); } catch { continue; }
    if (url.protocol !== "https:" || byHost.has(url.hostname)) continue;
    byHost.set(url.hostname, { host: url.hostname, origin: url.origin, name: feed.name });
  }
  return [...byHost.values()];
}

/** Built-in catalogue only (fallback when the workspace source store cannot be read). */
export const NEWSROOM_SOURCES = newsroomSources();

/** Keyset position: the last row the reader saw. `older` = rows after it (newest-first order), `newer` = rows before it. */
export type NewsroomCursor = { dir: "older" | "newer"; createdAt: string; projectId: string; sourceUrl: string };

export type NewsroomQuery = {
  q: string | null;
  source: string | null; // host
  /** Origin of the selected source (`https://host`), used as the `source_url` prefix filter. */
  sourceOrigin: string | null;
  /** Visible window, Asia/Dubai calendar days. `days` is set for the rolling presets, null for an explicit range. */
  days: number | null;
  from: string; // YYYY-MM-DD (Dubai), always resolved
  to: string | null; // null = open-ended (presets)
  fromInstant: string; // inclusive UTC ISO
  toInstant: string | null; // exclusive UTC ISO
  status: NewsroomStatus | null;
  cursor: NewsroomCursor | null;
};

type Raw = Record<string, string | string[] | undefined>;
const first = (value: string | string[] | undefined) => (Array.isArray(value) ? value[0] : value)?.trim() || undefined;

/** `YYYY-MM-DD` that is a real calendar day, or null. */
export function parseDubaiDay(value: string | undefined): number | null {
  if (!value || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const [y, m, d] = value.split("-").map(Number);
  const utc = Date.UTC(y, m - 1, d);
  const back = new Date(utc);
  if (back.getUTCFullYear() !== y || back.getUTCMonth() !== m - 1 || back.getUTCDate() !== d || y < 2000 || y > 2100) return null;
  return utc;
}

/** Start of the Dubai calendar day (as UTC epoch ms). */
export const dubaiDayStartUtc = (dayUtc: number) => dayUtc - DUBAI_OFFSET_MS;

/** "YYYY-MM-DD" of the Dubai calendar day containing `epoch`. */
export function dubaiDayOf(epoch: number): string {
  return new Date(epoch + DUBAI_OFFSET_MS).toISOString().slice(0, 10);
}

/** Characters that would be syntax in a PostgREST filter or a LIKE pattern are removed from free text. */
export function sanitizeSearch(value: string): string {
  return value.normalize("NFC").replace(/[\u0000-\u001f\u007f%_\\*,()"'`:;<>=&|]/g, " ").replace(/\s+/g, " ").trim().slice(0, NEWSROOM_MAX_SEARCH);
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PG_TIMESTAMP = /^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}(:?\d{2})?)$/;

export function encodeCursor(c: NewsroomCursor): string {
  return `${c.dir === "older" ? "o" : "n"}.${Buffer.from(JSON.stringify([c.createdAt, c.projectId, c.sourceUrl])).toString("base64url")}`;
}

/** Strictly validated: anything unexpected is null (the caller reports it and shows the first page). */
export function decodeCursor(value: string): NewsroomCursor | null {
  const m = /^([on])\.([A-Za-z0-9_-]{1,3000})$/.exec(value);
  if (!m) return null;
  try {
    const [createdAt, projectId, sourceUrl] = JSON.parse(Buffer.from(m[2], "base64url").toString("utf8")) as unknown[];
    if (typeof createdAt !== "string" || !PG_TIMESTAMP.test(createdAt) || !Number.isFinite(Date.parse(createdAt))) return null;
    if (typeof projectId !== "string" || !UUID.test(projectId)) return null;
    if (typeof sourceUrl !== "string" || sourceUrl.length > 2048 || !/^https?:\/\//.test(sourceUrl)) return null;
    return { dir: m[1] === "o" ? "older" : "newer", createdAt, projectId, sourceUrl };
  } catch { return null; }
}

export function parseNewsroomQuery(raw: Raw, now: number = Date.now(), sources: readonly NewsroomSource[] = NEWSROOM_SOURCES): { query: NewsroomQuery; rejected: string[] } {
  const rejected: string[] = [];
  const reject = (name: string) => { rejected.push(name); return null; };

  const rawQ = first(raw.q);
  const q = rawQ ? sanitizeSearch(rawQ) || null : null;

  const rawSource = first(raw.source);
  const picked = rawSource === undefined ? null : sources.find((s) => s.host === rawSource) ?? reject("source");
  const source = picked?.host ?? null, sourceOrigin = picked?.origin ?? null;

  // Window: explicit range (<= 30 Dubai days) wins; otherwise a rolling 7 / 30 day preset (default 7).
  const rawFrom = first(raw.from), rawTo = first(raw.to), rawDays = first(raw.days);
  let fromDay = rawFrom === undefined ? null : parseDubaiDay(rawFrom);
  let toDay = rawTo === undefined ? null : parseDubaiDay(rawTo);
  if (rawFrom !== undefined && fromDay === null) reject("from");
  if (rawTo !== undefined && toDay === null) reject("to");
  const maxSpan = (NEWSROOM_MAX_RANGE_DAYS - 1) * DAY_MS;
  if (fromDay !== null && toDay !== null && (toDay < fromDay || toDay - fromDay > maxSpan)) { reject("from"); reject("to"); fromDay = null; toDay = null; }
  // One bound only: the other is derived so the visible window is always bounded and shown.
  if (fromDay !== null && toDay === null && rawTo === undefined) toDay = fromDay + maxSpan;
  if (toDay !== null && fromDay === null && rawFrom === undefined) fromDay = toDay - maxSpan;

  let days: number | null = null;
  if (fromDay === null || toDay === null) {
    fromDay = toDay = null;
    days = NEWSROOM_DEFAULT_DAYS;
    if (rawDays !== undefined) {
      const n = Number(rawDays);
      if ((NEWSROOM_DAY_OPTIONS as readonly number[]).includes(n) && /^\d+$/.test(rawDays)) days = n; else reject("days");
    }
    fromDay = Date.UTC(...ymd(dubaiDayOf(now))) - (days - 1) * DAY_MS;
  }

  const rawStatus = first(raw.status);
  const status = rawStatus === undefined ? null : (NEWSROOM_STATUSES as readonly string[]).includes(rawStatus) ? (rawStatus as NewsroomStatus) : reject("status");

  const rawCursor = first(raw.cursor);
  const cursor = rawCursor === undefined ? null : decodeCursor(rawCursor) ?? reject("cursor");

  return {
    rejected,
    query: {
      q, source, sourceOrigin, days, status, cursor,
      from: dubaiDayOf(dubaiDayStartUtc(fromDay)),
      to: toDay === null ? null : dubaiDayOf(dubaiDayStartUtc(toDay)),
      fromInstant: new Date(dubaiDayStartUtc(fromDay)).toISOString(),
      toInstant: toDay === null ? null : new Date(dubaiDayStartUtc(toDay) + DAY_MS).toISOString(),
    },
  };
}

const ymd = (day: string): [number, number, number] => { const [y, m, d] = day.split("-").map(Number); return [y, m - 1, d]; };

/** Query string for links (drops defaults), so filter/cursor links are stable. Changing any filter drops the cursor. */
export function newsroomHref(base: string, query: NewsroomQuery, patch: Partial<NewsroomQuery> = {}): string {
  const next = { ...query, cursor: null, ...patch };
  const p = new URLSearchParams();
  if (next.q) p.set("q", next.q);
  if (next.source) p.set("source", next.source);
  if (next.days === null) { p.set("from", next.from); if (next.to) p.set("to", next.to); }
  else if (next.days !== NEWSROOM_DEFAULT_DAYS) p.set("days", String(next.days));
  if (next.status) p.set("status", next.status);
  if (next.cursor) p.set("cursor", encodeCursor(next.cursor));
  const s = p.toString();
  return s ? `${base}?${s}` : base;
}

export const STATUS_LABELS: Record<NewsroomStatus, string> = {
  pending: "Chờ duyệt", approved: "Đã duyệt", rejected: "Từ chối", cancelled: "Đã huỷ", sent: "Đã gửi", failed: "Gửi lỗi",
};
