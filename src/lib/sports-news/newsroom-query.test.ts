import { describe, expect, it } from "vitest";

import { NEWSROOM_SOURCES, decodeCursor, encodeCursor, newsroomHref, newsroomSources, parseDubaiDay, parseNewsroomQuery, sanitizeSearch } from "./newsroom-query";
import { sportsFeeds } from "./sources";

// 2026-12-04 10:00 Dubai = 06:00 UTC
const NOW = Date.parse("2026-12-04T06:00:00Z");
const parse = (raw: Record<string, string | string[] | undefined>) => parseNewsroomQuery(raw, NOW);
const CURSOR = { dir: "older" as const, createdAt: "2026-12-03T21:30:00.123456+00:00", projectId: "7c100000-0000-0000-0000-000000000001", sourceUrl: "https://tuoitre.vn/a,b(c).htm" };

describe("parseNewsroomQuery", () => {
  it("defaults to the visible 7 Dubai-day window, open-ended, no cursor, nothing rejected", () => {
    const { query, rejected } = parse({});
    expect(rejected).toEqual([]);
    expect(query).toMatchObject({ q: null, source: null, status: null, cursor: null, days: 7, from: "2026-11-28", to: null, toInstant: null });
    expect(query.fromInstant).toBe("2026-11-27T20:00:00.000Z");
  });

  it("uses the Dubai calendar day, not UTC, around midnight", () => {
    // 2026-12-03 21:00 UTC is already 04/12 01:00 in Dubai
    expect(parseNewsroomQuery({}, Date.parse("2026-12-03T21:00:00Z")).query.from).toBe("2026-11-28");
    expect(parseNewsroomQuery({}, Date.parse("2026-12-03T19:00:00Z")).query.from).toBe("2026-11-27");
  });

  it("accepts the 30 day preset and rejects other day counts", () => {
    expect(parse({ days: "30" }).query).toMatchObject({ days: 30, from: "2026-11-05" });
    expect(parse({ days: "90" })).toMatchObject({ rejected: ["days"], query: { days: 7 } });
    expect(parse({ days: "7abc" }).rejected).toEqual(["days"]);
  });

  it("converts an explicit Dubai range to UTC instants (UTC+4, end exclusive)", () => {
    const { query } = parse({ from: "2026-12-03", to: "2026-12-03" });
    expect(query).toMatchObject({ days: null, from: "2026-12-03", to: "2026-12-03" });
    expect(query.fromInstant).toBe("2026-12-02T20:00:00.000Z");
    expect(query.toInstant).toBe("2026-12-03T20:00:00.000Z");
  });

  it("allows exactly 30 days and rejects 31, reversed and impossible dates (falls back to the default window)", () => {
    expect(parse({ from: "2026-11-01", to: "2026-11-30" }).rejected).toEqual([]);
    for (const raw of [{ from: "2026-11-01", to: "2026-12-01" }, { from: "2026-12-05", to: "2026-12-01" }, { from: "2024-01-01", to: "2026-01-01" }]) {
      const r = parse(raw);
      expect(r.rejected).toEqual(["from", "to"]);
      expect(r.query).toMatchObject({ days: 7, to: null });
    }
    expect(parseDubaiDay("2026-02-31")).toBeNull();
    expect(parse({ from: "2026-02-31" }).rejected).toEqual(["from"]);
  });

  it("derives the missing bound so the window stays bounded to 30 days", () => {
    expect(parse({ from: "2026-11-01" }).query).toMatchObject({ days: null, from: "2026-11-01", to: "2026-11-30" });
    expect(parse({ to: "2026-11-30" }).query).toMatchObject({ days: null, from: "2026-11-01", to: "2026-11-30" });
  });

  it("only accepts catalogue sources and known statuses; removed params (sort/min/max/page) are ignored", () => {
    expect(parse({ source: "tuoitre.vn" }).query.source).toBe("tuoitre.vn");
    expect(parse({ source: "evil.example" }).rejected).toEqual(["source"]);
    expect(parse({ status: "pending" }).query.status).toBe("pending");
    expect(parse({ status: "pending);drop" }).rejected).toEqual(["status"]);
    expect(parse({ sort: "score", min: "9", page: "7" }).rejected).toEqual([]);
  });

  it("strips filter/LIKE syntax from search text and caps its length", () => {
    expect(sanitizeSearch("a,b)c(d%e_f*g\\h\"i")).toBe("a b c d e f g h i");
    expect(sanitizeSearch("x".repeat(500))).toHaveLength(80);
    expect(parse({ q: "  Nam Định  " }).query.q).toBe("Nam Định");
    expect(parse({ q: "%%__" }).query.q).toBeNull();
  });

  it("round-trips a cursor and rejects anything malformed", () => {
    const enc = encodeCursor(CURSOR);
    expect(decodeCursor(enc)).toEqual(CURSOR);
    expect(parse({ cursor: enc }).query.cursor).toEqual(CURSOR);
    const bad = (v: unknown) => `o.${Buffer.from(JSON.stringify(v)).toString("base64url")}`;
    for (const c of ["", "x", "o.", "o.!!", "z.AAAA", bad(["nope", CURSOR.projectId, CURSOR.sourceUrl]), bad([CURSOR.createdAt, "not-a-uuid", CURSOR.sourceUrl]),
      bad([CURSOR.createdAt, CURSOR.projectId, "javascript:alert(1)"]), bad([CURSOR.createdAt, CURSOR.projectId]), bad({}), "o." + "A".repeat(4000)]) {
      expect(decodeCursor(c)).toBeNull();
    }
    expect(parse({ cursor: "garbage" })).toMatchObject({ rejected: ["cursor"], query: { cursor: null } });
  });

  it("builds stable links that drop defaults and drop the cursor when a filter changes", () => {
    const { query } = parse({ q: "salah", status: "sent", cursor: encodeCursor(CURSOR) });
    expect(newsroomHref("/n", query)).toBe("/n?q=salah&status=sent");
    expect(newsroomHref("/n", query, { cursor: CURSOR })).toBe(`/n?q=salah&status=sent&cursor=${encodeURIComponent(encodeCursor(CURSOR))}`);
    expect(newsroomHref("/n", parse({}).query)).toBe("/n");
    expect(newsroomHref("/n", parse({ days: "30" }).query)).toBe("/n?days=30");
    expect(newsroomHref("/n", parse({ from: "2026-11-01", to: "2026-11-10" }).query)).toBe("/n?from=2026-11-01&to=2026-11-10");
  });
});

describe("newsroom sources", () => {
  const custom = [...sportsFeeds, { name: "VnExpress", url: "https://vnexpress.net/rss/the-thao.rss", custom: true as const },
    { name: "Dân Trí", url: "https://dantri.com.vn/rss/the-thao.rss", custom: true as const }, { name: "Bad", url: "http://plain.example/rss" }];

  it("lists one option per host, built-ins first, then custom sources (https only)", () => {
    expect(NEWSROOM_SOURCES.map((s) => s.host)).toEqual(["bongda24h.vn", "bongda.com.vn", "thethao247.vn", "tuoitre.vn", "thanhnien.vn"]);
    const hosts = newsroomSources(custom).map((s) => s.host);
    expect(hosts).toEqual([...NEWSROOM_SOURCES.map((s) => s.host), "vnexpress.net", "dantri.com.vn"]);
  });

  it("accepts a custom source only when it is in the configured list, and resolves its origin", () => {
    const sources = newsroomSources(custom);
    expect(parseNewsroomQuery({ source: "vnexpress.net" }, NOW, sources)).toMatchObject({ rejected: [], query: { source: "vnexpress.net", sourceOrigin: "https://vnexpress.net" } });
    expect(parseNewsroomQuery({ source: "vnexpress.net" }, NOW).rejected).toEqual(["source"]);
    expect(parseNewsroomQuery({ source: "plain.example" }, NOW, sources).rejected).toEqual(["source"]);
    expect(parseNewsroomQuery({ source: "tuoitre.vn" }, NOW).query.sourceOrigin).toBe("https://tuoitre.vn");
  });
});
