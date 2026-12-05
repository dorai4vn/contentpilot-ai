import { describe, expect, it, vi } from "vitest";
import { classifyFeedFailure, collectSportsNews, parseSportsFeed } from "./feeds";
import { calculateNewsScore } from "./scoring";

const source = { name: "Tuổi Trẻ", url: "https://tuoitre.vn/rss/the-thao.rss" };
const now = Date.parse("2026-11-26T20:00:00+07:00");

describe("sports news RSS", () => {
  it("normalizes Vietnamese feed dates, HTML and source URLs", () => {
    const xml = `<rss><channel><item>
      <title><![CDATA[B&oacute;ng đ&aacute; Việt Nam]]></title>
      <description><![CDATA[<p>Tin về chung kết.</p>]]></description>
      <link><![CDATA[https://tuoitre.vn/the-thao.htm?utm_source=rss#x]]></link>
      <pubDate>11/26/2026 7:00:00 PM</pubDate>
    </item></channel></rss>`;
    expect(parseSportsFeed(xml, source, now)).toEqual([{
      title: "Bóng đá Việt Nam",
      summary: "Tin về chung kết.",
      source: "Tuổi Trẻ",
      url: "https://tuoitre.vn/the-thao.htm",
      publishedAt: Date.parse("2026-11-26T19:00:00+07:00"),
    }]);
    expect(parseSportsFeed(xml, source, now + 3 * 24 * 60 * 60 * 1000)).toEqual([]);
    expect(parseSportsFeed(xml.replace("tuoitre.vn/the-thao", "example.org/the-thao"), source, now)).toEqual([]);
  });

  it("rejects document types and external entities", () => {
    expect(() => parseSportsFeed("<!DOCTYPE rss><rss><channel/></rss>", source, now)).toThrow("invalid_sports_feed");
  });
});

describe("sports news scoring", () => {
  const assessment = { playerPopularity: 2, teamPopularity: 8, competitionPopularity: 9, eventImportance: 9, engagement: 9, reason: "Chung kết" };

  it("ranks a major current event above the default threshold and reduces the rank with age", () => {
    expect(calculateNewsScore(assessment, now, now)).toBe(9.3);
    expect(calculateNewsScore(assessment, now - 48 * 60 * 60 * 1000, now)).toBe(6.7);
    expect(calculateNewsScore({ ...assessment, eventImportance: 3 }, now, now)).toBeLessThan(8);
  });
});

it("parses Vietnam-local RSS timestamps and reads competition categories on Bong Da 24h", () => {
  const source = { name: "Bóng Đá 24h", url: "https://bongda24h.vn/RSS/488.rss", localDateFormat: "year-first" as const };
  const xml = `<rss><channel><item>
  <title>Tin bóng đá</title><link>https://bongda24h.vn/tin-bong-da.html</link>
  <description>Tóm tắt</description><category>Ngoại hạng Anh</category><category>Cúp C1</category>
  <pubDate>2026/11/26 19:00:00</pubDate></item></channel></rss>`;
  expect(parseSportsFeed(xml, source, now)).toMatchObject([{
    categories: "Ngoại hạng Anh, Cúp C1", publishedAt: Date.parse("2026-11-26T19:00:00+07:00"),
  }]);
});

describe("FN12 per-feed progress", () => {
  it("emits one real event per feed with the ACCEPTED count, and a throwing callback never affects collection", async () => {
    const { collectSportsNews } = await import("./feeds");
    const { sportsFeeds } = await import("./sources");
    const now = Date.parse("2026-11-29T05:00:00Z");
    const xml = `<?xml version="1.0"?><rss><channel><item><title>A</title><link>https://tuoitre.vn/a-1.htm</link><description>d</description><pubDate>Sun, 29 Nov 2026 04:00:00 GMT</pubDate></item><item><title>no link</title><description>d</description></item></channel></rss>`;
    const fetchMock = vi.spyOn(globalThis, "fetch").mockImplementation(async (input) =>
      String(input).includes("tuoitre") ? new Response(xml) : new Response("nope", { status: 503 }));
    const events: { index: number; ok: boolean; accepted: number }[] = [];
    const result = await collectSportsNews(now, (progress) => { events.push(progress); throw new Error("observer bug"); });
    fetchMock.mockRestore();
    expect(events).toHaveLength(sportsFeeds.length);
    const tuoi = events.find((event) => event.index === sportsFeeds.findIndex((feed) => feed.name === "Tuổi Trẻ"))!;
    expect(tuoi).toMatchObject({ ok: true, accepted: 1 });
    expect(events.filter((event) => !event.ok)).toHaveLength(sportsFeeds.length - 1);
    expect(result.articles).toHaveLength(1);
  });
});

describe("FN12 feed failure classification (fixed codes, never raw messages)", () => {
  it("maps parse, http, size, timeout and network failures", () => {
    expect(() => parseSportsFeed("<rss><channel>", { name: "S", url: "https://a.vn/rss" }, Date.now())).toThrow("invalid_sports_feed");
    expect(classifyFeedFailure(new Error("invalid_sports_feed"))).toBe("parse");
    expect(classifyFeedFailure(new Error("sports_feed_unavailable"))).toBe("http");
    expect(classifyFeedFailure(new Error("sports_feed_too_large"))).toBe("too_large");
    expect(classifyFeedFailure(Object.assign(new Error("x"), { name: "TimeoutError" }))).toBe("timeout");
    expect(classifyFeedFailure(new TypeError("fetch failed"))).toBe("network");
    expect(classifyFeedFailure(new Error("https://secret?token=1"))).toBe("other");
  });
});

describe("CP02.1 custom sources in collectSportsNews", () => {
  const custom = { name: "Blog", url: "https://blog.example.com/rss.xml", custom: true as const };
  it("fetches custom sources only through the injected guarded fetcher and never touches global fetch", async () => {
    const globalFetch = vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("no network in tests"));
    const now = Date.parse("2026-12-05T08:00:00Z");
    const xml = `<?xml version="1.0"?><rss><channel><item><title>Arsenal win</title><link>https://blog.example.com/a1</link><description>Arsenal beat Spurs</description><pubDate>Sat, 05 Dec 2026 07:00:00 GMT</pubDate></item></channel></rss>`;
    const fetched: string[] = [];
    const seen: unknown[] = [];
    const result = await collectSportsNews(now, (p) => seen.push(p), [custom], async (url) => { fetched.push(url); return xml; });
    expect(fetched).toEqual([custom.url]);
    expect(globalFetch).not.toHaveBeenCalled();
    expect(result.articles).toHaveLength(1);
    expect(result.unavailableSources).toEqual([]);
    expect(seen).toMatchObject([{ index: 0, ok: true, accepted: 1 }]);
    globalFetch.mockRestore();
  });
  it("a blocked/failed custom source is reported with a fixed failure code and does not stop other sources", async () => {
    const result = await collectSportsNews(Date.now(), undefined, [custom], async () => { throw new TypeError("blocked_address"); });
    expect(result.articles).toEqual([]);
    expect(result.unavailableSources).toEqual(["Blog"]);
    expect(classifyFeedFailure(new TypeError("blocked_address"))).toBe("network");
  });
  it("drops items whose link is on another host than the custom feed (no cross-host article injection)", async () => {
    const now = Date.parse("2026-12-05T08:00:00Z");
    const xml = `<?xml version="1.0"?><rss><channel><item><title>Evil</title><link>https://evil.example.net/a</link><description>x y</description><pubDate>Sat, 05 Dec 2026 07:00:00 GMT</pubDate></item></channel></rss>`;
    const result = await collectSportsNews(now, undefined, [custom], async () => xml);
    expect(result.articles).toEqual([]);
  });
});
