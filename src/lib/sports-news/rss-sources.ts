import { feedKey, sportsFeeds, type SportsFeedSource } from "./sources";

/** CP02.1 stored source row (list_sports_rss_sources). Built-in rows only carry a disable flag. */
export type StoredSource = {
  kind: string; feed_key: string; name: string | null; section: string | null; url: string | null;
  status: string; version: number; updated_at: string;
};

/** Hard cap shared with the FN12 run-feed table (feed_index 0..19): 11 built-in + 9 custom. */
export const MAX_SCAN_SOURCES = 20;

export type SourceListing = {
  key: string; kind: "builtin" | "custom"; name: string; section?: string; url: string;
  status: "active" | "disabled" | "archived"; version: number | null; source: SportsFeedSource;
};

/** Full management listing: the 11 built-ins (always present, never deleted) + custom sources. Archived sorted last. */
export function listSources(stored: readonly StoredSource[]): SourceListing[] {
  const disabled = new Set(stored.filter((row) => row.kind === "builtin" && row.status === "disabled").map((row) => row.feed_key));
  const versions = new Map(stored.filter((row) => row.kind === "builtin").map((row) => [row.feed_key, row.version]));
  const builtins: SourceListing[] = sportsFeeds.map((source) => {
    const key = feedKey(source.url);
    return { key, kind: "builtin", name: source.name, section: source.section, url: source.url, status: disabled.has(key) ? "disabled" : "active", version: versions.get(key) ?? null, source };
  });
  const seen = new Set(builtins.map((row) => row.key));
  const customs: SourceListing[] = [];
  for (const row of stored) {
    if (row.kind !== "custom" || !row.name || !row.url || !/^https:\/\//.test(row.url)) continue;
    const status = row.status === "archived" ? "archived" : row.status === "disabled" ? "disabled" : "active";
    if (status !== "archived") { if (seen.has(row.feed_key)) continue; seen.add(row.feed_key); }
    customs.push({
      key: row.feed_key, kind: "custom", name: row.name, ...(row.section ? { section: row.section } : {}), url: row.url, status, version: row.version,
      source: { name: row.name, ...(row.section ? { section: row.section } : {}), url: row.url, custom: true },
    });
  }
  customs.sort((a, b) => Number(a.status === "archived") - Number(b.status === "archived"));
  return [...builtins, ...customs];
}

/** Sources the next auto scan will read: enabled built-ins first (unchanged order), then enabled custom sources (deduplicated, capped). */
export function effectiveSources(stored: readonly StoredSource[] | null): SportsFeedSource[] {
  if (!stored) return [...sportsFeeds];
  return listSources(stored).filter((row) => row.status === "active").map((row) => row.source).slice(0, MAX_SCAN_SOURCES);
}

export type SourceRead =
  | { kind: "sources"; sources: SportsFeedSource[] }
  /** The CP02.1 migration is explicitly absent (RPC not found): pre-migration behaviour, the 11 built-in feeds. */
  | { kind: "legacy" }
  /** Any other problem: the scan must NOT run, because a disabled built-in could otherwise be scanned again. */
  | { kind: "failed" };

// PGRST202 = PostgREST "function not found in the schema cache"; 42883 = Postgres undefined_function.
const MISSING_RPC_CODES = new Set(["PGRST202", "42883"]);
const storedRow = (row: unknown): row is StoredSource => {
  if (!row || typeof row !== "object") return false;
  const r = row as Record<string, unknown>;
  return typeof r.kind === "string" && typeof r.feed_key === "string" && typeof r.status === "string" && typeof r.version === "number";
};

export type StoredRead = { kind: "stored"; rows: StoredSource[] } | { kind: "legacy" } | { kind: "failed" };

/** Parses one list_sports_rss_sources result. Only an explicit missing-RPC error is "legacy"; anything else unreadable is "failed". */
export function readStored(result: { data: unknown; error: unknown } | null | undefined): StoredRead {
  if (!result) return { kind: "failed" };
  if (result.error) {
    const code = typeof result.error === "object" && result.error ? (result.error as { code?: unknown }).code : undefined;
    return typeof code === "string" && MISSING_RPC_CODES.has(code) ? { kind: "legacy" } : { kind: "failed" };
  }
  if (!Array.isArray(result.data) || !result.data.every(storedRow)) return { kind: "failed" };
  return { kind: "stored", rows: result.data };
}

/** Fail closed for the worker: a failed read must stop the scan (never fall back to built-ins that may be disabled). */
export function classifySourceRead(result: { data: unknown; error: unknown } | null | undefined): SourceRead {
  const read = readStored(result);
  return read.kind === "stored" ? { kind: "sources", sources: effectiveSources(read.rows) } : read;
}

export type SourceSummary = {
  state: "ok" | "legacy" | "unavailable";
  /** Non-archived sources (built-in + custom) / of which enabled. null when the configuration could not be read. */
  configured: number | null; enabled: number | null;
  /** The sources the next auto scan will read (null when unknown). */
  effective: SportsFeedSource[] | null;
  /** feed_key -> label for EVERY known source incl. disabled/archived, so recorded scans keep their historical labels. */
  labels: Map<string, string>;
};

const labelOf = (row: { name: string; section?: string }) => (row.section ? `${row.name} · ${row.section}` : row.name);

export function summarizeSources(read: StoredRead): SourceSummary {
  const rows = read.kind === "stored" ? read.rows : [];
  const listing = listSources(rows);
  const labels = new Map<string, string>();
  for (const row of listing) if (!labels.has(row.key) || row.status !== "archived") labels.set(row.key, labelOf(row));
  if (read.kind === "failed") return { state: "unavailable", configured: null, enabled: null, effective: null, labels };
  const live = listing.filter((row) => row.status !== "archived");
  return { state: read.kind === "legacy" ? "legacy" : "ok", configured: live.length, enabled: live.filter((row) => row.status === "active").length,
    effective: read.kind === "stored" ? effectiveSources(rows) : [...sportsFeeds], labels };
}
