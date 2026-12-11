import sharp from "sharp";
import { acquireSourceImage } from "@/lib/sports-news/image-acquisition";
import { describe, expect, it, vi } from "vitest";
import { buildFallbackQuery, candidateRelevant, createDerivativeCache, resolveStoryImage, type Acquire, type SearchCandidate, type SharedImageDeps } from "./shared-image";

vi.mock("server-only", () => ({}));
const acquire = acquireSourceImage as unknown as Acquire;

const item = { source: "x", url: "https://thanhnien.vn/a.htm", title: "Arsenal thắng Man City 2-1", summary: "s", publishedAt: 0, imageUrl: "https://images2.thanhnien.vn/r.jpg" };
const story = { storyId: "s1", item, entities: ["Arsenal", "Man City"], eventDate: "2026-12-10" };
const dns = async () => ["93.184.216.34"];
const noise = (w = 800, h = 600) => sharp({ create: { width: w, height: h, channels: 3, background: "#808080", noise: { type: "gaussian", mean: 128, sigma: 40 } } }).jpeg().toBuffer();
const jpg = async () => new Response(new Uint8Array(await noise()), { headers: { "content-type": "image/jpeg" } });
function net(routes: Record<string, () => Response | Promise<Response>>) {
  const seen: string[] = [];
  const fetchImpl = (async (u: URL | string) => { const url = String(u); seen.push(url); const k = Object.keys(routes).find((x) => url.includes(x)); return k ? routes[k]() : new Response("", { status: 404 }); }) as unknown as typeof fetch;
  return { fetchImpl, seen };
}
const cand = (o: Partial<SearchCandidate> = {}): SearchCandidate => ({ pageUrl: "https://club.example.com/news/1", imageUrl: "https://club.example.com/p.jpg", title: "Arsenal beat Man City", publishedDate: "2026-12-10", ...o });
const provider = (c: SearchCandidate[]) => { const search = vi.fn(async () => c); return { search }; };
const base = (fetchImpl: typeof fetch) => ({ acquire, acquisition: { fetchImpl, resolveHost: dns, allowedHosts: [] as string[] } });
const okRights = async (c: SearchCandidate) => ({ licence: "CC-BY-4.0", pageUrl: c.pageUrl });
const srch = (c: SearchCandidate[], o: Partial<SharedImageDeps> = {}): Partial<SharedImageDeps> => ({ search: provider(c), searchAllowedHosts: ["club.example.com"], verifyRights: okRights, ...o });

describe("resolveStoryImage", () => {
  it("valid RSS image: no article page request and no search", async () => {
    const { fetchImpl, seen } = net({ "r.jpg": jpg });
    const p = provider([cand()]);
    const r = await resolveStoryImage(story, { ...base(fetchImpl), search: p });
    expect(r).toMatchObject({ ok: true, stage: "rss" });
    expect(seen).toEqual(["https://images2.thanhnien.vn/r.jpg"]);
    expect(p.search).not.toHaveBeenCalled();
  });
  it("bad RSS image -> original article image; still no search", async () => {
    const { fetchImpl } = net({ "r.jpg": () => new Response("x", { status: 404 }), "a.htm": () => new Response(`<meta property="og:image" content="https://images2.thanhnien.vn/og.jpg">`, { headers: { "content-type": "text/html" } }), "og.jpg": jpg });
    const p = provider([cand()]);
    expect(await resolveStoryImage(story, { ...base(fetchImpl), search: p })).toMatchObject({ ok: true, stage: "article" });
    expect(p.search).not.toHaveBeenCalled();
  });
  it("search only after both fail; query from entities + date + title; default (no provider/allow-list/verifier) is disabled: no image, no network", async () => {
    const { fetchImpl, seen } = net({});
    const r = await resolveStoryImage({ ...story, item: { ...item, imageUrl: undefined } }, base(fetchImpl));
    expect(r).toMatchObject({ ok: false, reason: "no_valid_image", searched: false });
    expect(seen.every((u) => u.startsWith("https://thanhnien.vn/"))).toBe(true);
    expect(buildFallbackQuery(story)).toBe("Arsenal Man City 2026-12-10 thắng 2-1");
  });
  it("accepts a relevant, reusable, same-day public candidate after both fail", async () => {
    const { fetchImpl } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com/p.jpg": jpg });
    const r = await resolveStoryImage(story, { ...base(fetchImpl), ...srch([cand()]) });
    expect(r).toMatchObject({ ok: true, stage: "search", rights: { licence: "CC-BY-4.0" } });
  });
  it("rejects irrelevant, off-date, unknown/restricted rights, http, IP-literal and cross-story candidates (never downloaded)", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 404 }) });
    const bad = [cand({ title: "Chelsea v Liverpool" }), cand({ publishedDate: "2026-11-01" }), cand({ title: "Arsenal training" }), cand({ pageUrl: "https://evil.example.org/x", imageUrl: "https://evil.example.org/p.jpg" }),
      cand({ pageUrl: "http://club.example.com/x" }), cand({ pageUrl: "https://10.0.0.1/x", imageUrl: "https://10.0.0.1/p.jpg" }), cand({ publishedDate: undefined })];
    const r = await resolveStoryImage(story, { ...base(fetchImpl), ...srch(bad) });
    expect(r).toMatchObject({ ok: false });
    expect(seen.some((u) => u.includes("club.example.com") || u.includes("evil.example.org") || u.includes("10.0.0.1"))).toBe(false);
    expect(candidateRelevant(cand(), story)).toBe(true);
  });
  it("cross-story provenance: candidate image whose hint/URL names other teams is rejected by the FN12 check", async () => {
    const { fetchImpl } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com/p.jpg": jpg });
    const wrong = cand({ imageUrl: "https://club.example.com/u17-team.jpg" });
    expect(await resolveStoryImage(story, { ...base(fetchImpl), ...srch([wrong]) })).toMatchObject({ ok: false });
  });
  it("private-address host and redirect to private host are refused by the safe fetch", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com": () => new Response("", { status: 302, headers: { location: "https://169.254.169.254/p.jpg" } }) });
    const r = await resolveStoryImage(story, { acquire, acquisition: { fetchImpl, resolveHost: async (h: string) => (h === "club.example.com" ? ["10.0.0.5"] : dns()), allowedHosts: [] }, ...srch([cand()]) });
    expect(r).toMatchObject({ ok: false });
    expect(seen.some((u) => u.includes("169.254"))).toBe(false);
  });
  it("oversize RSS image does not stop the chain: the original article image is tried next (independent stages)", async () => {
    const big = { image: "", metadata: { bytes: 3 * 1024 * 1024, method: "rss_media" } };
    const art = { image: "", metadata: { bytes: 1000, method: "og_image" } };
    const calls: Array<string | undefined> = [];
    const stub = (async (it: { imageUrl?: string }) => { calls.push(it.imageUrl); return it.imageUrl ? big : art; }) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: stub })).toMatchObject({ ok: true, stage: "article" });
    expect(calls).toEqual([item.imageUrl, undefined]);
  });
  it("acquire throwing or oversize everywhere -> falls to (disabled) search, never throws", async () => {
    const boom = (async () => { throw new Error("net"); }) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: boom })).toEqual({ ok: false, reason: "no_valid_image", searched: false, query: buildFallbackQuery(story) });
    const big = (async () => ({ image: "", metadata: { bytes: 3 * 1024 * 1024, method: "og_image" } })) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: big })).toMatchObject({ ok: false });
  });
  it("search needs a configured allow-list AND an independent rights verifier; candidate URLs never extend the allow-list", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com/p.jpg": jpg });
    const p = provider([cand()]);
    expect(await resolveStoryImage(story, { ...base(fetchImpl), search: p, verifyRights: okRights })).toMatchObject({ ok: false, searched: false }); // no allow-list
    expect(await resolveStoryImage(story, { ...base(fetchImpl), search: p, searchAllowedHosts: ["club.example.com"] })).toMatchObject({ ok: false, searched: false }); // no verifier
    expect(p.search).not.toHaveBeenCalled();
    expect(await resolveStoryImage(story, { ...base(fetchImpl), ...srch([cand()], { verifyRights: async () => null }) })).toMatchObject({ ok: false, searched: true }); // page shows no licence
    expect(seen.some((u) => u.includes("club.example.com"))).toBe(false);
  });
  it("query keeps entities + date even with a very long title/summary, bounded at a word boundary", () => {
    const long = { ...story, item: { ...item, title: "tin ".repeat(200), summary: "chitiet ".repeat(200) } };
    const q = buildFallbackQuery(long);
    expect(q.length).toBeLessThanOrEqual(200);
    expect(q.startsWith("Arsenal Man City 2026-12-10")).toBe(true);
    expect(buildFallbackQuery({ ...story, item: { ...item, summary: "Pháo thủ đánh bại chủ nhà Etihad" } })).toContain("Etihad");
  });
  it("candidate relevance: both entities as whole words, date +-3 days, otherwise rejected", () => {
    expect(candidateRelevant(cand({ title: "Arsenal fans", description: "Man City lost" }), story)).toBe(true);
    expect(candidateRelevant(cand({ title: "Arsenal only" }), story)).toBe(false);
    expect(candidateRelevant(cand({ title: "Arsenalia beat Man Citys" }), story)).toBe(false);
    expect(candidateRelevant(cand({ publishedDate: "2026-12-14" }), story)).toBe(false);
    expect(candidateRelevant(cand({ publishedDate: "2026-12-13" }), story)).toBe(true);
  });
});

describe("derivative cache", () => {
  it("builds once per (original hash, spec) and is shared across channels", async () => {
    const cache = createDerivativeCache<string>();
    const build = vi.fn(async () => "bytes");
    const h = "a".repeat(64);
    await Promise.all([1, 2, 3].map(() => cache.get(h, "telegram_photo", build)));
    await cache.get(h, "telegram_photo", build);
    expect(build).toHaveBeenCalledTimes(1);
    await cache.get(h, "discord_image", build);
    await cache.get("b".repeat(64), "telegram_photo", build);
    expect(cache.size).toBe(3);
  });
});
