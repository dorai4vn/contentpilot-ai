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
