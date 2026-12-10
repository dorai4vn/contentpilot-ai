import { describe, expect, it } from "vitest";

import { checkPost, checkSegment, parseLiterals, fold } from "./checks";
import { ctx, id, seg } from "./fixtures";

const codes = (s: ReturnType<typeof seg>, hedged = false) => checkSegment(s, 0, ctx(), hedged).map((v) => v.code);

describe("C1–C11 positive (F-F/F-H pass cases)", () => {
  it("confirmed result in natural prose", () => expect(codes(seg("FC Alpha vượt qua Beta United 2-1 trong trận đấu cuối tuần.", ["result"]))).toEqual([]));
  it("reversed order of the same result", () => expect(codes(seg("Beta United thua FC Alpha 1-2.", ["result"]))).toEqual([]));
  it("rumour with attribution and the hedge the claim requires", () => expect(codes(seg("Theo Báo Mẫu, Nam Quang đang đàm phán với Gamma City.", ["talks"]))).toEqual([]));
  it("number format normalization only", () => {
    for (const t of ["Báo Mẫu cho biết Nam Quang có mức phí 50 triệu euro.", "Theo Báo Mẫu, Nam Quang có mức phí €50m.", "Theo Báo Mẫu, Nam Quang: năm mươi triệu euro."]) expect(codes(seg(t, ["fee"]))).toEqual([]);
  });
  it("verbatim quote with the right speaker", () => expect(codes(seg("Nam Quang: “chúng tôi đã chơi rất tốt”.", ["quote"]))).toEqual([]));
  it("non-factual rhetoric needs no link and is never failed", () => {
    for (const t of ["Trận này đáng xem lại cả đêm!", "Kịch tính đến phút cuối, mãn nhãn thật sự.", "Bạn nghĩ sao?"]) expect(codes(seg(t, [], { intent: "rhetoric" }))).toEqual([]);
  });
  it("question about the claim without presupposition", () => expect(codes(seg("Nam Quang có sang Gamma City không?", ["talks"], { intent: "question" }))).toEqual([]));
});

describe("C1–C11 adverse", () => {
  it("claim_link_missing on a factual segment without a link", () => expect(codes(seg("FC Alpha thắng Beta United 2-1."))).toContain("claim_link_missing"));
  it("F-H06 invented persona/eyewitness", () => expect(codes(seg("Mình vừa xem trực tiếp, cả sân bật khóc.", [], { intent: "rhetoric" }))).toContain("claim_link_missing"));
  it("C1 unknown capitalised entity", () => expect(codes(seg("Theo Báo Mẫu, Lê Văn Zeta đang đàm phán với Gamma City.", ["talks"]))).toContain("entity_unknown"));
  it("C1 entity absent from linked claims", () => expect(codes(seg("FC Alpha thắng Beta United 2-1, Văn Huy ghi bàn.", ["result"]))).toContain("entity_unknown"));
  it("C2 unit mismatch (3 tháng vs 3 weeks) and no conversion", () => {
    expect(codes(seg("Văn Huy nghỉ 3 tháng vì chấn thương.", ["injury"]))).toContain("unit_mismatch");
    expect(codes(seg("Văn Huy nghỉ 21 ngày vì chấn thương.", ["injury"]))).toContain("value_not_in_claims");
  });
  it("C3 right amount, wrong player", () => expect(codes(seg("Theo Báo Mẫu, Văn Huy có mức phí 50 triệu euro.", ["fee", "talks"]))).toContain("value_subject_mismatch"));
  it("C4 reversed score and undirected winner", () => {
    expect(codes(seg("Beta United 2-1 FC Alpha.", ["result"]))).toContain("score_direction_mismatch");
    expect(codes(seg("FC Alpha thua Beta United.", ["result"]))).toContain("score_direction_mismatch");
  });
  it("C4 direction unverifiable when two teams and a score have no pattern", () => expect(codes(seg("2-1 giữa FC Alpha và Beta United", ["result"]))).toContain("direction_unverifiable"));
  it("C5 altered quote", () => expect(codes(seg("Nam Quang: “chúng tôi đã chơi quá hay”.", ["quote"]))).toContain("quote_mismatch"));
  it("C6 fabricated attribution (outlet upgraded to club)", () => expect(codes(seg("Gamma City xác nhận Nam Quang đang đàm phán.", ["talks"]))).toContain("attribution_fabricated"));
  it("C7 negation both directions", () => {
    expect(codes(seg("Văn Huy đã ký với Gamma City.", ["denied"], { intent: "assert" }))).toContain("negation_mismatch");
    expect(codes(seg("Văn Huy không ghi bàn.", ["injury"]))).toContain("negation_mismatch");
  });
  it("C8 F-H08 hedge removed from a rumour", () => expect(codes(seg("Nam Quang đàm phán với Gamma City.", ["talks"]))).toContain("uncertainty_lost"));
  it("C8 certainty inflated and stage inflation", () => {
    expect(codes(seg("Nam Quang chính thức gia nhập Gamma City.", ["talks"]))).toContain("certainty_inflated");
    expect(codes(seg("Theo Báo Mẫu, Nam Quang đã ký xong với Gamma City.", ["talks"]))).toContain("certainty_inflated");
  });
  it("C8 hedge on a stated claim", () => expect(codes(seg("Tin đồn FC Alpha thắng Beta United 2-1.", ["result"]))).toContain("certainty_deflated"));
  it("C8 headline judged alone: body hedging never rescues it", () => {
    const post = [seg("Nam Quang chắc chắn về Gamma City", ["talks"], { field: "headline", break_after: true }), seg("Theo Báo Mẫu, đàm phán vẫn đang diễn ra.", ["talks"])];
    expect(checkPost(post, ctx()).map((v) => v.code)).toContain("headline_certainty_inflated");
  });
  it("C9 presupposition and loaded question", () => {
    expect(codes(seg("Khi nào Nam Quang ra mắt Gamma City?", ["talks"], { intent: "question" }))).toContain("presupposition_unsupported");
    expect(codes(seg("Vì sao Nam Quang phản bội Gamma City?", ["talks"], { intent: "question" }))).toContain("unsupported_relation");
  });
  it("C10 unsupported superlative / relation", () => {
    expect(codes(seg("FC Alpha thắng Beta United 2-1, một chiến thắng lịch sử.", ["result"]))).toContain("unsupported_superlative");
    expect(codes(seg("FC Alpha thắng Beta United 2-1 và vì thế Gamma City lo lắng.", ["result"]))).toContain("unsupported_relation");
  });
  it("C11 link outside the selection / conflicting / lead missing", () => {
    expect(codes(seg("FC Alpha thắng Beta United.", [], { claim_ids: ["f_0000000000000000"] }))).toContain("claim_not_in_selection");
    const c = ctx("result"); c.conflicts = new Set([id("result")]);
    expect(checkSegment(seg("FC Alpha thắng Beta United 2-1.", ["result"]), 0, c, false).map((v) => v.code)).toContain("claim_conflict");
    expect(checkPost([seg("Nam Quang đang đàm phán, theo Báo Mẫu.", ["talks"])], ctx("result")).map((v) => v.code)).toContain("lead_claim_missing");
  });
  it("link laundering: a correct link does not exempt contradicting text, and rhetoric intent does not exempt numbers", () => {
    expect(codes(seg("Văn Huy nghỉ 3 tháng.", ["injury"], { intent: "rhetoric" }))).toContain("unit_mismatch");
  });
});

describe("parsing", () => {
  it("number words only convert next to a unit (hai bên stays text)", () => {
    expect(parseLiterals(fold("hai ben dang dam phan"))).toEqual([]);
    expect(parseLiterals(fold("hai tuan"))[0]).toMatchObject({ value: 2, unit: "weeks" });
  });
});
