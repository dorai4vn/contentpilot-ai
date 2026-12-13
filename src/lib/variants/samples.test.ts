import { describe, expect, it } from "vitest";
import { resolveEffectiveProfile } from "@/lib/content-profiles/resolver";
import type { Layer } from "@/lib/content-profiles/types";
import { renderText } from "./batch";
import { ctx, seg } from "./fixtures";
import { snapshotProfile } from "./profile";
import { runQc } from "./qc";

// Representative OFFLINE Vietnamese samples (synthetic teams/people; no model call). They document what unified QC accepts/rejects;
// they are not a quality claim — human review rubric is in docs/architecture/CP06_ACCEPTANCE.md.
const layer: Layer = { scope: "hub", profileId: "h", revision: 1, rulesHash: "h", rules: { schema: 1, fields: { cta: { value: "soft", mandatory: false, enabled: true }, emoji: { value: "minimal", mandatory: false, enabled: true }, hashtags_max: { value: 0, mandatory: false, enabled: true } } } };
const profile = snapshotProfile(resolveEffectiveProfile([layer], { platform: "telegram", hasImage: false, sensitiveTopic: false }));
const run = (segments: ReturnType<typeof seg>[]) =>
  runQc({ output_id: "o", segments, hashtags: [], emoji_used: false }, renderText(segments), profile, ctx(), { hasImage: false, sensitive: false });

describe("acceptance samples (offline, Vietnamese)", () => {
  const pass: Record<string, ReturnType<typeof seg>[]> = {
    "S1 tin chắc chắn, giọng gọn": [seg("FC Alpha thắng Beta United 2-1.", ["result"]), seg("Một kết quả đáng nhớ cho đội chủ nhà.", [], { intent: "rhetoric" })],
    "S2 hook câu hỏi + dữ kiện": [seg("Ai làm chủ cuộc đối đầu cuối tuần?", [], { intent: "rhetoric" }), seg("FC Alpha đánh bại Beta United với tỷ số 2-1.", ["result"])],
    "S3 tin đồn có nguồn": [seg("Theo Báo Mẫu, Nam Quang đang đàm phán với Gamma City.", ["talks"])],
    "S4 chấn thương": [seg("Văn Huy nghỉ thi đấu 3 tuần vì chấn thương.", ["injury"])],
  };
  for (const [name, s] of Object.entries(pass)) it(`PASS ${name}`, () => expect(run(s)).toMatchObject({ outcome: "qc_text_pass", blocking: [] }));

  const fail: Record<string, ReturnType<typeof seg>[]> = {
    "A1 sai tỷ số": [seg("FC Alpha thắng Beta United 3-1.", ["result"])],
    "A2 tin đồn viết như xác nhận": [seg("Nam Quang đã chính thức gia nhập Gamma City.", ["talks"])],
    "A3 mất nguồn dẫn": [seg("Nam Quang đang đàm phán với Gamma City.", ["talks"])],
    "A4 sai thời gian chấn thương": [seg("Văn Huy nghỉ thi đấu 6 tuần.", ["injury"])],
  };
  for (const [name, s] of Object.entries(fail)) it(`FAIL ${name}`, () => expect(run(s).outcome).toBe("qc_fail"));
});
