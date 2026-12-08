import { createHash } from "node:crypto";
import sharp from "sharp";
import { describe, expect, it, vi } from "vitest";
import { acquireSourceImage, configuredImageHosts, customSourceImageHosts, discoverCandidates, isPrivateAddress, rejectCandidateReason, type ImageQcOutcome } from "./image-acquisition";
import { IMAGE_POLICY_VERSION, imageSkipReason, provenanceRejection } from "./image-policy";

vi.mock("server-only", () => ({}));

const item = { source: "x", url: "https://thanhnien.vn/a.htm", title: "Arsenal thắng Man City", summary: "s", publishedAt: Date.now() };
const publicDns = async () => ["93.184.216.34"];
const html = (body: string) => new Response(body, { headers: { "content-type": "text/html" } });
// Textured (noise) JPEG so the deterministic placeholder check accepts it. Offline fixture, generated locally.
const noise = (width = 800, height = 600) =>
  sharp({ create: { width, height, channels: 3, background: "#808080", noise: { type: "gaussian", mean: 128, sigma: 40 } } }).jpeg().toBuffer();
const bytes = (buffer: Buffer, type = "image/jpeg") => new Response(new Uint8Array(buffer), { headers: { "content-type": type } });
const img = async (width = 800, height = 600) => bytes(await noise(width, height));
/** Scripted fetch keyed by URL substring; records every requested URL (the "no external request" proof). */
function router(routes: Record<string, () => Response | Promise<Response>>) {
  const seen: string[] = [];
  const fetchImpl = (async (input: URL | string) => {
    const url = String(input);
    seen.push(url);
    const key = Object.keys(routes).find((k) => url.includes(k));
    return key ? routes[key]() : new Response("", { status: 404 });
  }) as unknown as typeof fetch;
  return { fetchImpl, seen };
}
const run = (article: typeof item & { imageUrl?: string }, fetchImpl: typeof fetch, extra: { allowedHosts?: string[] } = {}) => {
  const log: ImageQcOutcome[] = [];
  return acquireSourceImage(article, { fetchImpl, resolveHost: publicDns, allowedHosts: [], ...extra, onOutcome: (o) => log.push(o) }).then((image) => ({ image, log, reasons: log.map((o) => o.reason) }));
};

describe("discoverCandidates (page candidates: og:image then representative image only)", () => {
  it("collects og:image then the lead image, deduped; ignores twitter:image and JSON-LD", () => {
    const page = `<meta property="og:image" content="/og.jpg"><meta name="twitter:image" content="/tw.jpg">
      <script type="application/ld+json">{"@graph":[{"image":{"url":"https://images2.thanhnien.vn/ld.jpg"}}]}</script>
      <article><img src="/og.jpg" alt="Lead"><img src="/lead.jpg"></article>`;
    expect(discoverCandidates(page, new URL(item.url)).map((c) => [c.method, new URL(c.url).pathname])).toEqual([["og_image", "/og.jpg"]]);
    const distinct = discoverCandidates(`<meta property="og:image" content="/og.jpg"><article><img src="/lead.jpg"></article>`, new URL(item.url));
    expect(distinct.map((c) => c.method)).toEqual(["og_image", "lead_image"]);
  });
  it("drops svg/gif/ico candidates before download and reports them", () => {
    const page = `<meta property="og:image" content="https://img.example.vn/live.svg"><article><img src="https://img.example.vn/a.jpg"></article>`;
    const dropped: ImageQcOutcome[] = [];
    const found = discoverCandidates(page, new URL("https://example.vn/a.html"), dropped);
    expect(found.map((c) => c.url)).toEqual(["https://img.example.vn/a.jpg"]);
    expect(dropped).toEqual([expect.objectContaining({ reason: "icon_or_vector_candidate", decision: "reject", method: "og_image" })]);
  });
});

describe("deterministic rejection, provenance and config", () => {
  it("rejects logos/ads/placeholders by name and non-football hints", () => {
    expect(rejectCandidateReason({ url: "https://x.vn/site-logo.png", method: "og_image" })).toMatch(/logo/);
    expect(rejectCandidateReason({ url: "https://x.vn/ads/banner.jpg", method: "og_image" })).toMatch(/ads|banner/);
    expect(rejectCandidateReason({ url: "https://x.vn/placeholder.jpg", method: "lead_image" })).toMatch(/placeholder/);
    expect(rejectCandidateReason({ url: "https://x.vn/a.jpg", method: "lead_image", hint: "Canaletto painting" })).toMatch(/painting/);
    expect(rejectCandidateReason({ url: "https://x.vn/arsenal-match.jpg", method: "og_image" })).toBeNull();
  });
  it("deterministic age-group and entity conflicts between the title and the image URL/alt", () => {
    expect(provenanceRejection({ title: "U17 Việt Nam thắng", sourceUrl: "https://x.vn/u19-team.jpg" })).toBe("age_group_conflict");
    expect(provenanceRejection({ title: "Arsenal thắng Man City", sourceUrl: "https://x.vn/u17-team.jpg" })).toBe("age_group_conflict");
    expect(provenanceRejection({ title: "Arsenal thắng Man City", sourceUrl: "https://x.vn/a.jpg", hint: "Chelsea vs Liverpool" })).toBe("entity_conflict");
    expect(provenanceRejection({ title: "Arsenal thắng Man City", sourceUrl: "https://x.vn/a.jpg", hint: "Arsenal celebrate" })).toBeNull();
  });
  it("parses configured hosts and drops junk", () => {
    expect(configuredImageHosts("Arsenal.com, 10.0.0.1, bad host,premierleague.com")).toEqual(["arsenal.com", "premierleague.com"]);
  });
  it("flags private addresses", () => {
    for (const a of ["127.0.0.1", "10.1.1.1", "169.254.169.254", "192.168.0.1", "::1", "fd00::1", "::ffff:10.0.0.1", "::ffff:7f00:1", "64:ff9b::a00:1", "2002:c0a8:1::1", "100.64.0.1", "198.18.0.1", "224.0.0.1", "0.0.0.0"]) expect(isPrivateAddress(a)).toBe(true);
    expect(isPrivateAddress("93.184.216.34")).toBe(false);
  });
  it("maps outcomes to a distinct skip reason", () => {
    expect(imageSkipReason([{ reason: "no_candidates_discovered" }])).toBe("no_image");
    expect(imageSkipReason([{ reason: "page_fetch_failed" }, { reason: "no_candidates_discovered" }])).toBe("no_image");
    expect(imageSkipReason([{ reason: "placeholder_image" }])).toBe("image_source_invalid");
    expect(imageSkipReason([])).toBe("no_image");
  });
});

describe("acquireSourceImage order: RSS media -> og:image -> representative image", () => {
  it("RSS media is validated first and the article HTML is NEVER fetched when it passes", async () => {
    const { fetchImpl, seen } = router({ "/r.jpg": () => img() });
    const { image } = await run({ ...item, imageUrl: "https://images2.thanhnien.vn/r.jpg" }, fetchImpl);
    expect(image?.metadata).toMatchObject({ method: "rss_media", articleUrl: item.url, source: "https://images2.thanhnien.vn/r.jpg" });
    expect(seen).toEqual(["https://images2.thanhnien.vn/r.jpg"]); // no thanhnien.vn/a.htm request
  });
  it("metadata is truthful: deterministic checks only, IPL policy, exact-byte sha256, no model/visual-QC fields", async () => {
    const jpeg = await noise();
    const { fetchImpl } = router({ "/r.jpg": () => bytes(jpeg) });
    const { image } = await run({ ...item, imageUrl: "https://images2.thanhnien.vn/r.jpg" }, fetchImpl);
    expect(image?.metadata).toMatchObject({ verification: "deterministic_checks", policyVersion: IMAGE_POLICY_VERSION, exactMatch: false, bytes: jpeg.length });
    expect(image?.metadata.sha256).toBe(createHash("sha256").update(jpeg).digest("hex"));
    expect(Buffer.from(image!.image, "base64").equals(jpeg)).toBe(true);
    expect(image?.metadata).not.toHaveProperty("visualQc");
    expect(image?.metadata).not.toHaveProperty("qc");
    expect(IMAGE_POLICY_VERSION).toBe("ipl-1.0");
  });
  it("an invalid RSS image falls through to the article page: og:image wins", async () => {
    const { fetchImpl, seen } = router({
      "/bad.jpg": () => bytes(Buffer.alloc(2000)),
      "/a.htm": () => html('<meta property="og:image" content="https://images2.thanhnien.vn/og.jpg">'),
      "/og.jpg": () => img(),
    });
    const { image, reasons } = await run({ ...item, imageUrl: "https://images2.thanhnien.vn/bad.jpg" }, fetchImpl);
    expect(image?.metadata.method).toBe("og_image");
    expect(reasons).toEqual(["bad_signature"]);
    expect(seen).toEqual(["https://images2.thanhnien.vn/bad.jpg", item.url, "https://images2.thanhnien.vn/og.jpg"]);
  });
  it("allowed source fallback: with no RSS media, og:image is used; if og is invalid the representative image is used", async () => {
    const { fetchImpl } = router({
      "/a.htm": () => html('<meta property="og:image" content="https://images2.thanhnien.vn/og.jpg"><article><img src="https://images2.thanhnien.vn/lead.jpg" alt="Arsenal"></article>'),
      "/og.jpg": () => img(100, 100), // too small
      "/lead.jpg": () => img(),
    });
    const { image, reasons } = await run(item, fetchImpl);
    expect(image?.metadata.method).toBe("lead_image");
    expect(reasons).toEqual(["bad_dimensions"]);
  });
  it("never downloads the RSS URL twice when the page also lists it", async () => {
    const { fetchImpl, seen } = router({
      "/r.jpg": () => bytes(Buffer.alloc(2000)),
      "/a.htm": () => html('<meta property="og:image" content="https://images2.thanhnien.vn/r.jpg">'),
    });
    const { image } = await run({ ...item, imageUrl: "https://images2.thanhnien.vn/r.jpg" }, fetchImpl);
    expect(image).toBeNull();
    expect(seen.filter((u) => u.endsWith("/r.jpg"))).toHaveLength(1);
  });
  it("makes NO external request: only the article host and its allowed image hosts are contacted (no Wikimedia/search)", async () => {
    const { fetchImpl, seen } = router({ "/a.htm": () => html("<p>no image here</p>") });
    const { image } = await run({ ...item, title: "Messi ghi bàn" }, fetchImpl);
    expect(image).toBeNull();
    expect(seen).toEqual([item.url]);
    for (const url of seen) expect(new URL(url).hostname).toMatch(/thanhnien\.vn$/);
    expect(JSON.stringify(seen)).not.toMatch(/wikimedia|commons|search/i);
  });
});

describe("missing / invalid image => null with a structured reason (never a text fallback)", () => {
  const og = (path: string) => `<meta property="og:image" content="https://images2.thanhnien.vn/${path}">`;
  it("missing image: page without candidates", async () => {
    const { fetchImpl } = router({ "/a.htm": () => html("<p>x</p>") });
    const { image, reasons } = await run(item, fetchImpl);
    expect(image).toBeNull();
    expect(reasons).toEqual(["no_candidates_discovered"]);
    expect(imageSkipReason(reasons.map((reason) => ({ reason })))).toBe("no_image");
  });
  it("invalid sources: wrong MIME, garbage bytes, truncated JPEG, flat placeholder, extreme aspect, tiny, logo name, entity conflict", async () => {
    const cases: [string, () => Response | Promise<Response>, string][] = [
      ["text.jpg", () => new Response("x", { headers: { "content-type": "text/plain" } }), "not_image_type"],
      ["garbage.jpg", () => bytes(Buffer.alloc(2000)), "bad_signature"],
      ["trunc.jpg", async () => bytes((await noise()).subarray(0, 4000)), "crop_failed"],
      ["flat.jpg", async () => bytes(await sharp({ create: { width: 800, height: 600, channels: 3, background: "#cccccc" } }).jpeg().toBuffer()), "placeholder_image"],
      ["wide.jpg", async () => bytes(await noise(2400, 400)), "extreme_aspect"],
      ["small.jpg", async () => bytes(await noise(200, 200)), "bad_dimensions"],
      ["site-logo.jpg", () => img(), "prefilter_rejected_term"],
      ["chelsea-v-liverpool.jpg", () => img(), "entity_conflict"],
      ["u17-squad.jpg", () => img(), "age_group_conflict"],
    ];
    for (const [file, respond, reason] of cases) {
      const { fetchImpl } = router({ "/a.htm": () => html(og(file)), [file]: respond });
      const out = await run(item, fetchImpl);
      expect(out.image, file).toBeNull();
      expect(out.reasons, file).toEqual([reason]);
      expect(imageSkipReason(out.reasons.map((r) => ({ reason: r })))).toBe("image_source_invalid");
    }
  });
  it("a page/redirect/host that is not allowed yields no image and no unsafe request", async () => {
    const off = router({ "/a.htm": () => html(og("a.jpg").replace("images2.thanhnien.vn", "evil.example")) });
    expect((await run(item, off.fetchImpl)).reasons).toEqual(["host_not_allowed"]);
    expect(off.seen).toEqual([item.url]);
    const priv = vi.fn<typeof fetch>();
    expect(await acquireSourceImage(item, { fetchImpl: priv, resolveHost: async () => ["10.0.0.5"], allowedHosts: [] })).toBeNull();
    expect(priv).not.toHaveBeenCalled();
    const redirect = router({ "/a.htm": () => html(og("a.jpg")), "/a.jpg": () => new Response(null, { status: 302, headers: { location: "https://evil.example/x.jpg" } }) });
    expect((await run(item, redirect.fetchImpl)).image).toBeNull();
    expect(redirect.seen).toHaveLength(2);
  });
  it("article host outside the allowlist is never fetched; configured official club hosts are accepted", async () => {
    const club = { ...item, url: "https://www.arsenal.com/news/x" };
    const none = vi.fn<typeof fetch>();
    expect(await acquireSourceImage(club, { fetchImpl: none, resolveHost: publicDns, allowedHosts: [] })).toBeNull();
    expect(none).not.toHaveBeenCalled();
    const { fetchImpl } = router({ "/news/x": () => html('<meta property="og:image" content="https://www.arsenal.com/p/match.jpg">'), "/match.jpg": () => img() });
    expect((await run(club, fetchImpl, { allowedHosts: ["arsenal.com"] })).image?.metadata.source).toBe("https://www.arsenal.com/p/match.jpg");
  });
  it("respects the shared candidate budget", async () => {
    const { createImageBudget } = await import("./image-budget");
    const budget = createImageBudget(1, 60_000);
    const { fetchImpl } = router({ "/r.jpg": () => bytes(Buffer.alloc(2000)), "/a.htm": () => html(og("o.jpg")), "/o.jpg": () => img() });
    const log: ImageQcOutcome[] = [];
    const out = await acquireSourceImage({ ...item, imageUrl: "https://images2.thanhnien.vn/r.jpg" }, { fetchImpl, resolveHost: publicDns, allowedHosts: [], budget, onOutcome: (o) => log.push(o) });
    expect(out).toBeNull();
    expect(log.map((o) => o.reason)).toEqual(["bad_signature", "candidate_budget_exhausted"]);
  });
});

describe("custom RSS sources (CP02.1) in the image step", () => {
  const sources = [
    { name: "Thanh Niên", url: "https://thanhnien.vn/rss/the-thao.rss" },
    { name: "VN Express", url: "https://vnexpress.net/rss/the-thao.rss", custom: true as const },
    { name: "Soha", url: "https://soha.vn/the-thao.rss", custom: true as const },
    { name: "Blog", url: "https://www.example-sport.com/feed", custom: true as const },
  ];
  it("allows each custom source host (no www.) and its publisher CDN; built-ins add nothing", () => {
    expect(customSourceImageHosts(sources)).toEqual(["vnexpress.net", "vnecdn.net", "soha.vn", "sohacdn.com", "example-sport.com"]);
    expect(customSourceImageHosts(sources.slice(0, 1))).toEqual([]);
  });
  it("a custom-source article gets its og:image from the publisher CDN (still all IPL checks)", async () => {
    const article = { ...item, url: "https://vnexpress.net/arsenal-thang-123.html" };
    const none = vi.fn<typeof fetch>();
    expect(await acquireSourceImage(article, { fetchImpl: none, resolveHost: publicDns, allowedHosts: [] })).toBeNull();
    expect(none).not.toHaveBeenCalled();
    const { fetchImpl } = router({ "arsenal-thang-123": () => html('<meta property="og:image" content="https://i1-thethao.vnecdn.net/2026/12/08/a.jpg">'), "/a.jpg": () => img() });
    const out = await run(article, fetchImpl, { allowedHosts: customSourceImageHosts(sources) });
    expect(out.image?.metadata.source).toBe("https://i1-thethao.vnecdn.net/2026/12/08/a.jpg");
    const other = router({ "arsenal-thang-123": () => html('<meta property="og:image" content="https://cdn.unrelated.example/a.jpg">'), "/a.jpg": () => img() });
    expect((await run(article, other.fetchImpl, { allowedHosts: customSourceImageHosts(sources) })).reasons).toContain("host_not_allowed");
  });
});
