import { readFileSync, readdirSync, mkdtempSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import OpenAI from "openai";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { PILOT_BUDGET_APPROVAL, PILOT_PROVIDER_CAP, bodyWordCount, lengthBand, runPilot, selectPilotArticles, writePilotArtifacts } from "./fn11-pilot";
import type { SportsNewsItem } from "./feeds";

// ALL articles, provider responses (synthetic OpenAI-SDK fetch) and image results here are MOCK/SYNTHETIC test fixtures.
// Nothing in this file is real model output, a real article or a real image/visual QC.
const long = (s: string) => `${s} `.repeat(1).padEnd(200, " Thông tin bổ sung từ nguồn.");
const art = (n: number, title: string, summary = long("Arsenal thắng Man City 2-1 tại Premier League nhờ hai bàn của Saka")): SportsNewsItem => ({ source: "synthetic", url: `https://example.test/a${n}?utm=1`, title, summary, publishedAt: 2_000_000 - n });
const pool = [
  art(1, "Arsenal thắng Man City 2-1 ở Premier League"),
  art(2, "Chuyển nhượng: Salah gia nhập đội bóng mới", long("Tiền đạo Salah đồng ý điều khoản cá nhân với đội bóng mới sau nhiều tuần đàm phán")),
  art(3, "HLV Arteta cho biết đội đã sẵn sàng", long("HLV Arteta cho biết các cầu thủ đã chơi tốt trong buổi tập trước đại chiến")),
  art(4, "Neymar chấn thương dài hạn, nghỉ nhiều tuần", long("Neymar dính chấn thương cơ đùi và sẽ vắng mặt trong nhiều tuần theo thông báo của CLB")),
  art(5, "U17 Nhật Bản hòa U17 Honduras tại giải thế giới", long("U17 Nhật Bản chia điểm với U17 Honduras ở lượt trận mở màn giải thế giới")),
  art(6, "Chelsea đánh bại Nottingham Forest 3-2", long("Chelsea thắng Nottingham Forest 3-2 trong trận đấu kịch tính ở vòng đấu cuối tuần")),
];
const goodDraft = { title: "Arsenal thắng nghẹt thở ⚽", body: "Arsenal hạ Man City 2-1 nhờ hai bàn của Saka.\n\nKết quả giúp đội chủ nhà tiến sát ngôi đầu.", photoSubject: "Arsenal", matchPhoto: null };
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const okRes = () => json(200, { id: "x", choices: [{ index: 0, message: { role: "assistant", content: JSON.stringify(goodDraft) } }], usage: { prompt_tokens: 100, completion_tokens: 50, total_tokens: 150 } });
const provider = (impl: () => Promise<Response> = async () => okRes()) => {
  const fetchMock = vi.fn(impl);
  return { fetchMock, provider: { client: new OpenAI({ apiKey: "sk-dummy-offline-key-0000000000", maxRetries: 0, timeout: 500, fetch: fetchMock as never }), model: "synthetic-model" } };
};
const photo = { image: Buffer.from("x").toString("base64"), metadata: { source: "https://img.test/a.jpg", method: "og_image", width: 800, height: 600, qc: { football: 0.9 } } };
const deps = (accept: boolean) => ({ findSource: vi.fn(async () => (accept ? photo : null)) as never, findFallback: vi.fn(async () => null) as never, validateFallback: vi.fn(async () => null) as never, square: vi.fn(async () => new Uint8Array([1, 2, 3])) as never });

const unexpectedNetwork: string[] = [];
beforeEach(() => { unexpectedNetwork.length = 0; vi.stubGlobal("fetch", (async (u: unknown) => { unexpectedNetwork.push(String(u)); throw new Error("unexpected network access in offline test"); }) as never); });
afterEach(() => { vi.unstubAllGlobals(); expect(unexpectedNetwork).toEqual([]); });

describe("story selection (synthetic pool)", () => {
  it("D5c: a non-football multi-sport story never enters the pilot (counted, no provider call)", () => {
    const games = art(95, "Đoàn thể thao Việt Nam giành HCV bơi lội tại SEA Games", long("Môn bơi lội và điền kinh mang về nhiều huy chương cho đoàn thể thao Việt Nam"));
    const sel = selectPilotArticles([games, ...pool]);
    expect(sel.selected.map((s) => s.url)).not.toContain(games.url);
    expect(sel.skipped.nonFootball).toBe(1);
  });
  it("picks at most 5 distinct, diverse, source-sufficient stories and records skips", () => {
    const thin = art(90, "Tin ngắn không đủ nguồn", "quá ngắn");
    const dupUrl = { ...pool[0]!, title: "Tiêu đề khác nhưng cùng URL bài viết đầu" };
    const dupEvent = { ...art(91, "Arsenal thắng Man City 2-1 tại Premier League", long("Arsenal thắng Man City 2-1 tại Premier League nhờ hai bàn của Saka")), publishedAt: 3_000_000 }; // newest => picked first, the older same-event story is skipped
    const sel = selectPilotArticles([...pool.filter((p) => !p.url.includes("/a5")), thin, dupUrl, dupEvent]); // youth lane removed so the same-event story is actually reached
    expect(sel.selected).toHaveLength(5);
    expect(new Set(sel.selected.map((s) => s.url)).size).toBe(5);
    expect(new Set(sel.selected.map((s) => s.kind)).size).toBeGreaterThanOrEqual(4);
    expect(selectPilotArticles(pool).selected.map((s) => s.kind)).toEqual(expect.arrayContaining(["match", "transfer", "coach_statement", "injury", "youth"]));
    expect(sel.skipped.insufficientSource).toBe(1);
    expect(sel.skipped.duplicateUrl).toBe(1);
    expect(sel.skipped.duplicateEvent).toBeGreaterThanOrEqual(1);
    expect(selectPilotArticles(pool, 99).selected.length).toBeLessThanOrEqual(5);
  });
  it("returns fewer than 5 rather than inventing stories", () => {
    expect(selectPilotArticles(pool.slice(0, 2)).selected).toHaveLength(2);
    expect(selectPilotArticles([]).selected).toHaveLength(0);
  });
});

describe("budget gate and cap (real SDK, synthetic fetch)", () => {
  it("is BLOCKED with zero calls without the approval token or without credentials", async () => {
    const p = provider();
    for (const approval of [undefined, "", "yes", "APPROVE_FN11_D5_MAX_20_CAPTION_CALLS"]) {
      const { report } = await runPilot(pool, p.provider, { approval, deps: deps(true) });
      expect(report).toMatchObject({ status: "BLOCKED", providerAttempts: 0 });
    }
    expect((await runPilot(pool, null, { approval: PILOT_BUDGET_APPROVAL })).report).toMatchObject({ status: "BLOCKED", providerAttempts: 0 });
    expect(p.fetchMock).not.toHaveBeenCalled();
  });
  it("never exceeds 5 provider attempts (even if a larger cap/limit is requested or retries are simulated), retries=0", async () => {
    const p = provider();
    const { report } = await runPilot([...pool, ...Array.from({ length: 30 }, (_, i) => art(100 + i, `Trận cầu số ${i} Liverpool thắng Everton ${i}-0`, long(`Liverpool đánh bại Everton ${i}-0 ở vòng ${i} với bàn thắng của cầu thủ số ${i}`)))], p.provider, { approval: PILOT_BUDGET_APPROVAL, cap: 999, limit: 999, deps: deps(true) });
    expect(report.status).not.toBe("BLOCKED");
    if (report.status === "BLOCKED") return;
    expect(p.fetchMock.mock.calls.length).toBeLessThanOrEqual(PILOT_PROVIDER_CAP);
    expect(report.provider).toMatchObject({ cap: 5, retries: 0, scoringCalls: 0, imageAiCalls: 0, attempts: p.fetchMock.mock.calls.length });
    expect(report.stories.length).toBeLessThanOrEqual(5);
  });
  it("counts failed provider calls against the cap and stops spending after a systemic failure", async () => {
    const p = provider(async () => json(401, { error: { message: "bad", type: "invalid_request_error", code: "invalid_api_key" } }));
    const { report } = await runPilot(pool, p.provider, { approval: PILOT_BUDGET_APPROVAL, deps: deps(true) });
    if (report.status === "BLOCKED") throw new Error("unexpected");
    expect(report.status).toBe("INCOMPLETE");
    expect(report.incompleteReasons).toEqual(expect.arrayContaining(["zero_provider_successes"]));
    expect(p.fetchMock).toHaveBeenCalledTimes(1);
    expect(report.stories.every((s) => !s.candidateForHumanReview)).toBe(true);
    expect(JSON.stringify(report)).not.toMatch(/sk-|Bearer/i);
  });
});

describe("report completeness and no-publish semantics (synthetic)", () => {
  it("reports every selected story, incl. image-rejected ones, with all required fields; rejected images are never candidates", async () => {
    const p = provider();
    let n = 0;
    const d = deps(true);
    d.findSource = vi.fn(async () => (n++ % 2 === 0 ? photo : null)) as never; // alternate ACCEPT / REJECT
    const { report, previews } = await runPilot(pool, p.provider, { approval: PILOT_BUDGET_APPROVAL, deps: d });
    if (report.status === "BLOCKED") throw new Error("unexpected");
    expect(report.status).toBe("COMPLETE");
    expect(report.stories).toHaveLength(5);
    for (const s of report.stories) {
      expect(s.source.url).toMatch(/^https:\/\//);
      expect(s.source.publishedAt).toMatch(/^\d{4}-/);
      expect(s.caption).toMatchObject({ status: "generated", title: expect.any(String), body: expect.any(String), bodyWords: bodyWordCount(s.caption.body!), totalUtf16Length: `${s.caption.title}\n\n${s.caption.body}`.length, emojiCount: expect.any(Number), warnings: expect.any(Array) });
      expect(s.humanReview).toEqual({ image: "pending_human", editorial: "pending_human" });
      expect(["accept", "reject"]).toContain(s.image.decision);
      if (s.image.decision === "accept") {
        expect(s.image).toMatchObject({ sha256: expect.stringMatching(/^[0-9a-f]{64}$/), imageUrl: "https://img.test/a.jpg", method: "og_image", previewFile: `preview-${s.index}.jpg`, previewSha256: expect.stringMatching(/^[0-9a-f]{64}$/) });
        expect(s.candidateForHumanReview).toBe(true);
        expect(previews.has(s.index)).toBe(true);
      } else {
        expect(s.candidateForHumanReview).toBe(false); // image-rejected posts are never candidates
        expect(s.image.previewFile).toBeNull();
      }
    }
    expect(report.summary.imageAccepted + report.summary.imageRejected).toBe(5);
    expect(report.summary.note).toMatch(/NOTHING is publishable/);
    expect(JSON.stringify(report)).not.toMatch(/"publishable"\s*:\s*true|wouldPublish/);
  });
  it("a crop failure rejects the image and the story is not a candidate", async () => {
    const d = { ...deps(true), square: vi.fn(async () => { throw new Error("bad"); }) as never };
    const { report, previews } = await runPilot(pool, provider().provider, { approval: PILOT_BUDGET_APPROVAL, deps: d });
    if (report.status === "BLOCKED") throw new Error("unexpected");
    expect(report.stories.every((s) => s.image.decision === "reject" && !s.candidateForHumanReview)).toBe(true);
    expect(previews.size).toBe(0);
  });
  it("writes only the report and previews of accepted images into the artifact dir", async () => {
    const { report, previews } = await runPilot(pool.slice(0, 2), provider().provider, { approval: PILOT_BUDGET_APPROVAL, deps: deps(true) });
    const dir = join(mkdtempSync(join(tmpdir(), "fn11-d5-")), "out");
    writePilotArtifacts(dir, report, previews, { checkedOutCommit: "abc" });
    expect(readdirSync(dir).sort()).toEqual(["fn11-d5-pilot-report.json", "preview-1.jpg", "preview-2.jpg"]);
    expect(existsSync(join(dir, "fn11-d5-pilot-report.json"))).toBe(true);
  });
  it("word count and length bands follow the documented 50–80/80–110/110–140/160–170 targets (informational)", () => {
    expect(bodyWordCount("a b  c\n\nd")).toBe(4);
    expect([49, 50, 80, 81, 110, 111, 140, 141, 170, 171].map(lengthBand)).toEqual(["below_50", "50-80", "50-80", "80-110", "80-110", "110-140", "110-140", "140-170", "140-170", "above_170"]);
  });
});

describe("no DB / send / mode access", () => {
  it("pilot modules import no database, Telegram, social, dispatch, worker or mode code and call no send/rpc", () => {
    for (const f of ["fn11-pilot.ts", "fn11-pilot.run.test.ts"]) {
      const src = readFileSync(new URL(`./${f}`, import.meta.url), "utf8");
      for (const m of src.matchAll(/(?:from|import\()\s*["']([^"']+)["']/g)) expect(m[1], `${f} imports ${m[1]}`).not.toMatch(/supabase|telegram|social|dispatch|worker|delivery|auto-delivery|automation-mode|rpc/i);
      expect(src).not.toMatch(/\.rpc\(|\.from\(["']|sendMessage|sendPhoto|api\.telegram/);
    }
  });
});
