/**
 * CP02 Newsroom query parsing. Pure (no I/O): the page passes raw `searchParams`, gets back a validated, bounded
 * query or a list of rejected parameters. Dates are Asia/Dubai calendar days (UTC+4, no DST).
 */
import { sportsFeeds } from "./sources";

export const NEWSROOM_PAGE_SIZE = 25;
export const NEWSROOM_MAX_PAGE = 200;
export const NEWSROOM_MAX_SEARCH = 80;
export const NEWSROOM_MAX_RANGE_DAYS = 366;

const DUBAI_OFFSET_MS = 4 * 3_600_000;
const DAY_MS = 86_400_000;

/** Publication status filter values; each maps to REAL rows (content_publish_requests / publish_deliveries). */
export const NEWSROOM_STATUSES = ["pending", "approved", "rejected", "cancelled", "sent", "failed"] as const;
export type NewsroomStatus = (typeof NEWSROOM_STATUSES)[number];
export const NEWSROOM_SORTS = ["newest", "score"] as const;
export type NewsroomSort = (typeof NEWSROOM_SORTS)[number];

/** Source options come from the fixed RSS catalogue; the stored `source_url` is matched by origin prefix. */
export const NEWSROOM_SOURCES = [...new Map(sportsFeeds.map((feed) => {
  const origin = new URL(feed.url).origin;
  return [new URL(feed.url).hostname, { host: new URL(feed.url).hostname, origin, name: feed.name }] as const;
})).values()];

export type NewsroomQuery = {
  q: string | null;
  source: string | null; // host
  from: string | null; // YYYY-MM-DD (Dubai)
  to: string | null;
  fromInstant: string | null; // inclusive UTC ISO
  toInstant: string | null; // exclusive UTC ISO
  minScore: number | null;
  maxScore: number | null;
  status: NewsroomStatus | null;
  sort: NewsroomSort;
  page: number;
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

function parseScore(value: string | undefined): number | null | undefined {
  if (value === undefined) return undefined;
  if (!/^\d{1,2}(\.\d)?$/.test(value)) return null;
  const n = Number(value);
  return n >= 0 && n <= 10 ? n : null;
}

/** Characters that would be syntax in a PostgREST filter or a LIKE pattern are removed from free text. */
export function sanitizeSearch(value: string): string {
  return value.normalize("NFC").replace(/[\u0000-\u001f\u007f%_\\*,()"'`:;<>=&|]/g, " ").replace(/\s+/g, " ").trim().slice(0, NEWSROOM_MAX_SEARCH);
}

export function parseNewsroomQuery(raw: Raw): { query: NewsroomQuery; rejected: string[] } {
  const rejected: string[] = [];
  const reject = (name: string) => { rejected.push(name); return null; };

  const rawQ = first(raw.q);
  const q = rawQ ? sanitizeSearch(rawQ) || null : null;

  const rawSource = first(raw.source);
  const source = rawSource === undefined ? null : NEWSROOM_SOURCES.some((s) => s.host === rawSource) ? rawSource : reject("source");

  const rawFrom = first(raw.from), rawTo = first(raw.to);
  let fromDay = rawFrom === undefined ? null : parseDubaiDay(rawFrom);
  let toDay = rawTo === undefined ? null : parseDubaiDay(rawTo);
  if (rawFrom !== undefined && fromDay === null) reject("from");
  if (rawTo !== undefined && toDay === null) reject("to");
  if (fromDay !== null && toDay !== null && (toDay < fromDay || (toDay - fromDay) / DAY_MS >= NEWSROOM_MAX_RANGE_DAYS)) {
    reject("from"); reject("to"); fromDay = null; toDay = null;
  }

  const rawMin = parseScore(first(raw.min)), rawMax = parseScore(first(raw.max));
  if (rawMin === null) reject("min");
  if (rawMax === null) reject("max");
  let minScore = rawMin ?? null, maxScore = rawMax ?? null;
  if (minScore !== null && maxScore !== null && minScore > maxScore) { reject("min"); reject("max"); minScore = null; maxScore = null; }

  const rawStatus = first(raw.status);
  const status = rawStatus === undefined ? null : (NEWSROOM_STATUSES as readonly string[]).includes(rawStatus) ? (rawStatus as NewsroomStatus) : reject("status");

  const rawSort = first(raw.sort);
  const sort: NewsroomSort = rawSort === undefined ? "newest" : (NEWSROOM_SORTS as readonly string[]).includes(rawSort) ? (rawSort as NewsroomSort) : (reject("sort"), "newest");

  const rawPage = first(raw.page);
  let page = 1;
  if (rawPage !== undefined) {
    const n = /^\d{1,4}$/.test(rawPage) ? Number(rawPage) : 0;
    if (n >= 1 && n <= NEWSROOM_MAX_PAGE) page = n; else reject("page");
  }

  return {
    rejected,
    query: {
      q, source,
      from: fromDay === null ? null : rawFrom!, to: toDay === null ? null : rawTo!,
      fromInstant: fromDay === null ? null : new Date(dubaiDayStartUtc(fromDay)).toISOString(),
      toInstant: toDay === null ? null : new Date(dubaiDayStartUtc(toDay) + DAY_MS).toISOString(),
      minScore, maxScore, status, sort, page,
    },
  };
}

/** Query string for links (drops defaults), so pagination/filter links are stable. */
export function newsroomHref(base: string, query: NewsroomQuery, patch: Partial<NewsroomQuery> = {}): string {
  const next = { ...query, ...patch };
  const p = new URLSearchParams();
  if (next.q) p.set("q", next.q);
  if (next.source) p.set("source", next.source);
  if (next.from) p.set("from", next.from);
  if (next.to) p.set("to", next.to);
  if (next.minScore !== null) p.set("min", String(next.minScore));
  if (next.maxScore !== null) p.set("max", String(next.maxScore));
  if (next.status) p.set("status", next.status);
  if (next.sort !== "newest") p.set("sort", next.sort);
  if (next.page > 1) p.set("page", String(next.page));
  const s = p.toString();
  return s ? `${base}?${s}` : base;
}

export const STATUS_LABELS: Record<NewsroomStatus, string> = {
  pending: "Chờ duyệt", approved: "Đã duyệt", rejected: "Từ chối", cancelled: "Đã huỷ", sent: "Đã gửi", failed: "Gửi lỗi",
};
