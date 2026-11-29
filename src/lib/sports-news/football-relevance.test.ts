import { describe, expect, it } from "vitest";
import { classifyFootballRelevance, isHistoricalStory } from "./football-relevance";

const f = (title: string, summary = "") => classifyFootballRelevance({ title, summary }).football;

describe("football relevance gate (offline fixtures from the D5b pilot failure pattern)", () => {
  it("excludes clearly non-football multi-sport / other-sport stories before any paid call", () => {
    expect(f("Đoàn thể thao Việt Nam giành thêm huy chương vàng bơi lội tại SEA Games", "Môn bơi lội và điền kinh mang về 5 HCV")).toBe(false);
    expect(f("Đại hội Thể thao toàn quốc: điền kinh khai mạc", "Hàng nghìn VĐV tham dự")).toBe(false);
    expect(f("Nguyễn Thùy Linh vô địch cầu lông")).toBe(false);
    expect(f("Tay vợt Alcaraz vào chung kết tennis")).toBe(false);
    expect(f("Đại hội thể thao quốc gia", "Bóng đá nam cũng góp mặt cùng bơi lội, điền kinh")).toBe(false); // football buried in a medal table does not rescue it
  });
  it("keeps legitimate football incl. youth, women, transfers and national-team stories", () => {
    expect(f("U17 Việt Nam thắng đậm U17 Indonesia", "Tiền đạo trẻ lập cú đúp")).toBe(true);
    expect(f("Tuyển nữ Việt Nam chuẩn bị cho vòng loại", "HLV công bố danh sách")).toBe(true);
    expect(f("Chelsea chốt chuyển nhượng tiền đạo mới")).toBe(true);
    expect(f("Đội tuyển bóng đá nam Việt Nam tại SEA Games", "Thầy trò HLV Kim Sang-sik")).toBe(true);
    expect(f("Neymar nhìn lại thời Barcelona", "Cựu tiền đạo Santos")).toBe(true);
    expect(f("HLV Pochettino nói về áp lực của tuyển Mỹ")).toBe(true); // no other-sport signal: kept
  });
  it("detects explicit historical framing only", () => {
    expect(isHistoricalStory({ title: "Neymar nhìn lại khoảnh khắc năm xưa", summary: "" })).toBe(true);
    expect(isHistoricalStory({ title: "Neymar ghi bàn cho Santos", summary: "Đêm qua" })).toBe(false);
  });
});

describe("FN11-D5e historical pattern", () => {
  it("flags the Neymar 'Ngày … bắt đầu' retrospective title", () => {
    expect(isHistoricalStory({ title: "Ngày Neymar bắt đầu có ý định rời bỏ Barcelona" })).toBe(true);
  });
  it("does not flag current-news titles starting with Ngày", () => {
    expect(isHistoricalStory({ title: "Ngày mai Arsenal bắt đầu hành trình tại Champions League" })).toBe(false);
    expect(isHistoricalStory({ title: "Arsenal bắt đầu chiến dịch mới" })).toBe(false);
  });
});
