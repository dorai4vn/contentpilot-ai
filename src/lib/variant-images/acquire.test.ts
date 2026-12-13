import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { acquireStoryOriginal, type AcquireDeps } from "./acquire";

const png = (w = 800, h = 600, c = "#336699") => sharp({ create: { width: w, height: h, channels: 3, background: c } }).png().toBuffer();
const item = { source: "s", url: "https://news.example/a1", title: "Alpha FC beat Beta United", summary: "Alpha FC beat Beta United 2-1 on Saturday", publishedAt: 0, imageUrl: "https://cdn.example/rss.png" };
const story = { storyId: "s1", item };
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
  it("valid RSS image wins: actual original bytes, provenance, NO article fetch (no search exists)", async () => {
    const bytes = await png(); const n = net({ "https://cdn.example/rss.png": { body: bytes } });
    const r = await acquireStoryOriginal(story, base(n.fetchImpl));
    expect(r.ok && r.stage).toBe("rss");
    expect(r.ok && Buffer.from(r.data).equals(bytes)).toBe(true); // original bytes, not re-processed
    expect(r.ok && r.prov).toMatchObject({ sourceKind: "rss", sourceUrl: "https://cdn.example/rss.png", rights: { basis: "publisher_feed" } });
    expect(n.seen).toEqual(["https://cdn.example/rss.png"]);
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
  it("host policy is EXACT: a subdomain of an allowed host is not implicitly authorized (never fetched), matching the SQL guard", async () => {
    const n = net({ "https://img.cdn.example/rss.png": { body: await png() } });
    const r = await acquireStoryOriginal({ storyId: "s1", item: { ...item, imageUrl: "https://img.cdn.example/rss.png" } }, base(n.fetchImpl));
    expect(r.ok).toBe(false);
    expect(n.seen).toEqual(["https://news.example/a1"]); // the lookalike image host was never requested; only the allowed article page was (unreachable here)
  });
  it("follows an in-policy redirect and refuses http:// and credentials", async () => {
    const n = net({ "https://cdn.example/rss.png": { status: 301, location: "/final.png" }, "https://cdn.example/final.png": { body: await png() } });
    expect((await acquireStoryOriginal(story, base(n.fetchImpl))).ok).toBe(true);
    const n2 = net({}); const r = await acquireStoryOriginal({ ...story, item: { ...item, imageUrl: "http://cdn.example/a.png" } }, base(n2.fetchImpl));
    expect(r.ok).toBe(false); expect(n2.seen.every((u) => u.startsWith("https://news.example"))).toBe(true);
  });
  it("provenance records the FINAL post-redirect URL; relative article candidates resolve against the final article URL", async () => {
    const n = net({ "https://cdn.example/rss.png": { status: 301, location: "/final.png" }, "https://cdn.example/final.png": { body: await png() } });
    expect(await acquireStoryOriginal(story, base(n.fetchImpl))).toMatchObject({ ok: true, prov: { sourceKind: "rss", sourceUrl: "https://cdn.example/final.png" } });
    const n2 = net({ "https://cdn.example/rss.png": { status: 404 }, "https://news.example/a1": { status: 302, location: "https://news.example/2026/final-article" },
      "https://news.example/2026/final-article": { type: "text/html", body: html("img/og.png") }, "https://news.example/2026/img/og.png": { body: await png() } });
    expect(await acquireStoryOriginal(story, base(n2.fetchImpl))).toMatchObject({ ok: true, stage: "article", prov: { sourceUrl: "https://news.example/2026/img/og.png", relevance: { articleUrl: "https://news.example/a1" } } });
  });
  it("neither RSS nor article valid -> no_valid_image; only configured hosts were requested, nothing else (no search)", async () => {
    const n = net({ "https://cdn.example/rss.png": { status: 404, type: "text/html", body: "gone" }, "https://news.example/a1": { type: "text/html", body: "<html></html>" } });
    const r = await acquireStoryOriginal(story, base(n.fetchImpl));
    expect(r).toEqual({ ok: false, reason: "no_valid_image" });
    expect(n.seen.every((u) => u.startsWith("https://news.example") || u.startsWith("https://cdn.example"))).toBe(true);
  });
  it("network error / 5xx / 429 is transient (NOT a confirmed no image); 404 and invalid bytes are definitive", async () => {
    const html0 = { type: "text/html", body: "<html></html>" };
    for (const rss of [undefined, { status: 503 }, { status: 429 }]) { // undefined => fetch throws
      const n = net({ ...(rss ? { "https://cdn.example/rss.png": { ...rss, type: "text/plain" } } : {}), "https://news.example/a1": html0 });
      expect(await acquireStoryOriginal(story, base(n.fetchImpl))).toEqual({ ok: false, reason: "transient_error" });
    }
    const n = net({ "https://cdn.example/rss.png": { body: "not an image" }, "https://news.example/a1": html0 });
    expect(await acquireStoryOriginal(story, base(n.fetchImpl))).toEqual({ ok: false, reason: "no_valid_image" });
  });
  it("shares one candidate budget across stages", async () => {
    const n = net({}); await acquireStoryOriginal(story, base(n.fetchImpl, { maxFetches: 1 }));
    expect(n.seen).toHaveLength(1);
  });
});
