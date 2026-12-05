import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { effectiveSources, listSources, readStored, summarizeSources, type StoredSource } from "./rss-sources";
import { feedKey, sportsFeeds } from "./sources";

const row = (over: Partial<StoredSource>): StoredSource => ({ kind: "custom", feed_key: "aaaaaaa1", name: "Blog", section: null, url: "https://blog.example.com/f.xml", status: "active", version: 1, updated_at: "2026-12-05T00:00:00Z", ...over });

describe("effectiveSources (FN12 preserved)", () => {
  it("with no stored rows, or when the store cannot be read, scans exactly the 11 built-in feeds in the original order", () => {
    expect(effectiveSources([])).toEqual(sportsFeeds);
    expect(effectiveSources(null)).toEqual(sportsFeeds);
    expect(sportsFeeds).toHaveLength(11);
  });
  it("adds active custom sources after the built-ins, flagged custom, without duplicates", () => {
    const sources = effectiveSources([row({}), row({ feed_key: "aaaaaaa1" }), row({ feed_key: "aaaaaaa2", name: "Off", status: "disabled" }), row({ feed_key: "aaaaaaa3", status: "archived" })]);
    expect(sources).toHaveLength(12);
    expect(sources.slice(0, 11)).toEqual(sportsFeeds);
    expect(sources[11]).toMatchObject({ name: "Blog", custom: true });
  });
  it("a disabled built-in is skipped; it is never deleted from the listing", () => {
    const key = feedKey(sportsFeeds[3].url);
    const stored = [row({ kind: "builtin", feed_key: key, name: null, url: null, status: "disabled" })];
    expect(effectiveSources(stored)).toHaveLength(10);
    expect(effectiveSources(stored).some((s) => s.url === sportsFeeds[3].url)).toBe(false);
    const listing = listSources(stored);
    expect(listing).toHaveLength(11);
    expect(listing.find((r) => r.key === key)).toMatchObject({ status: "disabled", kind: "builtin" });
  });
  it("ignores malformed/non-https stored rows and never exceeds 20 sources", () => {
    const many = Array.from({ length: 15 }, (_, i) => row({ feed_key: `bbbbbbb${i.toString(16)}`, url: `https://s${i}.example.com/f.xml` }));
    expect(effectiveSources(many)).toHaveLength(20);
    expect(effectiveSources([row({ url: "http://blog.example.com/f.xml" }), row({ url: null })])).toHaveLength(11);
  });
  it("lists archived custom sources last, kept (history preserved)", () => {
    const listing = listSources([row({ status: "archived" }), row({ feed_key: "aaaaaaa9", url: "https://z.example.com/f.xml" })]);
    expect(listing.map((r) => r.status).slice(-2)).toEqual(["active", "archived"]);
  });
});

describe("source read classification and summary (CP02.1 QC)", () => {
  const ok = (rows: unknown) => ({ data: rows, error: null });
  it("only an explicit missing RPC is legacy; every other problem is failed", () => {
    expect(readStored({ data: null, error: { code: "PGRST202" } }).kind).toBe("legacy");
    expect(readStored({ data: null, error: { code: "42883" } }).kind).toBe("legacy");
    for (const bad of [{ data: null, error: { code: "57014" } }, { data: null, error: { message: "x" } }, { data: null, error: "x" }, { data: null, error: null }, { data: {}, error: null }, { data: [{}], error: null }, null, undefined])
      expect(readStored(bad as never).kind).toBe("failed");
  });
  it("summary: dynamic configured/enabled counts, unknown stays unknown, archived is not configured", () => {
    const rows = [row({ feed_key: "a1" }), row({ feed_key: "a2", status: "disabled", name: "Off", url: "https://o.example.com/f.xml" }),
      row({ feed_key: "a3", status: "archived", name: "Old", url: "https://old.example.com/f.xml" }),
      { ...row({ kind: "builtin", feed_key: feedKey(sportsFeeds[0].url), name: null, url: null, section: null }), status: "disabled" }];
    const s = summarizeSources(readStored(ok(rows)));
    expect(s).toMatchObject({ state: "ok", configured: 13, enabled: 11 });
    expect(s.effective).toHaveLength(11);
    expect(s.labels.get("a3")).toBe("Old"); // historical label kept for archived sources
    expect(summarizeSources(readStored({ data: null, error: { code: "57014" } }))).toMatchObject({ state: "unavailable", configured: null, enabled: null, effective: null });
    expect(summarizeSources(readStored({ data: null, error: { code: "PGRST202" } }))).toMatchObject({ state: "legacy", configured: 11, enabled: 11 });
  });
  it("the scan list never exceeds the FN12 cap", () => {
    const many = Array.from({ length: 30 }, (_, i) => row({ feed_key: `b${i}`.padEnd(8, "0"), name: `S${i}`, url: `https://s${i}.example.com/f.xml` }));
    expect(effectiveSources(many).length).toBeLessThanOrEqual(20);
  });
});

describe("built-in catalogue parity with the database (CP02.1)", () => {
  const sql = readFileSync("supabase/migrations/20261205090000_rss_source_management.sql", "utf8");
  const block = sql.slice(sql.indexOf("function contentpilot_private.rss_builtin_urls"), sql.indexOf("function contentpilot_private.rss_builtin_keys"));
  const dbUrls = [...block.matchAll(/'(https:\/\/[^']+)'/g)].map((m) => m[1]);
  it("the database mirrors exactly the 11 code catalogue URLs", () => {
    expect(dbUrls).toHaveLength(11);
    expect([...dbUrls].sort()).toEqual(sportsFeeds.map((f) => f.url).sort());
  });
  it("derived built-in keys are the 11 feedKey() values (also hard-coded in tests/db/98b_rss_sources.sql)", () => {
    const test = readFileSync("tests/db/98b_rss_sources.sql", "utf8");
    for (const feed of sportsFeeds) expect(test).toContain(`'${feedKey(feed.url)}'`);
  });
});
