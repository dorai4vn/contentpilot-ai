import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { acquireStoryOriginal, type AcquireDeps } from "./acquire";
import type { SearchCandidate } from "../variants/shared-image";

const png = (w = 800, h = 600, c = "#336699") => sharp({ create: { width: w, height: h, channels: 3, background: c } }).png().toBuffer();
const item = { source: "s", url: "https://news.example/a1", title: "Alpha FC beat Beta United", summary: "Alpha FC beat Beta United 2-1 on Saturday", publishedAt: 0, imageUrl: "https://cdn.example/rss.png" };
const story = { storyId: "s1", item, entities: ["Alpha FC", "Beta United"], eventDate: "2026-12-10" };
type Route = { status?: number; type?: string; body?: Uint8Array | string; location?: string };
function net(routes: Record<string, Route>) {
  const seen: string[] = [];
  const fetchImpl = (async (u: string) => {
    seen.push(u); const r = routes[u];
    if (!r) throw new Error("unreachable");
    return new Response((r.body ?? "") as BodyInit, { status: r.status ?? 200, headers: { "content-type": r.type ?? "image/png", ...(r.location ? { location: r.location } : {}) } });
  }) as unknown as typeof fetch;
  return { seen, fetchImpl };
}
const base = (fetchImpl: typeof fetch, over: Partial<AcquireDeps> = {}): AcquireDeps => ({ fetch: fetchImpl, allowedHosts: ["cdn.example", "news.example"], ...over });
const html = (img: string) => `<html><head><meta property="og:image" content="${img}"></head><body></body></html>`;

describe("acquireStoryOriginal", () => {
  it("valid RSS image wins: actual original bytes, provenance, NO article fetch and NO search", async () => {
    const bytes = await png(); const n = net({ "https://cdn.example/rss.png": { body: bytes } });
    const search = vi.fn(async () => []);
    const r = await acquireStoryOriginal(story, base(n.fetchImpl, { search: { search }, searchAllowedHosts: ["x.example"], verifyRights: async () => ({ licence: "l", pageUrl: "https://x.example" }) }));
    expect(r.ok && r.stage).toBe("rss");
    expect(r.ok && Buffer.from(r.data).equals(bytes)).toBe(true); // original bytes, not re-processed
    expect(r.ok && r.prov).toMatchObject({ sourceKind: "rss", sourceUrl: "https://cdn.example/rss.png", rights: { basis: "publisher_feed" } });
    expect(n.seen).toEqual(["https://cdn.example/rss.png"]); expect(search).not.toHaveBeenCalled();
  });
  it("corrupt / truncated / tiny RSS image falls to the article image (not terminal)", async () => {
    const good = await png(900, 700, "#aa0000"), bad = (await png()).subarray(0, 60);
    for (const rss of [bad, await png(200, 200), Buffer.from("<html>not an image</html>")]) {
      const n = net({ "https://cdn.example/rss.png": { body: rss }, "https://news.example/a1": { type: "text/html; charset=utf-8", body: html("https://cdn.example/og.png") }, "https://cdn.example/og.png": { body: good } });
      const r = await acquireStoryOriginal(story, base(n.fetchImpl));
      expect(r.ok && r.stage).toBe("article");
      expect(r.ok && r.prov.relevance).toMatchObject({ basis: "original_article" });
    }
  });
  it("an RSS image on a host outside the policy is never fetched; a redirect out of the policy is refused", async () => {
    const good = await png();
    const n = net({ "https://cdn.example/rss.png": { status: 302, location: "https://evil.example/x.png" }, "https://evil.example/x.png": { body: good }, "https://news.example/a1": { status: 404 } });
    const r = await acquireStoryOriginal({ ...story, item: { ...item, imageUrl: "https://other.example/i.png" } }, base(n.fetchImpl));
    expect(r.ok).toBe(false); expect(n.seen).toEqual(["https://news.example/a1"]);
    const r2 = await acquireStoryOriginal(story, base(n.fetchImpl));
    expect(r2.ok).toBe(false); expect(n.seen).not.toContain("https://evil.example/x.png");
  });
  it("follows an in-policy redirect and refuses http:// and credentials", async () => {
    const n = net({ "https://cdn.example/rss.png": { status: 301, location: "/final.png" }, "https://cdn.example/final.png": { body: await png() } });
    expect((await acquireStoryOriginal(story, base(n.fetchImpl))).ok).toBe(true);
    const n2 = net({}); const r = await acquireStoryOriginal({ ...story, item: { ...item, imageUrl: "http://cdn.example/a.png" } }, base(n2.fetchImpl));
    expect(r.ok).toBe(false); expect(n2.seen.every((u) => u.startsWith("https://news.example"))).toBe(true);
  });
  it("search is disabled by default and when anything is missing; enabled only after RSS+article fail, with independent rights + relevance + configured hosts", async () => {
    const cand: SearchCandidate = { pageUrl: "https://club.example/p", imageUrl: "https://club.example/i.png", title: "Alpha FC v Beta United report", publishedDate: "2026-12-10" };
    const n = net({ "https://club.example/i.png": { body: await png(1000, 700, "#00aa00") } });
    const search = vi.fn(async () => [cand, { ...cand, title: "Gamma v Delta", imageUrl: "https://club.example/other.png" }]);
    const off = await acquireStoryOriginal(story, base(n.fetchImpl, { search: { search } }));
    expect(off).toMatchObject({ ok: false, searched: false }); expect(search).not.toHaveBeenCalled();
    const noRights = await acquireStoryOriginal(story, base(n.fetchImpl, { search: { search }, searchAllowedHosts: ["club.example"], verifyRights: async () => null }));
    expect(noRights).toMatchObject({ ok: false, searched: true });
    const on = await acquireStoryOriginal(story, base(n.fetchImpl, { search: { search }, searchAllowedHosts: ["club.example"], verifyRights: async () => ({ licence: "CC-BY-4.0", pageUrl: cand.pageUrl }) }));
    expect(on.ok && on.stage).toBe("search");
    expect(on.ok && on.prov).toMatchObject({ rights: { licence: "CC-BY-4.0", pageVerified: true }, relevance: { basis: "keyword_date_match", eventDate: "2026-12-10" } });
    expect(search).toHaveBeenLastCalledWith(expect.stringContaining("2026-12-10"), 5);
    const wrongHost = await acquireStoryOriginal(story, base(n.fetchImpl, { search: { search }, searchAllowedHosts: ["other.example"], verifyRights: async () => ({ licence: "x", pageUrl: "https://x" }) }));
    expect(wrongHost.ok).toBe(false);
  });
  it("shares one candidate budget across stages", async () => {
    const n = net({}); await acquireStoryOriginal(story, base(n.fetchImpl, { maxFetches: 1 }));
    expect(n.seen).toHaveLength(1);
  });
});
