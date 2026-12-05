import { describe, expect, it } from "vitest";

import { effectiveSources, listSources, type StoredSource } from "./rss-sources";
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
