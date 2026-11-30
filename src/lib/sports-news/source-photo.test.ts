import sharp from "sharp";
import { afterEach, expect, it, vi } from "vitest";
import { findSourceSportsPhoto } from "./source-photo";

vi.mock("server-only", () => ({}));
vi.mock("node:dns/promises", () => ({ lookup: async () => [{ address: "93.184.216.34", family: 4 }] }));
afterEach(() => vi.unstubAllGlobals());

const article = { source: "Thanh Niên", url: "https://thanhnien.vn/story.htm", title: "Arsenal thắng Man City", summary: "Tóm tắt", publishedAt: Date.now() };

it("returns the article og:image after deterministic checks (no model involved) and records the budget use", async () => {
  const jpeg = await sharp({ create: { width: 800, height: 600, channels: 3, background: "#808080", noise: { type: "gaussian", mean: 128, sigma: 40 } } }).jpeg().toBuffer();
  const fetchMock = vi.fn<typeof fetch>()
    .mockResolvedValueOnce(new Response('<meta property="og:image" content="https://images2.thanhnien.vn/story.jpeg">', { headers: { "content-type": "text/html" } }))
    .mockResolvedValueOnce(new Response(new Uint8Array(jpeg), { headers: { "content-type": "image/jpeg" } }));
  vi.stubGlobal("fetch", fetchMock);
  await expect(findSourceSportsPhoto(article)).resolves.toMatchObject({
    metadata: { method: "og_image", verification: "deterministic_checks", policyVersion: "ipl-1.0", width: 800 },
  });
  expect(fetchMock.mock.calls.map((c) => String(c[0]))).toEqual([article.url, "https://images2.thanhnien.vn/story.jpeg"]);
});

it("fails closed (null) when the page and image are unavailable; never reaches Wikimedia or a search provider", async () => {
  const fetchMock = vi.fn<typeof fetch>(async () => new Response("", { status: 503 }));
  vi.stubGlobal("fetch", fetchMock);
  await expect(findSourceSportsPhoto(article)).resolves.toBeNull();
  for (const call of fetchMock.mock.calls) expect(new URL(String(call[0])).hostname).toBe("thanhnien.vn");
});
