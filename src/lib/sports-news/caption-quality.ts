/**
 * FN11-C: deterministic post-generation validation of Vietnamese sports captions. It runs on the output of the
 * existing generation path (no extra AI call) and fails closed: a caption that adds numbers or quotes the source
 * does not contain, uses meta/filler language or repeats itself is rejected, so the story is skipped (never
 * padded or invented). It checks grounding heuristically; it is NOT a semantic fact check.
 */
export class CaptionQualityError extends Error {
  constructor(readonly reason: CaptionRejectReason) { super(`sports_caption_${reason}`); }
}
export type CaptionRejectReason =
  | "low_information_source" | "ungrounded_number" | "invented_quote" | "meta_language" | "generic_filler" | "repeated_phrasing";

export const MIN_SOURCE_CHARS = 30;

const fold = (text: string) => text.normalize("NFC").toLowerCase();

const META = /(bài viết|bài báo|nội dung rss|tóm tắt|nguồn tin cho biết|theo nội dung|như đã đề cập|trong bài này|dưới đây là|sau đây là)/u;
const FILLER = /(thật sự đáng chú ý|điều này cho thấy rằng|không thể phủ nhận|chắc chắn sẽ còn|hãy cùng chờ đợi|cuộc chơi còn dài|thời gian sẽ trả lời|sự kiện đáng chú ý)/u;
const QUOTE = /["“«„]([^"”»“]{4,})["”»]/gu;

function numbers(text: string): string[] {
  return (text.match(/\d+(?:[.,]\d+)?/g) ?? []).map((n) => n.replace(/[.,]/g, ""));
}

function sentences(text: string): string[] {
  return text.split(/(?<=[.!?…])\s+|\n+/u).map((s) => fold(s).replace(/[^\p{L}\p{N}\s]/gu, "").replace(/\s+/g, " ").trim()).filter((s) => s.split(" ").length >= 4);
}

export function validateSportsCaption(caption: { title: string; body: string }, source: { title: string; summary: string }): void {
  const src = fold(`${source.title} ${source.summary}`);
  const text = fold(`${caption.title}\n${caption.body}`);
  if (src.replace(/\s+/g, " ").trim().length < MIN_SOURCE_CHARS) throw new CaptionQualityError("low_information_source");
  const known = new Set(numbers(src));
  if (numbers(text).some((n) => !known.has(n))) throw new CaptionQualityError("ungrounded_number");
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
}
