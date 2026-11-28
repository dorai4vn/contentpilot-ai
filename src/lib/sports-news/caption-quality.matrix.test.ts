import { describe, expect, it } from "vitest";
import { CaptionQualityError, numbers, validateSportsCaption, type CaptionRejectReason } from "./caption-quality";

// D4e: deterministic offline matrix over every guard category. Hand-written synthetic fixtures, NOT model output, NOT a live audit.
const src = (title: string, summary: string) => ({ title, summary });
const run = (cap: { title: string; body: string }, s: { title: string; summary: string }) => {
  try { validateSportsCaption(cap, s); return null; } catch (e) { if (e instanceof CaptionQualityError) return e; throw e; }
};
const reason = (cap: { title: string; body: string }, s: { title: string; summary: string }): CaptionRejectReason | "ungrounded_number" | null =>
  run(cap, s)?.reason ?? validateSportsCaption(cap, s)[0]?.reason ?? null;

const match = src("Arsenal beat Man City 2-1", "Arsenal beat Man City 2-1 at the Emirates. Saka scored twice, including a 90+4 winner, and the hosts moved to 1.5 points clear. Two penalties were saved.");

describe("numbers(): decimal vs grouped semantics", () => {
  it("keeps 1.5 and 15 distinct (previous implementation collapsed both to '15')", () => {
    expect(numbers("1.5")).toEqual(["1.5"]);
    expect(numbers("15")).toEqual(["15"]);
    expect(numbers("2,5")).toEqual(["2.5"]);
  });
  it("strips thousands grouping in either locale", () => {
    expect(numbers("1,000")).toEqual(["1000"]);
    expect(numbers("1.000")).toEqual(["1000"]);
    expect(numbers("52.000 khán giả, 1,234,567")).toEqual(["52000", "1234567"]);
  });
  it("splits scores and minutes", () => {
    expect(numbers("2-1 phút 90+3 ở phút 78'")).toEqual(["2", "1", "90", "3", "78"]);
  });
  it("trailing punctuation is not part of the number", () => {
    expect(numbers("thắng 2-1. Phút 78, Saka")).toEqual(["2", "1", "78"]);
  });
});

describe("ungrounded_number matrix", () => {
  const ok = (title: string, body: string, s = match) => expect(reason({ title, body }, s)).toBeNull();
  const bad = (title: string, body: string, s = match) => expect(reason({ title, body }, s)).toBe("ungrounded_number");
  it("accepts grounded score/minute/decimal/grouped numbers", () => {
    ok("Arsenal hạ Man City 2-1", "Saka lập cú đúp, bàn thắng ở phút 90+4 đưa chủ nhà hơn 1.5 điểm.");
    ok("Chi 52.000 người", "Sân có 52.000 khán giả.", src("Crowd", "A crowd of 52,000 watched the game at the stadium today."));
  });
  it("rejects 15 when source has only 1.5 (and vice versa) - collision regression", () => {
    bad("Arsenal hạ Man City", "Chủ nhà hơn 15 điểm.");
    bad("Hơn 1.5 điểm", "Arsenal thắng.", src("Gap", "Arsenal lead the table by 15 points after the win over Man City today."));
  });
  it("rejects hallucinated score, stat, date, ranking, round and win-points", () => {
    bad("Arsenal thắng 3-1", "Saka ghi bàn.");
    bad("Arsenal thắng", "Đây là bàn thứ 20 của Saka mùa này.");
    bad("Arsenal thắng", "Trận diễn ra ngày 12/03 tại Emirates.");
    bad("Arsenal lên hạng 7", "Man City thua.");
    bad("Arsenal thắng", "Vòng 12 Premier League.");
    bad("Arsenal thắng", "Arsenal có thêm 3 điểm quý giá.");
    bad("Arsenal thắng", "Mùa giải 2025/26 đang nóng.");
  });
  it("KNOWN LIMIT: grounding is per-token, so a score rebuilt from grounded digits (3-1 from '90+3' and '2-1') is not caught", () => {
    expect(reason({ title: "Arsenal thắng 3-1", body: "Saka ghi bàn." }, src("Win", "Arsenal beat Man City 2-1 at the Emirates with a 90+3 winner from Saka on Sunday."))).toBeNull();
  });
  it("number words in the SOURCE ground digits in the caption (2..12 only)", () => {
    ok("Saka ghi 2 bàn", "Saka có 2 bàn thắng, Arsenal thắng.", src("Saka double", "Saka scored two goals as Arsenal won the derby against Man City."));
    ok("Saka lập cú đúp", "Saka ghi 2 bàn vào lưới Man City.", src("Saka lập cú đúp", "Saka ghi hai bàn vào lưới Man City trong chiến thắng của Arsenal."));
  });
  it("'one'/'một' never ground the digit 1 (articles/pronouns)", () => {
    bad("Arsenal thắng", "Arsenal hơn 1 điểm.", src("Win", "Arsenal won one of the biggest games against Man City this season."));
    bad("Arsenal thắng", "Arsenal hơn 3 điểm.", src("Thắng", "Arsenal thắng Man City ba trận liên tiếp trong năm nay ở Premier League."));
  });
  it("number words in the caption do not need grounding (no digits)", () => {
    ok("Saka lập cú đúp", "Saka ghi hai bàn vào lưới Man City.");
  });
  it("diagnostic detail is bounded numeric tokens only", () => {
    const w = validateSportsCaption({ title: "Arsenal thắng 3-1", body: "Phút 78 Saka ghi bàn." }, match);
    expect(w).toHaveLength(1);
    expect(w[0].detail.offending).toEqual(["3", "78"]);
    expect(w[0].detail.source.every((t) => /^\d+(\.\d+)?$/.test(t))).toBe(true);
    expect([...w[0].detail.offending, ...w[0].detail.source].join("")).not.toMatch(/[^0-9.]/);
  });
  it("detail is capped at 8 tokens and never carries text", () => {
    expect(validateSportsCaption({ title: "Số", body: "11 22 33 44 55 66 77 88 99 100 111" }, match)[0].detail.offending.length).toBe(8);
  });
  it("D4f: a numeric warning does NOT short-circuit other guards (quote/meta/filler/repetition still reject)", () => {
    expect(run({ title: "Arsenal thắng 3-1", body: "Nội dung RSS cho biết Arsenal thắng." }, match)?.reason).toBe("meta_language");
    expect(run({ title: "Arsenal thắng 3-1", body: "Không thể phủ nhận Arsenal chơi hay." }, match)?.reason).toBe("generic_filler");
    expect(run({ title: "Arsenal thắng 3-1", body: "Saka nói: \"Chúng tôi sẽ vô địch\" sau trận." }, match)?.reason).toBe("invented_quote");
    expect(run({ title: "Arsenal 3-1", body: "Saka ghi hai bàn rất đẹp mắt. Saka ghi hai bàn rất đẹp mắt." }, match)?.reason).toBe("repeated_phrasing");
    expect(run({ title: "Arsenal 3-1", body: "Arsenal." }, src("Tin", "Ngắn."))?.reason).toBe("low_information_source");
  });
  it("other reasons carry no detail", () => {
    expect(run({ title: "Arsenal thắng", body: "Bài viết nói về Arsenal." }, match)?.detail).toBeUndefined();
  });
});

describe("other guard categories (no gate loosened)", () => {
  const longSrc = src("Salah fined", "Mohamed Salah said: \"We will bounce back stronger\" after the defeat at Anfield on Sunday evening.");
  it("quotes", () => {
    expect(reason({ title: "Salah", body: "Salah nói: \"We will bounce back stronger\" sau trận." }, longSrc)).toBeNull();
    expect(reason({ title: "Salah", body: "Salah nói: \"Chúng tôi sẽ vô địch\" sau trận." }, longSrc)).toBe("invented_quote");
  });
  it("meta, filler, repetition, low information", () => {
    expect(reason({ title: "Arsenal thắng", body: "Nội dung RSS cho biết Arsenal thắng." }, match)).toBe("meta_language");
    expect(reason({ title: "Arsenal thắng", body: "Không thể phủ nhận Arsenal chơi hay." }, match)).toBe("generic_filler");
    expect(reason({ title: "Arsenal thắng", body: "Saka ghi hai bàn rất đẹp mắt. Saka ghi hai bàn rất đẹp mắt." }, match)).toBe("repeated_phrasing");
    expect(reason({ title: "Tin", body: "Arsenal." }, src("Tin", "Ngắn."))).toBe("low_information_source");
  });
  it("source name / photo metadata digits are NOT allowed grounding (only title + summary)", () => {
    expect(reason({ title: "Arsenal thắng", body: "Theo 90min, Arsenal thắng." }, src("Arsenal beat Man City", "Arsenal beat Man City at the Emirates on Sunday afternoon in the league."))).toBe("ungrounded_number");
  });
});
