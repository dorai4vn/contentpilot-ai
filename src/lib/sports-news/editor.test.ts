import { beforeEach, expect, it, vi } from "vitest";
import { SPORTS_CAPTION_BUDGET, writeSportsDraft } from "./editor";
import { socialPublisher } from "@/lib/publishing/adapters/social";

const { complete } = vi.hoisted(() => ({ complete: vi.fn() }));
vi.mock("server-only", () => ({}));
// Formatting/budget tests use synthetic repeated filler sentences that the real quality gate (correctly) rejects;
// the gate is bypassed by default here, covered in caption-quality.test.ts, and wired for real in the last test.
const { useRealGate } = vi.hoisted(() => ({ useRealGate: { on: false } }));
vi.mock("./caption-quality", async (orig) => {
  const actual = await orig<typeof import("./caption-quality")>();
  return { ...actual, validateSportsCaption: (...a: Parameters<typeof actual.validateSportsCaption>) => (useRealGate.on ? actual.validateSportsCaption(...a) : undefined) };
});
vi.mock("@/lib/agent/config", () => ({
  getOpenAIConfig: () => ({ model: "test-model" }),
  createOpenAIClient: () => ({ chat: { completions: { create: complete } } }),
}));
beforeEach(() => complete.mockReset());

const item = (title: string, summary: string) => ({
  source: "Báo thể thao", url: "https://example.com/x", title, summary, publishedAt: 0,
});
let last = { title: "", body: "" };
// Formatting/budget tests: the source is the caption itself, so grounding checks are trivially satisfied (they are covered in caption-quality.test.ts).
const own = () => item(last.title, last.body);
const reply = (caption: object) => {
  last = caption as typeof last;
  complete.mockResolvedValueOnce({ choices: [{ message: { content: JSON.stringify(caption) } }] });
};
const base = { photoSubject: null, matchPhoto: null };
// Text with the (fallback or model) emoji removed, to assert facts/structure are untouched.
const noEmoji = (text: string) => text.replace(/\p{Extended_Pictographic}\uFE0F?[ \t]?/gu, "").replace(/[ \t]+$/gm, "").trim();

it("prompt asks for varied structure, optional emoji and no fixed pattern", async () => {
  reply({ ...base, title: "Hà Nội FC vào chung kết", body: "Thắng 2–1 nhờ bàn phút 88." });
  await writeSportsDraft(item("Hà Nội FC vào chung kết", "Thắng 2–1 nhờ bàn ở phút 88."));
  const system: string = complete.mock.calls[0][0].messages[0].content;
  expect(system).toContain("Chỉ dùng dữ kiện");
  expect(system).toContain("Emoji là tùy chọn");
  expect(system).toContain("KHÔNG theo khuôn cố định");
  expect(system).toContain("Không bịa cảm xúc");
  expect(system).not.toContain("Mỗi đoạn bắt đầu");
  expect(system).not.toMatch(/⚡ cho diễn biến|📉 cho hệ quả/);
  expect(system).not.toContain("một emoji mở đầu");
});

it("does not inject 🔥/⚡/👀 or paragraph structure into varied captions", async () => {
  const captions = [
    { title: "Lille hạ Bayern 1–0 ở C1", body: "Bàn duy nhất ở phút 90+2 giúp Lille thắng Bayern." }, // tin nhanh, không emoji
    { title: "Liverpool bị cầm hòa 2–2", body: "Hai lần dẫn trước, hai lần bị gỡ.\n\nKết quả khiến Liverpool kém đầu bảng 3 điểm. 📉\n\nHLV sẽ họp báo vào chiều mai." },
    { title: "⚽ Việt Nam thắng Lào 3–0", body: "Ba bàn thắng đến trong hiệp hai." },
    { title: "Chấn thương của Son", body: "Bối cảnh: Son rời sân ở phút 30.\nTheo nguồn tin, thời gian vắng mặt chưa được công bố." },
  ];
  const results = [];
  for (const c of captions) {
    reply({ ...base, ...c });
    results.push(await writeSportsDraft(item(c.title, c.body)));
  }
  for (const [i, r] of results.entries()) {
    // Facts and structure are untouched; a caption the model left emoji-free only gains one fallback emoji.
    expect(noEmoji(r.title)).toBe(noEmoji(captions[i].title));
    expect(noEmoji(r.body)).toBe(noEmoji(captions[i].body));
    expect(`${r.title}${r.body}`).not.toMatch(/🔥|⚡|👀/);
    expect(`${r.title}${r.body}`).toMatch(/\p{Extended_Pictographic}/u);
  }
  // không có mẫu "mỗi đoạn một emoji mở đầu"; số đoạn khác nhau
  expect(new Set(results.map((r) => r.body.split("\n\n").length)).size).toBeGreaterThan(1);
  for (const r of results) expect(r.title).not.toMatch(/^(?:🔥|⚡|👀)/u);
});

it("fallback: a plain model reply without emoji gets one contextual emoji and keeps facts", async () => {
  reply({ ...base, title: "Man City vô địch", body: "Man City giành chức vô địch sau trận hòa 1-1.\n\n\n\nĐây là lần thứ 9 của CLB." });
  const r = await writeSportsDraft(own());
  expect(`${r.title}${r.body}`.match(/\p{Extended_Pictographic}/gu)).toHaveLength(1);
  expect(`${r.title}${r.body}`).toMatch(/🏆|🥇/u);
  expect(noEmoji(r.title)).toBe("Man City vô địch");
  expect(noEmoji(r.body)).toBe("Man City giành chức vô địch sau trận hòa 1-1.\n\nĐây là lần thứ 9 của CLB.");
  expect(r.photoNeedsAction).toBe(true);
});

it("strips markdown markers (Telegram bold is applied by delivery) and caps emoji spam", async () => {
  reply({ ...base, title: "🔥🔥 **Arsenal** thắng", body: "⚡ *Arsenal* thắng 1–0 ⚽🏆👀🔥" });
  const r = await writeSportsDraft(own());
  expect(r.title).not.toMatch(/[*_`#]/);
  expect(r.body).not.toMatch(/[*_`#]/);
  expect(r.title.match(/\p{Extended_Pictographic}/gu)?.length).toBe(1);
  expect(r.body.match(/\p{Extended_Pictographic}/gu)?.length).toBeLessThanOrEqual(3);
  expect(r.body).toContain("Arsenal thắng 1–0");
});

it("still rejects oversized or invalid drafts and passes provider errors", async () => {
  reply({ ...base, title: "x".repeat(81), body: "ok" });
  await expect(writeSportsDraft(item("a", "b"))).rejects.toThrow();
  complete.mockResolvedValueOnce({ choices: [{ message: { content: "" } }] });
  await expect(writeSportsDraft(item("a", "b"))).rejects.toThrow("sports_editor_empty_response");
});

const words = (text: string) => text.split(/\s+/).filter(Boolean).length;
const sentence = (n: number) => `Câu số ${n} nêu diễn biến cụ thể của trận đấu giữa hai đội ở vòng đấu này.`;
const para = (from: number, count: number) => Array.from({ length: count }, (_, i) => sentence(from + i)).join(" ");

it("prompt drops the 1–2 sentence / 620 rule, sets word targets and the shared platform budget", async () => {
  reply({ ...base, title: "Tin", body: "Nội dung." });
  await writeSportsDraft(own());
  const { messages, max_completion_tokens } = complete.mock.calls[0][0];
  const system: string = messages[0].content;
  expect(system).not.toMatch(/620|mỗi đoạn 1–2 câu/);
  expect(system).toMatch(/50–80 từ/);
  expect(system).toMatch(/80–110 từ/);
  expect(system).toMatch(/110–140 từ/);
  expect(system).toMatch(/160–170 từ/);
  expect(system).not.toMatch(/180–250|150–220|120–180|180–250 từ/);
  expect(system).toContain("KHÔNG phải mức tối thiểu");
  expect(system).toContain(`${SPORTS_CAPTION_BUDGET} ký tự`);
  expect(system).toContain("không độn chữ");
  expect(system).toContain("không để cụt giữa câu");
  expect(max_completion_tokens).toBeLessThanOrEqual(1100); // không tăng chi phí đầu ra
});

it("keeps a realistic full-length multi-paragraph Vietnamese caption intact and within budget", async () => {
  const body = [para(1, 3), para(4, 3), para(7, 2)].join("\n\n");
  const title = "Lille hạ Bayern ở Champions League";
  expect(words(body)).toBeGreaterThan(100);
  reply({ ...base, title, body });
  const r = await writeSportsDraft(own());
  expect(noEmoji(r.body)).toBe(body);
  expect(r.body.split("\n\n")).toHaveLength(3);
  expect(`${r.title}\n\n${r.body}`.length).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
});

it("sparse input stays short: no filler is added", async () => {
  reply({ ...base, title: "Son dính chấn thương", body: "Son rời sân ở phút 30." });
  const r = await writeSportsDraft(own());
  expect(noEmoji(r.body)).toBe("Son rời sân ở phút 30.");
});

it("over-budget body is cut at paragraph/sentence boundary, never mid-sentence", async () => {
  const title = "Tin lớn";
  const body = [para(1, 5), para(6, 5), para(11, 5)].join("\n\n");
  expect(body.length).toBeGreaterThan(SPORTS_CAPTION_BUDGET);
  reply({ ...base, title, body });
  const r = await writeSportsDraft(own());
  expect(`${r.title}\n\n${r.body}`.length).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
  expect(r.body.endsWith(".")).toBe(true);
  expect(body.startsWith(r.body)).toBe(true);
  // chỉ gồm các câu nguyên vẹn
  for (const s of r.body.split(/\n\n|(?<=\.)\s/)) expect(s).toMatch(/^Câu số \d+ .*\.$/);
});

it("a single over-long paragraph is trimmed to whole sentences", async () => {
  reply({ ...base, title: "T", body: para(1, 14) });
  const r = await writeSportsDraft(own());
  expect(r.body.length).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET - 3);
  expect(r.body.endsWith("trận đấu giữa hai đội ở vòng đấu này.")).toBe(true);
});

it("counts emoji surrogate pairs in UTF-16 units against the budget", async () => {
  const title = "⚽ Chung kết";
  const body = Array.from({ length: 60 }, () => "Bàn thắng đẹp. 🏆").join(" ");
  reply({ ...base, title, body });
  const r = await writeSportsDraft(own());
  expect(`${r.title}\n\n${r.body}`.length).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
  expect(r.body.match(/\p{Extended_Pictographic}/gu)?.length).toBeLessThanOrEqual(3);
});

it("normalizes decomposed Vietnamese diacritics to NFC so length is not inflated", async () => {
  const nfd = "Việt Nam thắng".normalize("NFD");
  reply({ ...base, title: nfd, body: nfd });
  const r = await writeSportsDraft(own());
  expect(noEmoji(r.title)).toBe("Việt Nam thắng");
  expect(noEmoji(r.body)).toBe("Việt Nam thắng");
  expect(`${r.title}${r.body}`.match(/\p{Extended_Pictographic}/gu)).toHaveLength(1);
});

it("rejects captions that are empty after normalization", async () => {
  reply({ ...base, title: "Tin", body: "**__**" });
  await expect(writeSportsDraft(item("a", "b"))).rejects.toThrow("sports_editor_empty_caption");
  reply({ ...base, title: "***", body: "Nội dung" });
  await expect(writeSportsDraft(item("a", "b"))).rejects.toThrow("sports_editor_empty_caption");
});

it("a normalized full caption is accepted by Telegram photo delivery with correct bold title entity", async () => {
  const title = "⚽ Lille hạ Bayern";
  reply({ ...base, title, body: [para(1, 5), para(6, 5)].join("\n\n") });
  const draft = await writeSportsDraft(own());
  const adapter = socialPublisher("telegram");
  const payload = adapter.render({ title: draft.title, body: draft.body, image: new Uint8Array([1, 2, 3]) } as never);
  const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValue(
    new Response(JSON.stringify({ ok: true, result: { message_id: 7 } })));
  const outcome = await adapter.publish(payload, {
    targetRef: "-1001234567890", credentials: { reveal: () => "123:abc" }, idempotencyKey: "k",
  } as never);
  expect(outcome).toEqual({ ok: true, externalId: "7" });
  expect(fetchMock).toHaveBeenCalledTimes(1); // một bài, không gửi thêm tin nhắn
  const form = fetchMock.mock.calls[0][1]!.body as FormData;
  expect(String(fetchMock.mock.calls[0][0])).toContain("sendPhoto");
  expect(JSON.parse(String(form.get("caption_entities")))).toEqual([{ type: "bold", offset: 0, length: draft.title.length }]);
  expect(String(form.get("caption")).startsWith(draft.title)).toBe(true);
  expect(String(form.get("caption")).length).toBeLessThanOrEqual(1024);
  fetchMock.mockRestore();
});

it("prompt guides contextual emoji (not blanket omission) and forbids mid-paragraph placement", async () => {
  reply({ ...base, title: "Son chấn thương", body: "Son rời sân ở phút 30." });
  await writeSportsDraft(item("Son chấn thương", "Son rời sân ở phút 30."));
  const system: string = complete.mock.calls[0][0].messages[0].content;
  expect(system).toContain("đúng chủ đề");
  expect(system).toContain("KHÔNG đặt emoji giữa đoạn");
  expect(system).not.toContain("có thể không dùng, nếu dùng thì ít");
});

it("moves mid-paragraph emoji to paragraph end without adding, changing or dropping text", async () => {
  const cases = [
    { title: "Lille hạ Bayern", body: "Bàn thắng ⚽ đến ở phút 90+2. Lille thắng 1–0.", out: "Bàn thắng đến ở phút 90+2. Lille thắng 1–0. ⚽" },
    { title: "Chấn thương của Son 🩹", body: "🩹 Son rời sân.\n\nChưa rõ thời gian vắng mặt 📉 theo nguồn tin.", out: "🩹 Son rời sân.\n\nChưa rõ thời gian vắng mặt theo nguồn tin." },
    { title: "Man City vô địch 🏆", body: "Man City lên ngôi sau trận hòa 1-1.", out: "Man City lên ngôi sau trận hòa 1-1." },
  ];
  for (const c of cases) {
    reply({ ...base, title: c.title, body: c.body });
    const r = await writeSportsDraft(item(c.title, c.body));
    expect(r.body).toBe(c.out);
  }
});

it("offline batch: emoji vary by topic and position; some posts have none; none mid-paragraph", async () => {
  const batch = [
    { title: "⚽ Việt Nam thắng Lào 3–0", body: "Ba bàn thắng đến trong hiệp hai." },
    { title: "Chấn thương của Son", body: "Son rời sân ở phút 30. 🩹" },
    { title: "Mbappé gia hạn với Real", body: "💼 Hợp đồng mới kéo dài đến 2029.\n\nTheo CLB, hai bên đã ký xong." },
    { title: "Haaland cán mốc 100 bàn 📊", body: "Tiền đạo người Na Uy lập kỷ lục sau 105 trận." },
    { title: "Lille hạ Bayern 1–0", body: "Bàn duy nhất ở phút 90+2." },
    { title: "Lịch thi đấu vòng 10", body: "Vòng 10 khởi tranh tối thứ Sáu. 🗓️" },
  ];
  const out: string[] = [];
  for (const c of batch) {
    reply({ ...base, ...c });
    const r = await writeSportsDraft(item(c.title, c.body));
    out.push(`${r.title}\n${r.body}`);
    for (const para of r.body.split("\n\n")) {
      const mid = para.replace(/^\p{Extended_Pictographic}️?\s*/u, "").replace(/\s*\p{Extended_Pictographic}️?$/u, "");
      expect(mid).not.toMatch(/\p{Extended_Pictographic}/u);
    }
  }
  const all = out.join("\n");
  const kinds = new Set(all.match(/\p{Extended_Pictographic}/gu));
  expect(kinds.size).toBeGreaterThanOrEqual(5);
  // FN11 hotfix: every ordinary caption now carries emoji (model-chosen or the deterministic fallback).
  expect(out.filter((o) => !/\p{Extended_Pictographic}/u.test(o))).toEqual([]);
});

const emojiOf = (text: string) => text.match(/\p{Extended_Pictographic}/gu) ?? [];
const fullLength = (r: { title: string; body: string }) => `${r.title}\n\n${r.body}`.length;
// Emoji only at the start/end of the title or of a paragraph — never inside a sentence.
const expectNoMidParagraphEmoji = (r: { title: string; body: string }) => {
  for (const part of [r.title, ...r.body.split("\n\n")]) {
    const stripped = part.replace(/^\p{Extended_Pictographic}️?\s+/u, "").replace(/\s+\p{Extended_Pictographic}️?$/u, "");
    expect(stripped).not.toMatch(/\p{Extended_Pictographic}/u);
  }
};

it("FN11 hotfix: ordinary captions without model emoji get exactly one diverse contextual emoji in a valid position; no extra AI call", async () => {
  const ordinary = [
    { title: "Brentford đại thắng Burnley", body: "Brentford thắng Burnley 4-0 ở vòng đấu cuối tuần." },
    { title: "Man City vô địch", body: "Man City giành chức vô địch sau trận hòa 1-1." },
    { title: "Chelsea chiêu mộ tiền vệ", body: "Chelsea đạt thỏa thuận chuyển nhượng với tiền vệ trẻ." },
    { title: "Pep nói về chiến thuật", body: "HLV Pep chia sẻ cách xoay tua đội hình mùa này." },
    { title: "Lịch thi đấu vòng 12", body: "Vòng 12 khởi tranh tối thứ Sáu với nhiều cuộc đối đầu hấp dẫn." },
    { title: "Haaland lập kỷ lục", body: "Số liệu mới cho thấy Haaland cán mốc ghi bàn nhanh nhất." },
    { title: "Sao trẻ ra mắt đội một", body: "Tài năng trẻ của học viện lần đầu được trao cơ hội." },
    { title: "Nhận định cuối tuần", body: "Hai đội cùng tìm lại phong độ trước giờ bóng lăn." },
  ];
  const picked: string[] = [];
  for (const c of ordinary) {
    reply({ ...base, ...c });
    const r = await writeSportsDraft(own());
    const emoji = emojiOf(`${r.title}${r.body}`);
    expect(emoji).toHaveLength(1);
    expect(noEmoji(r.title)).toBe(c.title);
    expect(noEmoji(r.body)).toBe(c.body);
    expect(emoji[0]).not.toMatch(/🔥|⚡|👀/u);
    expect(r.title.length).toBeLessThanOrEqual(80);
    expect(fullLength(r)).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
    expectNoMidParagraphEmoji(r);
    picked.push(emoji[0] as string);
  }
  expect(complete).toHaveBeenCalledTimes(ordinary.length); // one model call per caption: the fallback is deterministic
  expect(new Set(picked).size).toBeGreaterThanOrEqual(5); // not one fixed default
});

it("FN11 hotfix: fallback placement varies across posts (title end/start, paragraph start/end)", async () => {
  const where = new Set<string>();
  for (let i = 0; i < 24; i++) {
    const title = `Đội ${i} thắng đậm`;
    const body = `Đội ${i} thắng đậm ở vòng ${i}.\n\nĐội khách chưa tìm được lối chơi.`;
    reply({ ...base, title, body });
    const r = await writeSportsDraft(own());
    const paragraphs = r.body.split("\n\n");
    if (/\p{Extended_Pictographic}$/u.test(r.title)) where.add("title-end");
    else if (/^\p{Extended_Pictographic}/u.test(r.title)) where.add("title-start");
    else if (/^\p{Extended_Pictographic}/u.test(paragraphs[0])) where.add("body-start");
    else if (/\p{Extended_Pictographic}$/u.test(paragraphs[paragraphs.length - 1])) where.add("body-end");
    expectNoMidParagraphEmoji(r);
  }
  expect(where.size).toBeGreaterThanOrEqual(3);
});

it("FN11 hotfix: sensitive topics get no emoji — judged on the draft AND on the source, and model emoji are removed too", async () => {
  const sensitive = [
    { title: "Cựu cầu thủ qua đời", body: "CLB gửi lời chia buồn tới gia đình sau khi ông qua đời ở tuổi 70." },
    { title: "Cầu thủ chấn thương nặng", body: "Anh bị đứt dây chằng và phải phẫu thuật, nghỉ nhiều tháng." },
    { title: "Bê bối ở CLB", body: "Vụ kiện khiến ban lãnh đạo bị điều tra." },
  ];
  for (const c of sensitive) {
    reply({ ...base, ...c });
    const plain = await writeSportsDraft(own());
    expect(emojiOf(`${plain.title}${plain.body}`)).toHaveLength(0);
    expect(plain.title).toBe(c.title);
    reply({ ...base, title: `${c.title} 😢`, body: `🙏 ${c.body} 🕊️` }); // model emoji on a sensitive story
    const stripped = await writeSportsDraft(own());
    expect(emojiOf(`${stripped.title}${stripped.body}`)).toHaveLength(0);
    expect(stripped.title).toBe(c.title);
    expect(stripped.body).toBe(c.body);
  }
  // Source-aware: the caption itself is mild, the RSS source reveals a serious story.
  reply({ ...base, title: "Tiền đạo vắng mặt dài hạn ⚽", body: "Anh sẽ nghỉ nhiều tháng 🩹 và CLB chưa công bố thời gian trở lại." });
  const src = item("Tiền đạo đứt dây chằng", "Tiền đạo bị đứt dây chằng chéo trước và sẽ phải phẫu thuật.");
  const r = await writeSportsDraft(src);
  expect(emojiOf(`${r.title}${r.body}`)).toHaveLength(0);
  reply({ ...base, title: "Đội trưởng vắng mặt", body: "Anh không có tên trong danh sách." });
  const r2 = await writeSportsDraft(item("Đội trưởng vắng mặt", "Đội trưởng bị cấm thi đấu hai trận vì kỷ luật."));
  expect(emojiOf(`${r2.title}${r2.body}`)).toHaveLength(0);
});

it("FN11 hotfix: model emoji are capped to 1–2 in TOTAL (title ≤ 1), grapheme-safe, never splitting ZWJ/skin-tone sequences", async () => {
  reply({ ...base, title: "Man City vô địch 🏆🥇", body: "Man City lên ngôi 🎉 sau trận hòa 1-1.\n\nĐây là lần thứ chín ⚽ của CLB. 🔥" });
  const a = await writeSportsDraft(own());
  expect(emojiOf(`${a.title}${a.body}`)).toHaveLength(2);
  expect(a.title).toBe("Man City vô địch 🏆");
  expectNoMidParagraphEmoji(a);
  const family = "👨‍👩‍👧";
  reply({ ...base, title: `Gia đình cầu thủ ${family}`, body: `Cổ động viên 👍🏽 vẫy cờ ${family} 🏆 và hát vang 🎉 suốt trận.` });
  const b = await writeSportsDraft(own());
  const segments = Array.from(new Intl.Segmenter("vi", { granularity: "grapheme" }).segment(`${b.title}${b.body}`), (s) => s.segment);
  const emojiGraphemes = segments.filter((g) => /\p{Extended_Pictographic}/u.test(g));
  expect(emojiGraphemes).toHaveLength(2);
  expect(emojiGraphemes[0]).toBe(family); // whole sequence kept
  expect(emojiGraphemes[1]).toBe("👍🏽"); // whole sequence kept (skin tone not orphaned)
  expect(`${b.title}${b.body}`).not.toMatch(/‍(?!\p{Extended_Pictographic})|(?<!\p{Extended_Pictographic})‍/u);
  expect(noEmoji(b.body)).not.toMatch(/\u{1F3FB}-\u{1F3FF}/u);
});

it("FN11 hotfix: fallback is applied AFTER fitting — fitBody cutting the only emoji away still yields one emoji within title 80 and the budget", async () => {
  const sentence = "Brentford thắng 4-0 và kiểm soát trận đấu từ đầu đến cuối";
  const long = `${Array.from({ length: 16 }, (_, i) => `${sentence}, phút ${i}.`).join(" ")} ⚽`; // the model's only emoji sits in the part that gets cut
  reply({ ...base, title: "Brentford đại thắng", body: long });
  const r = await writeSportsDraft(own());
  expect(emojiOf(`${r.title}${r.body}`)).toHaveLength(1);
  expect(fullLength(r)).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
  expect(r.body).toMatch(/[.!?…]( \p{Extended_Pictographic}️?)?$/u); // still ends on a whole sentence
  // A body that exactly fills the budget is trimmed to make room for the fallback emoji, never overflowing.
  const para = (n: number) => `Câu ${n} nói về diễn biến trận đấu giữa hai đội.`;
  const exact = Array.from({ length: 22 }, (_, i) => para(i)).join(" ");
  reply({ ...base, title: "Man City vô địch", body: exact });
  const fit = await writeSportsDraft(own());
  expect(emojiOf(`${fit.title}${fit.body}`)).toHaveLength(1);
  expect(fullLength(fit)).toBeLessThanOrEqual(SPORTS_CAPTION_BUDGET);
});

it("FN11 hotfix: a title already at 80 chars never exceeds 80 — the fallback goes to the body instead", async () => {
  for (let i = 0; i < 6; i++) {
    const t = `Man City vô địch ${i} `.padEnd(79, "x") + "y"; // exactly 80 characters
    expect(t).toHaveLength(80);
    reply({ ...base, title: t, body: `Man City giành chức vô địch ${i}.` });
    const r = await writeSportsDraft(own());
    expect(r.title).toBe(t);
    expect(r.title.length).toBeLessThanOrEqual(80);
    expect(emojiOf(r.body)).toHaveLength(1);
  }
});

it("FN11 hotfix: defeat / relegation / sacking news never gets a celebratory emoji (💪🥅🏆⚽👏)", async () => {
  const losses = [
    { title: "Burnley xuống hạng", body: "Burnley chính thức xuống hạng sau trận thua trên sân nhà." },
    { title: "Everton thua đậm Arsenal", body: "Everton thua Arsenal 0-4 ở vòng đấu cuối tuần." },
    { title: "Spurs sa thải HLV", body: "Spurs sa thải HLV sau chuỗi trận thất bại." },
    { title: "Leeds bị loại khỏi cúp", body: "Leeds thất bại ở vòng bốn và bị loại." },
  ];
  for (const c of losses) {
    reply({ ...base, ...c });
    const r = await writeSportsDraft(own());
    const emoji = emojiOf(`${r.title}${r.body}`);
    expect(emoji).toHaveLength(1);
    expect(emoji[0]).toMatch(/📉|🧐/u);
    expect(emoji[0]).not.toMatch(/💪|🥅|🏆|⚽|👏|🥇|🎉/u);
  }
  // The same words in the SOURCE steer the fallback even when the draft is vaguer.
  reply({ ...base, title: "Burnley nhận kết cục đau", body: "Đội bóng không thể tránh khỏi kịch bản xấu nhất." });
  const r = await writeSportsDraft(item("Burnley xuống hạng", "Burnley xuống hạng sau trận thua Brentford 0-4."));
  expect(emojiOf(`${r.title}${r.body}`)[0]).toMatch(/📉|🧐/u);
});

it("FN11 hotfix: the two production topics (Brentford 4-0 win; a defeat/relegation story) with offline fixtures", async () => {
  const brentford = item("Brentford thắng 4-0", "Brentford đánh bại đối thủ 4-0 trên sân nhà.");
  reply({ ...base, title: "Brentford thắng 4-0", body: "Brentford đánh bại đối thủ 4-0 trên sân nhà, chủ nhà làm chủ trận đấu từ đầu." });
  const win = await writeSportsDraft(brentford);
  expect(emojiOf(`${win.title}${win.body}`)).toHaveLength(1);
  expect(emojiOf(`${win.title}${win.body}`)[0]).toMatch(/⚽|🥅|👏/u);
  reply({ ...base, title: "Đội khách xuống hạng", body: "Họ chính thức xuống hạng sau trận thua 0-4." });
  const lost = await writeSportsDraft(item("Đội khách xuống hạng", "Đội khách xuống hạng sau trận thua 0-4."));
  expect(emojiOf(`${lost.title}${lost.body}`)).toHaveLength(1);
  expect(emojiOf(`${lost.title}${lost.body}`)[0]).toMatch(/📉|🧐/u);
});

it("FN11 hotfix: prompt requires emoji for ordinary captions, lists the sensitive exception and forbids repeated facts", async () => {
  reply({ ...base, title: "Hà Nội FC vào chung kết", body: "Thắng 2–1 nhờ bàn phút 88." });
  await writeSportsDraft(item("Hà Nội FC vào chung kết", "Thắng 2–1 nhờ bàn ở phút 88."));
  const system: string = complete.mock.calls[0][0].messages[0].content;
  expect(system).toContain("BẮT BUỘC có 1–2 emoji");
  expect(system).toContain("KHÔNG dùng emoji");
  expect(system).toContain("không nhắc lại cùng một tỉ số");
});

it("wiring (D4f): writeSportsDraft returns the draft + advisory numeric warning with the real quality gate; hard guards still reject", async () => {
  useRealGate.on = true;
  try {
    reply({ ...base, title: "Arsenal thắng 3-0", body: "Arsenal thắng Man City với tỉ số 3-0 ở Emirates." });
    const src = item("Arsenal thắng Man City 2-1", "Arsenal đánh bại Man City 2-1 tại Emirates nhờ bàn của Saka.");
    const out = await writeSportsDraft(src);
    expect(out.title).toMatch(/^(?:(?:⚽|🥅|👏) )?Arsenal thắng 3-0(?: (?:⚽|🥅|👏))?$/u);
    expect(out.captionWarnings).toEqual([{ reason: "ungrounded_number", detail: expect.objectContaining({ offending: ["3", "0"] }) }]);
    reply({ ...base, title: "Arsenal thắng 3-0", body: "Nội dung RSS cho biết Arsenal thắng Man City 3-0." });
    await expect(writeSportsDraft(src)).rejects.toThrow("sports_caption_meta_language");
  } finally { useRealGate.on = false; }
});
