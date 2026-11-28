import { describe, expect, it } from "vitest";
import { CaptionQualityError, validateSportsCaption, type CaptionRejectReason } from "./caption-quality";

// Deterministic fixtures written by hand (NOT real model output, NOT a real-output audit).
const src = (title: string, summary: string) => ({ title, summary });
const reasonOf = (fn: () => unknown): CaptionRejectReason | null => {
  try { fn(); return null; } catch (e) { if (e instanceof CaptionQualityError) return e.reason; throw e; }
};

const score = src("Arsenal thắng Man City 2-1 ở Premier League", "Arsenal đánh bại Man City 2-1 tại Emirates, Saka ghi bàn ở phút 78 và đội chủ nhà kém đầu bảng 1 điểm.");
const transfer = src("Real Madrid hỏi mua Rice", "Real Madrid được cho là quan tâm đến tiền vệ Declan Rice của Arsenal, chưa có đề nghị chính thức nào được gửi.");
const injury = src("Salah chấn thương gân kheo", "Mohamed Salah dính chấn thương gân kheo trong buổi tập, CLB cho biết sẽ đánh giá thêm trong vài ngày tới.");
const quote = src("Arteta nói về trận đấu", "HLV Arteta nói: \"Các cầu thủ đã chơi rất tốt trong hiệp hai\" sau trận thắng Man City.");

describe("validateSportsCaption (deterministic, mock fixtures)", () => {
  it("accepts a grounded score caption with 🔥-free varied emoji at the edge", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal hạ Man City 2-1 ⚽", body: "Saka ghi bàn ở phút 78 giúp Arsenal thắng 2-1 tại Emirates.\n\nĐội chủ nhà kém đầu bảng 1 điểm. 📊" }, score))).toBeNull();
  });
  it("D4f: an invented score, minute or stat is an advisory warning, not a rejection", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng 3-1", body: "Saka ghi bàn ở phút 78." }, score))).toBeNull();
    expect(validateSportsCaption({ title: "Arsenal thắng 3-1", body: "Saka ghi bàn ở phút 78." }, score)[0]).toMatchObject({ reason: "ungrounded_number", detail: { offending: ["3"] } });
    expect(validateSportsCaption({ title: "Arsenal thắng", body: "Saka ghi bàn ở phút 78 và là bàn thứ 20 trong mùa." }, score)[0].detail.offending).toEqual(["20"]);
  });
  it("transfer: accepts hedged rumour; invented fee only warns", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Real quan tâm Rice", body: "Real Madrid được cho là quan tâm Declan Rice, nhưng chưa có đề nghị chính thức." }, transfer))).toBeNull();
    expect(reasonOf(() => validateSportsCaption({ title: "Real mua Rice", body: "Real Madrid chi 120 triệu euro cho Declan Rice." }, transfer))).toBeNull();
  });
  it("injury/sensitive: accepts zero-emoji factual caption", () => {
    const out = { title: "Salah dính chấn thương gân kheo", body: "Tiền đạo của Liverpool cần đánh giá thêm trong vài ngày tới." };
    expect(/\p{Extended_Pictographic}/u.test(out.title + out.body)).toBe(false);
    expect(reasonOf(() => validateSportsCaption(out, injury))).toBeNull();
  });
  it("quotes: verbatim quote allowed, fabricated quote rejected", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Arteta khen học trò", body: "Arteta nói: \"Các cầu thủ đã chơi rất tốt trong hiệp hai\" sau trận thắng Man City." }, quote))).toBeNull();
    expect(reasonOf(() => validateSportsCaption({ title: "Arteta nói", body: "Arteta khẳng định: \"Chúng tôi sẽ vô địch mùa này\" sau trận." }, quote))).toBe("invented_quote");
  });
  it("low-information source is skipped rather than padded", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Tin nóng", body: "Một diễn biến mới vừa xảy ra." }, src("Tin", "Nội dung.")))).toBe("low_information_source");
  });
  it("meta language and generic filler are rejected", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng", body: "Bài viết tóm tắt trận Arsenal thắng Man City 2-1." }, score))).toBe("meta_language");
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng", body: "Arsenal thắng Man City 2-1. Hãy cùng chờ đợi những diễn biến tiếp theo." }, score))).toBe("generic_filler");
  });
  it("duplicate sentences and repeated phrasing are rejected", () => {
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng", body: "Arsenal thắng Man City ở Emirates.\n\nArsenal thắng Man City ở Emirates." }, score))).toBe("repeated_phrasing");
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng", body: "Saka ghi bàn giúp Arsenal vượt qua Man City tại Emirates. Điều đó cho thấy Arsenal vượt qua Man City tại Emirates." }, score))).toBe("repeated_phrasing"); // shared 6-word phrase = padding
  });
  it("long Unicode caption with distinct sentences stays valid (budget is enforced by normalizeSportsCaption)", () => {
    const body = ["Arsenal thắng 2-1 trước Man City.", "Saka ghi bàn ở phút 78 tại Emirates.", "Đội chủ nhà kém đầu bảng đúng 1 điểm.", "Premier League còn nhiều vòng đấu phía trước.", "Pep Guardiola phải tìm cách đáp trả ở lượt tới."].join("\n\n");
    expect(reasonOf(() => validateSportsCaption({ title: "Arsenal thắng Man City", body }, score))).toBeNull();
  });
});
