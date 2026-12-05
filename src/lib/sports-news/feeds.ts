import { XMLParser, XMLValidator } from "fast-xml-parser";
import he from "he";

import { guardedFetchText } from "./safe-fetch";
import { feedKey, sportsFeeds, type SportsFeedSource } from "./sources";

export type SportsNewsItem = {
  source: string;
  url: string;
  title: string;
  summary: string;
  publishedAt: number;
  categories?: string;
  /** Image URL declared by the RSS item (media:content / media:thumbnail / enclosure). Unverified candidate only. */
  imageUrl?: string;
};

const parser = new XMLParser({ parseTagValue: false, processEntities: false });
const attributeParser = new XMLParser({ parseTagValue: false, processEntities: false, ignoreAttributes: false, attributeNamePrefix: "@_" });
const maxBytes = 512 * 1024;
const day = 24 * 60 * 60 * 1000;

function plainText(value: unknown, limit: number): string {
  if (typeof value !== "string") return "";
  return he.decode(value).replace(/<[^>]*>/g, " ").replace(/\s+/g, " ").trim().slice(0, limit);
}

function dateInVietnam(value: unknown, localDateFormat?: SportsFeedSource["localDateFormat"]): number {
  if (typeof value !== "string") return NaN;
  const date = value.replace(/\s/g, " ").trim();
  if (localDateFormat === "year-first") {
    const localTime = /^(\d{4})\/(\d{2})\/(\d{2}) (\d{2}:\d{2}:\d{2})$/.exec(date);
    if (localTime) {
      const [, year, month, dayOfMonth, time] = localTime;
      return Date.parse(`${year}-${month}-${dayOfMonth}T${time}+07:00`);
    }
  }
  const local = /^(\d{1,2})\/(\d{1,2})\/(\d{4}) (\d{1,2}):(\d{2}):(\d{2}) ?(AM|PM)$/i.exec(date);
  if (local) {
    const [, month, dayOfMonth, year, hour, minute, second, period] = local;
    const hour24 = Number(hour) % 12 + (period.toUpperCase() === "PM" ? 12 : 0);
    return Date.parse(`${year}-${month.padStart(2, "0")}-${dayOfMonth.padStart(2, "0")}T${String(hour24).padStart(2, "0")}:${minute}:${second}+07:00`);
  }
  return /(?:[+-]\d{2}:?\d{2}|GMT|UTC|Z)$/i.test(date) ? Date.parse(date) : NaN;
}

function sourceUrl(value: unknown, host: string): string | null {
  if (typeof value !== "string") return null;
  try {
    const url = new URL(he.decode(value.trim()));
    if (url.origin !== `https://${host}` || url.username || url.password || url.pathname === "/") return null;
    url.hash = "";
    for (const key of [...url.searchParams.keys()]) {
      if (/^(utm_|fbclid$|gclid$)/i.test(key)) url.searchParams.delete(key);
    }
    url.searchParams.sort();
    return url.href.length <= 240 ? url.href : null;
  } catch {
    return null;
  }
}

function rssMediaUrl(item: unknown): string | undefined {
  if (!item || typeof item !== "object") return undefined;
  const fields = item as Record<string, unknown>;
  for (const key of ["media:content", "media:thumbnail", "enclosure"]) {
    for (const entry of [fields[key] ?? []].flat()) {
      if (!entry || typeof entry !== "object") continue;
      const record = entry as Record<string, unknown>;
      const type = record["@_type"];
      const url = record["@_url"];
      if (typeof url !== "string" || url.length > 500 || (typeof type === "string" && !/^image\//i.test(type))) continue;
      if (key === "enclosure" && typeof type !== "string") continue;
      if (/^https:\/\//i.test(he.decode(url.trim()))) return he.decode(url.trim());
    }
  }
  return undefined;
}

export function parseSportsFeed(xml: string, source: SportsFeedSource, now: number): SportsNewsItem[] {
  if (/<!\s*(DOCTYPE|ENTITY)\b/i.test(xml) || XMLValidator.validate(xml) !== true) {
    throw new Error("invalid_sports_feed");
  }
  const channel = parser.parse(xml)?.rss?.channel;
  if (!channel || typeof channel !== "object") throw new Error("invalid_sports_feed");
  const items: unknown[] = [channel.item ?? []].flat();
  const mediaItems: unknown[] = [attributeParser.parse(xml)?.rss?.channel?.item ?? []].flat();
  const host = new URL(source.url).hostname;
  return items.slice(0, 100).flatMap((item, index) => {
    if (!item || typeof item !== "object") return [];
    const fields = item as Record<string, unknown>;
    const url = sourceUrl(fields.link, host);
    const title = plainText(fields.title, 300);
    const summary = plainText(fields.description, 2000);
    const publishedAt = dateInVietnam(fields.pubDate, source.localDateFormat);
    const categories = [fields.category ?? []].flat().map((value) => plainText(value, 150))
      .filter(Boolean).join(", ").slice(0, 300);
    if (!url || !title || !summary || !Number.isFinite(publishedAt) ||
      publishedAt < now - 2 * day || publishedAt > now + 5 * 60 * 1000) return [];
    return [{ source: source.name, url, title, summary, publishedAt, ...(categories ? { categories } : {}), ...(rssMediaUrl(mediaItems[index]) ? { imageUrl: rssMediaUrl(mediaItems[index]) } : {}) }];
  });
}

async function loadFeed(source: SportsFeedSource, now: number, fetchCustom: CustomFetcher): Promise<SportsNewsItem[]> {
  // CP02.1: user-added sources go through the SSRF-safe fetcher; the built-in catalogue path below is unchanged.
  if (source.custom) return parseSportsFeed(await fetchCustom(source.url, maxBytes), source, now);
  const response = await fetch(source.url, {
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(8000),
    headers: { accept: "application/rss+xml, application/xml, text/xml" },
  });
  if (!response.ok || !response.body) throw new Error("sports_feed_unavailable");
  let bytes = 0;
  let xml = "";
  const decoder = new TextDecoder();
  const reader = response.body.getReader();
  try {
    for (;;) {
      const chunk = await reader.read();
      if (chunk.done) break;
      bytes += chunk.value.byteLength;
      if (bytes > maxBytes) {
        await reader.cancel();
        throw new Error("sports_feed_too_large");
      }
      xml += decoder.decode(chunk.value, { stream: true });
    }
  } finally {
    reader.releaseLock();
  }
  return parseSportsFeed(xml + decoder.decode(), source, now);
}

export type CustomFetcher = (url: string, maxBytes: number) => Promise<string>;

/** Real per-feed outcome, emitted the moment each (parallel) feed settles. accepted = items kept by the parser filters. */
export type FeedFailure = "timeout" | "http" | "too_large" | "network" | "parse" | "other";
export type FeedProgress = { index: number; key: string; ok: boolean; durationMs: number; accepted: number; failure?: FeedFailure };

/** Maps a thrown error to a fixed code (never the raw message or URL). */
export function classifyFeedFailure(error: unknown): FeedFailure {
  const name = error instanceof Error ? error.name : "";
  const message = error instanceof Error ? error.message : "";
  if (name === "TimeoutError" || name === "AbortError") return "timeout";
  if (message === "sports_feed_unavailable") return "http";
  if (message === "sports_feed_too_large") return "too_large";
  if (message === "invalid_sports_feed") return "parse";
  if (error instanceof TypeError) return "network";
  return "other";
}

export async function collectSportsNews(
  now = Date.now(), onFeed?: (progress: FeedProgress) => void,
  sources: readonly SportsFeedSource[] = sportsFeeds, fetchCustom: CustomFetcher = (url, limit) => guardedFetchText(url, limit),
) {
  const results = await Promise.allSettled(sources.map(async (source, index) => {
    const started = Date.now();
    const report = (ok: boolean, accepted: number, failure?: FeedFailure) => {
      try { onFeed?.({ index, key: feedKey(source.url), ok, durationMs: Date.now() - started, accepted, ...(failure ? { failure } : {}) }); } catch { /* observability never affects collection */ }
    };
    try {
      const items = await loadFeed(source, now, fetchCustom);
      report(true, items.length);
      return items;
    } catch (error) {
      report(false, 0, classifyFeedFailure(error));
      throw error;
    }
  }));
  const available = results.flatMap((result) => result.status === "fulfilled" ? result.value : []);
  available.sort((first, second) => second.publishedAt - first.publishedAt);
  const seen = new Set<string>();
  const articles = available.filter((item) => {
    if (seen.has(item.url)) return false;
    seen.add(item.url);
    return true;
  });
  const unavailableSources = sources.filter((_, index) => results[index].status === "rejected").map(({ name, section }) => section ? `${name} · ${section}` : name);
  return { articles, unavailableSources };
}
