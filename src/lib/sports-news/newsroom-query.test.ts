import { describe, expect, it } from "vitest";

import { newsroomHref, parseDubaiDay, parseNewsroomQuery, sanitizeSearch } from "./newsroom-query";

const parse = (raw: Record<string, string | string[] | undefined>) => parseNewsroomQuery(raw);

describe("parseNewsroomQuery", () => {
  it("defaults: newest, page 1, no filters, nothing rejected", () => {
    const { query, rejected } = parse({});
    expect(rejected).toEqual([]);
    expect(query).toMatchObject({ q: null, source: null, status: null, sort: "newest", page: 1, minScore: null, maxScore: null, fromInstant: null });
  });

  it("converts Dubai calendar days to UTC instants (UTC+4, end exclusive)", () => {
    const { query } = parse({ from: "2026-12-03", to: "2026-12-03" });
    expect(query.fromInstant).toBe("2026-12-02T20:00:00.000Z");
    expect(query.toInstant).toBe("2026-12-03T20:00:00.000Z");
  });

  it("rejects impossible dates, reversed and over-long ranges", () => {
    expect(parseDubaiDay("2026-02-31")).toBeNull();
    expect(parseDubaiDay("2026-13-01")).toBeNull();
    expect(parse({ from: "2026-02-31" }).rejected).toEqual(["from"]);
    const reversed = parse({ from: "2026-12-05", to: "2026-12-01" });
    expect(reversed.rejected).toEqual(["from", "to"]);
    expect(reversed.query.fromInstant).toBeNull();
    expect(parse({ from: "2024-01-01", to: "2026-01-01" }).rejected).toEqual(["from", "to"]);
  });

  it("validates score range and rejects out-of-range, malformed and reversed", () => {
    expect(parse({ min: "7.5", max: "9" }).query).toMatchObject({ minScore: 7.5, maxScore: 9 });
    expect(parse({ min: "11" }).rejected).toEqual(["min"]);
    expect(parse({ max: "abc" }).rejected).toEqual(["max"]);
    expect(parse({ min: "8", max: "3" }).rejected).toEqual(["min", "max"]);
  });

  it("only accepts catalogue sources, known statuses and sorts", () => {
    expect(parse({ source: "tuoitre.vn" }).query.source).toBe("tuoitre.vn");
    expect(parse({ source: "evil.example" }).rejected).toEqual(["source"]);
    expect(parse({ status: "pending" }).query.status).toBe("pending");
    expect(parse({ status: "pending);drop" }).rejected).toEqual(["status"]);
    expect(parse({ sort: "random" }).rejected).toEqual(["sort"]);
  });

  it("bounds the page number", () => {
    expect(parse({ page: "3" }).query.page).toBe(3);
    for (const bad of ["0", "-1", "1.5", "201", "99999999", "x"]) expect(parse({ page: bad }).rejected).toEqual(["page"]);
    expect(parse({ page: ["2", "9"] }).query.page).toBe(2);
  });

  it("strips filter/LIKE syntax from search text and caps its length", () => {
    expect(sanitizeSearch("a,b)c(d%e_f*g\\h\"i")).toBe("a b c d e f g h i");
    expect(sanitizeSearch("x".repeat(500))).toHaveLength(80);
    expect(parse({ q: "  Nam Định  " }).query.q).toBe("Nam Định");
    expect(parse({ q: "%%__" }).query.q).toBeNull();
  });

  it("builds stable links that drop defaults", () => {
    const { query } = parse({ q: "salah", status: "sent", page: "2" });
    expect(newsroomHref("/n", query)).toBe("/n?q=salah&status=sent&page=2");
    expect(newsroomHref("/n", query, { page: 1 })).toBe("/n?q=salah&status=sent");
    expect(newsroomHref("/n", parse({}).query)).toBe("/n");
  });
});
