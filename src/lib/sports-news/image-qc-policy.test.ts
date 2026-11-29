import sharp from "sharp";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { acquireSourceImage, type ImageQcOutcome } from "./image-acquisition";
import { decisionForReason, normalizeImageQcDecision, resetRelevanceStateForTests, validateImageRelevance, type ImageScorer, type RelevanceRejection } from "./image-relevance";

vi.mock("server-only", () => ({}));
beforeEach(() => resetRelevanceStateForTests());

// All scorers here are MOCKS: they test the A3e decision policy and wiring, not real visual QC.
const item = { source: "x", url: "https://thanhnien.vn/a.htm", title: "Arsenal thắng Man City", summary: "s", publishedAt: Date.now() };
const dns = async () => ["93.184.216.34"];
const html = (body: string) => new Response(body, { headers: { "content-type": "text/html" } });
const img = async () => new Response(new Uint8Array(await sharp({ create: { width: 800, height: 600, channels: 3, background: "#123" } }).jpeg().toBuffer()), { headers: { "content-type": "image/jpeg" } });
const good = async () => ({ football: 0.7, negative: 0.01, topNegative: "" });

async function run(page: string, scorer: ImageScorer, opts: { allowedHosts?: string[]; searchHint?: string } = {}) {
  const outcomes: ImageQcOutcome[] = [];
  const fetchImpl = vi.fn<typeof fetch>().mockImplementation(async (input) => String(input).endsWith(".htm") ? html(page) : img());
  const validate = (bytes: Uint8Array, ctx: { title: string; method: string; hint?: string; sourceUrl: string }) => validateImageRelevance(bytes, ctx, { scorer });
  const result = await acquireSourceImage(item, {
    fetchImpl, resolveHost: dns, allowedHosts: opts.allowedHosts ?? [], validate, onOutcome: (o) => outcomes.push(o),
    searchProvider: opts.searchHint === undefined ? null : { name: "mock", search: async () => [{ url: "https://cdn.tuoitre.vn/s.jpg", method: "search_provider" as const, hint: opts.searchHint }] },
  });
  return { result, outcomes };
}
const og = '<meta property="og:image" content="https://images2.thanhnien.vn/a.jpg">';

describe("A3e decision policy (MOCK scorer)", () => {
  it("every rejection reason maps to reject; legacy states normalise safely (no third state)", () => {
    const all: RelevanceRejection[] = ["age_group_conflict", "entity_conflict", "negative_class", "crop_failed", "decode_failed", "not_corroborated", "ambiguous", "low_football_score", "invalid_scores", "model_unavailable", "model_timeout", "model_error", "model_busy"];
    all.forEach((r) => expect(decisionForReason(r)).toBe("reject"));
    expect(normalizeImageQcDecision("accept")).toBe("accept");
    expect(normalizeImageQcDecision("pass")).toBe("accept");
    expect(normalizeImageQcDecision("reject")).toBe("reject");
    expect(normalizeImageQcDecision(undefined)).toBe("reject");
    expect(normalizeImageQcDecision("anything")).toBe("reject");
  });
  it("trusted correct article image with a football scene passes", async () => {
    expect((await run(og, good)).result?.metadata.visualQc).toBe("local_pass");
  });
  it("wrong entity (lead image alt names another club) is a hard reject, never delivered", async () => {
    const { result, outcomes } = await run('<article><img src="https://images2.thanhnien.vn/b.jpg" alt="Chelsea fans"></article>', good);
    expect(result).toBeNull();
    expect(outcomes).toEqual([expect.objectContaining({ decision: "reject", reason: "entity_conflict", method: "lead_image" })]);
  });
  it("negative-class scene (building/art) is a hard reject even from the article OG", async () => {
    const { result, outcomes } = await run(og, async () => ({ football: 0.01, negative: 0.5, topNegative: "a building exterior" }));
    expect(result).toBeNull();
    expect(outcomes[0]).toMatchObject({ decision: "reject", reason: "negative_class" });
  });
  it("ambiguous scores => reject, blocked (no image returned)", async () => {
    const { result, outcomes } = await run(og, async () => ({ football: 0.3, negative: 0.2, topNegative: "street" }));
    expect(result).toBeNull();
    expect(outcomes[0]).toMatchObject({ decision: "reject", reason: "ambiguous" });
  });
  it("model failure/timeout => reject, never a pass", async () => {
    const fail = await run(og, async () => { throw new Error("Could not locate file"); });
    expect(fail.result).toBeNull();
    expect(fail.outcomes[0]).toMatchObject({ decision: "reject", reason: "model_unavailable" });
    const bad = await run(og, async () => ({ football: Number.NaN, negative: 0, topNegative: "" }));
    expect(bad.outcomes[0]).toMatchObject({ decision: "reject", reason: "invalid_scores" });
  });
  it("external image needs typed corroboration: uncorroborated => reject; corroborated passes", async () => {
    const weak = await run("<p>none</p>", good, { allowedHosts: ["tuoitre.vn"], searchHint: "random pitch" });
    expect(weak.result).toBeNull();
    expect(weak.outcomes.find((o) => o.method === "search_provider")).toMatchObject({ decision: "reject", reason: "not_corroborated", method: "search_provider" });
    const wrong = await run("<p>none</p>", good, { allowedHosts: ["tuoitre.vn"], searchHint: "Liverpool Chelsea 2024" });
    expect(wrong.result).toBeNull();
    expect(wrong.outcomes.find((o) => o.method === "search_provider")).toMatchObject({ decision: "reject", reason: "entity_conflict" });
    const ok = await run("<p>none</p>", good, { allowedHosts: ["tuoitre.vn"], searchHint: "Arsenal Man City 2024" });
    expect(ok.result?.metadata.method).toBe("search_provider");
  });
  it("missing / corrupt image yields no result and no pass", async () => {
    const outcomes: ImageQcOutcome[] = [];
    const fetchImpl = vi.fn<typeof fetch>().mockResolvedValueOnce(html(og)).mockResolvedValueOnce(new Response(new Uint8Array(3000), { headers: { "content-type": "image/jpeg" } }));
    const r = await acquireSourceImage(item, { fetchImpl, resolveHost: dns, allowedHosts: [], onOutcome: (o) => outcomes.push(o) });
    expect(r).toBeNull();
    expect((await run("<p>no image</p>", good)).result).toBeNull();
  });
});
