import sharp from "sharp";
import { acquireSourceImage } from "@/lib/sports-news/image-acquisition";
import { describe, expect, it, vi } from "vitest";
import { createDerivativeCache, resolveStoryImage, type Acquire } from "./shared-image";

vi.mock("server-only", () => ({}));
const acquire = acquireSourceImage as unknown as Acquire;

const item = { source: "x", url: "https://thanhnien.vn/a.htm", title: "Arsenal thắng Man City 2-1", summary: "s", publishedAt: 0, imageUrl: "https://images2.thanhnien.vn/r.jpg" };
const story = { storyId: "s1", item };
const dns = async () => ["93.184.216.34"];
const noise = (w = 800, h = 600) => sharp({ create: { width: w, height: h, channels: 3, background: "#808080", noise: { type: "gaussian", mean: 128, sigma: 40 } } }).jpeg().toBuffer();
const jpg = async () => new Response(new Uint8Array(await noise()), { headers: { "content-type": "image/jpeg" } });
function net(routes: Record<string, () => Response | Promise<Response>>) {
  const seen: string[] = [];
  const fetchImpl = (async (u: URL | string) => { const url = String(u); seen.push(url); const k = Object.keys(routes).find((x) => url.includes(x)); return k ? routes[k]() : new Response("", { status: 404 }); }) as unknown as typeof fetch;
  return { fetchImpl, seen };
}
const base = (fetchImpl: typeof fetch) => ({ acquire, acquisition: { fetchImpl, resolveHost: dns, allowedHosts: [] as string[] } });

describe("resolveStoryImage (RSS -> article only; owner decision 2026-12-11 removed search)", () => {
  it("valid RSS image: no article page request", async () => {
    const { fetchImpl, seen } = net({ "r.jpg": jpg });
    expect(await resolveStoryImage(story, base(fetchImpl))).toMatchObject({ ok: true, stage: "rss" });
    expect(seen).toEqual(["https://images2.thanhnien.vn/r.jpg"]);
  });
  it("bad RSS image -> original article image", async () => {
    const { fetchImpl } = net({ "r.jpg": () => new Response("x", { status: 404 }), "a.htm": () => new Response(`<meta property="og:image" content="https://images2.thanhnien.vn/og.jpg">`, { headers: { "content-type": "text/html" } }), "og.jpg": jpg });
    expect(await resolveStoryImage(story, base(fetchImpl))).toMatchObject({ ok: true, stage: "article" });
  });
  it("neither RSS nor article yields an image: durable no_valid_image and NO request to any other host (no external search)", async () => {
    const { fetchImpl, seen } = net({});
    const r = await resolveStoryImage({ ...story, item: { ...item, imageUrl: undefined } }, base(fetchImpl));
    expect(r).toEqual({ ok: false, reason: "no_valid_image" });
    expect(seen.every((u) => u.startsWith("https://thanhnien.vn/"))).toBe(true);
    expect(Object.keys(r)).not.toContain("searched");
  });
  it("private-address host and redirect to private host are refused by the safe fetch", async () => {
    const { fetchImpl, seen } = net({ "thanhnien": () => new Response("", { status: 302, headers: { location: "https://169.254.169.254/p.jpg" } }) });
    const r = await resolveStoryImage(story, { acquire, acquisition: { fetchImpl, resolveHost: async (h: string) => (h === "thanhnien.vn" ? ["10.0.0.5"] : dns()), allowedHosts: [] } });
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
  it("acquire throwing or oversize everywhere -> no_valid_image, never throws", async () => {
    const boom = (async () => { throw new Error("net"); }) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: boom })).toEqual({ ok: false, reason: "no_valid_image" });
    const big = (async () => ({ image: "", metadata: { bytes: 3 * 1024 * 1024, method: "og_image" } })) as unknown as Acquire;
    expect(await resolveStoryImage(story, { acquire: big })).toMatchObject({ ok: false });
  });
  it("source has no search wiring (static acceptance)", async () => {
    const { readFileSync } = await import("node:fs");
    for (const f of ["src/lib/variants/shared-image.ts", "src/lib/variant-images/acquire.ts"]) {
      const code = readFileSync(f, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "");
      expect(code).not.toMatch(/SearchProvider|searchAllowedHosts|verifyRights|buildFallbackQuery|candidateRelevant|searched/);
    }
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
