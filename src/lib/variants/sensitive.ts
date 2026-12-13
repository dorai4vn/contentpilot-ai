import type { Claim } from "./claims";

// Isolated copy of the legacy FN12 sensitive-topic list (editor.ts is server-only and stays untouched; sync manually). Lexical detector, not semantic proof.
const SENSITIVE = /(qua đời|tử vong|từ trần|tang lễ|đột tử|ung thư|tai nạn|đứt dây chằng|gãy (?:chân|xương|cổ|tay)|chấn thương nặng|phẫu thuật|bị bắt|bắt giữ|vụ kiện|bị kiện|kiện tụng|khởi kiện|tòa án|bê bối|scandal|phân biệt chủng tộc|kỷ luật|cấm thi đấu|án phạt|doping|lạm dụng|bạo lực|thương vong|died|death|funeral|cancer|arrest|racis|abuse)/iu;

/** Sensitive when the pinned source facts (injury predicate or sensitive words in claim text) or the output text hit the list: 0 emoji, system rule wins. */
export function isSensitiveStory(claims: readonly Claim[], rendered: string): boolean {
  const strings = (c: Claim) => Object.values(c as unknown as Record<string, unknown>).filter((v): v is string => typeof v === "string").join(" ");
  return SENSITIVE.test(rendered.normalize("NFC")) || claims.some((c) => c.predicate === "injury_duration" || SENSITIVE.test(strings(c).normalize("NFC")));
}
