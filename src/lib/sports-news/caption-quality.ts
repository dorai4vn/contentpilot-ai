/**
 * FN11-C: deterministic post-generation validation of Vietnamese sports captions. It runs on the output of the
 * existing generation path (no extra AI call) and fails closed: a caption that quotes text the source
 * does not contain (numeric mismatches are advisory warnings only), uses meta/filler language or repeats itself is rejected, so the story is skipped (never
 * padded or invented). It checks grounding heuristically; it is NOT a semantic fact check.
 */
export class CaptionQualityError extends Error {
  /**
   * `detail` (legacy; ungrounded_number is now an advisory CaptionWarning) holds bounded NUMERIC tokens (digits plus one "." decimal mark, max 12 chars,
   * max 8 each): the offending caption tokens and the source tokens. Never free text, so it cannot leak model output.
   */
  constructor(readonly reason: CaptionRejectReason, readonly detail?: { offending: string[]; source: string[] }) { super(`sports_caption_${reason}`); }
}
/** FN11-D4f: advisory only. A numeric mismatch never rejects a caption; it is reported with the same bounded numeric tokens. */
export type CaptionWarning = { reason: "ungrounded_number"; detail: { offending: string[]; source: string[] } };
export type CaptionRejectReason =
  | "low_information_source" | "ungrounded_number" | "invented_quote" | "meta_language" | "generic_filler" | "repeated_phrasing";

export const MIN_SOURCE_CHARS = 30;

const fold = (text: string) => text.normalize("NFC").toLowerCase();

export const META = /(bài viết|bài báo|nội dung rss|tóm tắt|nguồn tin cho biết|theo nội dung|như đã đề cập|trong bài này|dưới đây là|sau đây là)/u;
export const FILLER = /(thật sự đáng chú ý|điều này cho thấy rằng|không thể phủ nhận|chắc chắn sẽ còn|hãy cùng chờ đợi|cuộc chơi còn dài|thời gian sẽ trả lời|sự kiện đáng chú ý)/u;
const QUOTE = /["“«„]([^"”»“]{4,})["”»]/gu;

const GROUPED = /^\d{1,3}(?:[.,]\d{3})+$/;
/**
 * Canonical numeric tokens. Thousands grouping ("1,000" / "1.000") is stripped, but a decimal ("1.5", "2,5") stays "1.5" / "2.5",
 * so 1.5 and 15 are different facts. A trailing/leading separator is punctuation, not part of the number.
 */
export function numbers(text: string): string[] {
  return (text.match(/\d+(?:[.,]\d+)*/g) ?? []).map((n) => (GROUPED.test(n) ? n.replace(/[.,]/g, "") : n.replace(",", ".")));
}

// Small number words (en + vi). Only 2..12: "one"/"một" are ordinary articles/pronouns and would ground a fabricated "1".
const WORDS: Record<string, string> = {
  two: "2", three: "3", four: "4", five: "5", six: "6", seven: "7", eight: "8", nine: "9", ten: "10", eleven: "11", twelve: "12",
  hai: "2", bốn: "4", sáu: "6", bảy: "7", tám: "8", chín: "9", mười: "10",
};
const WORD = new RegExp(`(?<![\\p{L}\\p{N}])(${Object.keys(WORDS).join("|")})(?![\\p{L}\\p{N}])`, "gu");
function sourceNumbers(text: string): Set<string> {
  const set = new Set(numbers(text));
  for (const m of text.matchAll(WORD)) set.add(WORDS[m[1]]);
  return set;
}
const safeToken = (n: string) => (/^\d{1,12}(?:\.\d{1,12})?$/.test(n) ? n : "?");

function sentences(text: string): string[] {
  return text.split(/(?<=[.!?…])\s+|\n+/u).map((s) => fold(s).replace(/[^\p{L}\p{N}\s]/gu, "").replace(/\s+/g, " ").trim()).filter((s) => s.split(" ").length >= 4);
}

export function validateSportsCaption(caption: { title: string; body: string }, source: { title: string; summary: string }): CaptionWarning[] {
  const src = fold(`${source.title} ${source.summary}`);
  const text = fold(`${caption.title}\n${caption.body}`);
  if (src.replace(/\s+/g, " ").trim().length < MIN_SOURCE_CHARS) throw new CaptionQualityError("low_information_source");
  const known = sourceNumbers(src);
  const offending = numbers(text).filter((n) => !known.has(n));
  // Advisory (D4f): recorded, never thrown, and does not short-circuit the checks below.
  const warnings: CaptionWarning[] = offending.length
    ? [{ reason: "ungrounded_number", detail: { offending: [...new Set(offending)].slice(0, 8).map(safeToken), source: [...known].slice(0, 8).map(safeToken) } }] : [];
  for (const match of text.matchAll(QUOTE)) {
    if (!src.includes(match[1].trim())) throw new CaptionQualityError("invented_quote");
  }
  if (META.test(text)) throw new CaptionQualityError("meta_language");
  if (FILLER.test(text)) throw new CaptionQualityError("generic_filler");
  const parts = sentences(`${caption.title}. ${caption.body}`);
  if (new Set(parts).size < parts.length) throw new CaptionQualityError("repeated_phrasing");
  // Repeated 6-word phrase across the caption = copy-paste padding.
  const words = text.replace(/[^\p{L}\p{N}\s]/gu, " ").split(/\s+/).filter(Boolean);
  const seen = new Set<string>();
  for (let i = 0; i + 6 <= words.length; i++) {
    const gram = words.slice(i, i + 6).join(" ");
    if (seen.has(gram)) throw new CaptionQualityError("repeated_phrasing");
    seen.add(gram);
  }
  return warnings;
}
