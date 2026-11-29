import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { AUDIT_PROVIDER_CAP, AuditCapReached, auditStory, captionHeuristics, createCountedProvider, runAudit, selectAuditArticles, storyKind } from "./fn11-audit";
import type { SportsNewsItem } from "./feeds";

// Offline guard: any real network access (e.g. Wikimedia fallback) fails the test.
const unexpectedNetwork: string[] = [];
beforeEach(() => { unexpectedNetwork.length = 0; vi.stubGlobal("fetch", (async (u: unknown) => { unexpectedNetwork.push(String(u)); throw new Error("unexpected network access in offline test"); }) as never); });
afterEach(() => { vi.unstubAllGlobals(); expect(unexpectedNetwork).toEqual([]); });
const noFallback = { findFallback: vi.fn(async () => null) as never, validateFallback: vi.fn(async () => null) as never };

// ALL provider / image / network behaviour in this file is a MOCK. Nothing here is real model output or a real audit.
const item = (n: number, title: string, summary = "Arsenal thắng Man City 2-1 trong trận đấu ở Premier League tối qua"): SportsNewsItem =>
  ({ source: "mock", url: `https://example.test/${n}`, title, summary, publishedAt: 1_000_000 - n });
const mockInner = (fail = false) => {
  let n = 0;
  const create = vi.fn(async () => { if (fail) throw Object.assign(new Error("secret sk-leak"), { name: "APIError", status: 500 + (n++ % 3) }); // rotating status => not a repeated systemic signature
    return { usage: { prompt_tokens: 10, completion_tokens: 5 }, choices: [] }; });
  return { create, provider: { client: { chat: { completions: { create } } } as never, model: "mock-model" } };
};

describe("counted provider (MOCK)", () => {
  it("counts every attempt incl. failures, disables retries and stops at the hard cap of 20", async () => {
    const m = mockInner(true);
    const c = createCountedProvider(m.provider, 999); // a larger requested cap is clamped to 20
    for (let i = 0; i < AUDIT_PROVIDER_CAP; i++) await expect((c.provider.client.chat.completions.create as (b: unknown) => Promise<unknown>)({})).rejects.toThrow();
    await expect((c.provider.client.chat.completions.create as (b: unknown) => Promise<unknown>)({})).rejects.toBeInstanceOf(AuditCapReached);
    expect(m.create).toHaveBeenCalledTimes(20);
    expect(c.attempts).toHaveLength(20);
    expect(c.attempts.every((a) => !a.ok && a.error === "UnknownError" && a.errorInfo?.category === "server")).toBe(true); // name only, message (could hold secrets) dropped
    expect(JSON.stringify(c.attempts)).not.toContain("sk-leak");
    expect((m.create.mock.calls[0] as unknown[])[1]).toMatchObject({ maxRetries: 0 });
  });
  it("records usage on success", async () => {
    const c = createCountedProvider(mockInner().provider);
    await (c.provider.client.chat.completions.create as (b: unknown) => Promise<unknown>)({});
    expect(c.attempts[0]).toMatchObject({ ok: true, promptTokens: 10, completionTokens: 5 });
  });
});

describe("runAudit (MOCK writer/image)", () => {
  it("fails closed with no credentials: BLOCKED, zero attempts, no work", async () => {
    const writer = vi.fn();
    const r = await runAudit([item(1, "A")], null, { writer });
    expect(r).toMatchObject({ status: "BLOCKED", providerAttempts: 0 });
    expect(writer).not.toHaveBeenCalled();
  });
  it("audits at most 20 articles and ≤20 provider attempts even with 50 candidates and a writer that retries", async () => {
    const inner = mockInner();
    const writer = vi.fn(async (_i: SportsNewsItem, p?: { client: { chat: { completions: { create: (b: unknown) => Promise<unknown> } } } }) => {
      await p!.client.chat.completions.create({}); await p!.client.chat.completions.create({}); // simulated double attempt per story
      return { title: "T", body: "B", photoSubject: null, matchPhoto: null, photoNeedsAction: false };
    });
    const articles = Array.from({ length: 50 }, (_, i) => item(i, `Arsenal thắng Chelsea ${i}`));
    const r = await runAudit(articles, inner.provider, { writer: writer as never, findSource: vi.fn(async () => null) as never, ...noFallback });
    expect(r.status).toBe("COMPLETE");
    if (r.status !== "COMPLETE") return;
    expect(r.results).toHaveLength(20);
    expect(inner.create.mock.calls.length).toBeLessThanOrEqual(20);
    expect(r.summary.providerAttempts).toBe(20);
    expect(r.results.some((x) => x.caption.status === "cap_reached")).toBe(true);
    expect(r.results.every((x) => !x.wouldPublish)).toBe(true); // no image => No Image No Publish, also with caption ok
  });
  it("records rejected / no-image stories (no cherry-picking) and never publishes without an accepted image", async () => {
    const candidates = [{ url: "https://img.test/a.jpg", method: "og_image", decision: "reject" as const, reason: "model_negative" as never }];
    const findSource = vi.fn(async (_i: unknown, _b: unknown, on?: (o: unknown) => void) => { candidates.forEach((o) => on?.(o)); return null; });
    const writer = vi.fn(async () => ({ title: "T", body: "B", photoSubject: null, matchPhoto: null, photoNeedsAction: false }));
    const r = await auditStory(1, { ...item(1, "Arsenal thắng"), kind: "match" }, mockInner().provider, { writer: writer as never, findSource: findSource as never, ...noFallback });
    expect(r.image).toMatchObject({ decision: "reject", visualReview: "pending_human" });
    // D5c: the QC rejection AND the (previously silent) fallback outcome are both recorded.
    expect(r.image.candidates.map((c) => c.reason)).toEqual(["model_negative", "fallback_no_result"]);
    expect(r.wouldPublish).toBe(false);
  });
  it("accepted image + generated caption => wouldPublish true (dry-run verdict only) with sha256, crop flag", async () => {
    const jpeg = Buffer.from("fake-bytes").toString("base64");
    const photo = { image: jpeg, metadata: { source: "https://img.test/a.jpg", method: "og_image", width: 800, height: 600, qc: { football: 0.5 } } };
    const r = await auditStory(1, { ...item(1, "x"), kind: "match" }, mockInner().provider, {
      writer: (async () => ({ title: "T", body: "B", photoSubject: null, matchPhoto: null, photoNeedsAction: false })) as never,
      findSource: (async () => photo) as never, ...noFallback, square: (async () => new Uint8Array([1])) as never });
    expect(r.wouldPublish).toBe(true);
    expect(r.image).toMatchObject({ decision: "accept", cropped1080: true });
    expect(r.image.sha256).toMatch(/^[0-9a-f]{64}$/);
  });
  it("a crop failure rejects the image (no text-only fallback)", async () => {
    const photo = { image: "AA==", metadata: { source: "https://img.test/a.jpg", method: "og_image", width: 800, height: 600 } };
    const r = await auditStory(1, { ...item(1, "x"), kind: "match" }, mockInner().provider, {
      writer: (async () => ({ title: "T", body: "B", photoSubject: null, matchPhoto: null, photoNeedsAction: false })) as never,
      findSource: (async () => photo) as never, ...noFallback, square: (async () => { throw new Error("bad"); }) as never });
    expect(r.image.decision).toBe("reject");
    expect(r.wouldPublish).toBe(false);
  });
});

describe("selection and heuristics", () => {
  it("diversifies kinds and caps at 20", () => {
    const pool = [
      ...Array.from({ length: 30 }, (_, i) => item(i, `Arsenal thắng Chelsea ${i} - 1`)),
      item(100, "Chuyển nhượng: Salah gia nhập đội mới"), item(101, "Neymar chấn thương dài hạn"), item(102, "U17 Nhật Bản hòa U17 Honduras"),
      item(103, "HLV Arteta phát biểu sau trận", "HLV Arteta cho biết đội đã chơi tốt"),
    ];
    const picked = selectAuditArticles(pool);
    expect(picked.length).toBe(20);
    expect(new Set(picked.map((p) => p.kind))).toEqual(new Set(["match", "transfer", "injury", "youth", "coach_statement"]));
    expect(storyKind(item(1, "U17 Nhật Bản vs Honduras"))).toBe("youth");
  });
  it("flags mid-paragraph emoji, over-limit and repeated openings heuristically", () => {
    expect(captionHeuristics({ title: "⚽ Tin", body: "Arsenal ⚽ thắng lớn." }).midParagraphEmoji).toBe(true);
    expect(captionHeuristics({ title: "Tin", body: "Arsenal thắng lớn. ⚽" }).midParagraphEmoji).toBe(false);
    expect(captionHeuristics({ title: "T", body: "x".repeat(1100) }).withinTelegramLimit).toBe(false);
  });
});

describe("no publish / write paths", () => {
  it("audit modules import no database, Telegram, social, dispatch or worker code", () => {
    for (const f of ["fn11-audit.ts", "fn11-audit.run.test.ts"]) {
      const src = readFileSync(new URL(`./${f}`, import.meta.url), "utf8");
      const imports = [...src.matchAll(/(?:from|import\()\s*["']([^"']+)["']/g)].map((m) => m[1]);
      for (const spec of imports) expect(spec, `${f} imports ${spec}`).not.toMatch(/supabase|telegram|social|dispatch|worker|delivery|auto-delivery|rpc/i);
      expect(src).not.toMatch(/\.rpc\(|\.from\(["']|sendMessage|sendPhoto|fetch\(["']https:\/\/api\.telegram/);
    }
  });
});
