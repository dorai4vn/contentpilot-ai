import sharp from "sharp";
import { acquireSourceImage } from "@/lib/sports-news/image-acquisition";
import { describe, expect, it, vi } from "vitest";
import { buildFallbackQuery, candidateRelevant, createDerivativeCache, resolveStoryImage, type Acquire, type SearchCandidate } from "./shared-image";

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
const cand = (o: Partial<SearchCandidate> = {}): SearchCandidate => ({ pageUrl: "https://club.example.com/news/1", imageUrl: "https://club.example.com/p.jpg", title: "Arsenal beat Man City", publishedDate: "2026-12-10", rights: "reusable", ...o });
const provider = (c: SearchCandidate[]) => { const search = vi.fn(async () => c); return { search }; };
const base = (fetchImpl: typeof fetch) => ({ acquire, acquisition: { fetchImpl, resolveHost: dns, allowedHosts: [] as string[] } });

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
  it("search only after both fail; query from title + entities + date; default provider is disabled (no image, no network)", async () => {
    const { fetchImpl, seen } = net({});
    const r = await resolveStoryImage({ ...story, item: { ...item, imageUrl: undefined } }, base(fetchImpl));
    expect(r).toMatchObject({ ok: false, reason: "no_valid_image", searched: true });
    expect(seen.every((u) => u.startsWith("https://thanhnien.vn/"))).toBe(true);
    expect(buildFallbackQuery(story)).toBe("Arsenal thắng Man City 2-1 2026-12-10");
  });
  it("accepts a relevant, reusable, same-day public candidate after both fail", async () => {
    const { fetchImpl } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com/p.jpg": jpg });
    const r = await resolveStoryImage(story, { ...base(fetchImpl), search: provider([cand()]) });
    expect(r).toMatchObject({ ok: true, stage: "search" });
  });
  it("rejects irrelevant, off-date, unknown/restricted rights, http, IP-literal and cross-story candidates (never downloaded)", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 404 }) });
    const bad = [cand({ title: "Chelsea v Liverpool" }), cand({ publishedDate: "2026-11-01" }), cand({ rights: "unknown" }), cand({ rights: "restricted" }),
      cand({ pageUrl: "http://club.example.com/x" }), cand({ pageUrl: "https://10.0.0.1/x", imageUrl: "https://10.0.0.1/p.jpg" }), cand({ publishedDate: undefined })];
    const r = await resolveStoryImage(story, { ...base(fetchImpl), search: provider(bad) });
    expect(r).toMatchObject({ ok: false });
    expect(seen.some((u) => u.includes("example.com") || u.includes("10.0.0.1"))).toBe(false);
    expect(candidateRelevant(cand(), story)).toBe(true);
  });
  it("cross-story provenance: candidate image whose hint/URL names other teams is rejected by the FN12 check", async () => {
    const { fetchImpl } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com/p.jpg": jpg });
    const wrong = cand({ imageUrl: "https://club.example.com/u17-team.jpg" });
    expect(await resolveStoryImage(story, { ...base(fetchImpl), search: provider([wrong]) })).toMatchObject({ ok: false });
  });
  it("private-address host and redirect to private host are refused by the safe fetch", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 404 }), "club.example.com": () => new Response("", { status: 302, headers: { location: "https://169.254.169.254/p.jpg" } }) });
    const r = await resolveStoryImage(story, { acquire, acquisition: { fetchImpl, resolveHost: async (h: string) => (h === "club.example.com" ? ["10.0.0.5"] : dns()), allowedHosts: [] }, search: provider([cand()]) });
    expect(r).toMatchObject({ ok: false });
    expect(seen.some((u) => u.includes("169.254"))).toBe(false);
  });
  it("oversize original (>2 MiB, D-7) is refused", async () => {
    const big = (async () => ({ image: "", metadata: { bytes: 3 * 1024 * 1024, method: "rss_media" } })) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: big })).toEqual({ ok: false, reason: "original_too_large", searched: false });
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
