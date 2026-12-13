import { technicalLimit } from "@/lib/content-profiles/system-rules";
import type { Item } from "./batch";
import { QC_CODE_VERSION, checkPost, checkSegment, fold, type CheckContext, type Violation } from "./checks";
import type { Snapshot } from "./profile";
import { isSupportedLanguage } from "./profile";

// Isolated copies of the legacy FN12 phrase lists (caption-quality.ts stays untouched; sync manually if they change).
const META = /(bài viết|bài báo|nội dung rss|tóm tắt|nguồn tin cho biết|theo nội dung|như đã đề cập|trong bài này|dưới đây là|sau đây là)/u;
const FILLER = /(thật sự đáng chú ý|điều này cho thấy rằng|không thể phủ nhận|chắc chắn sẽ còn|hãy cùng chờ đợi|cuộc chơi còn dài|thời gian sẽ trả lời|sự kiện đáng chú ý)/u;

/**
 * Unified QC (CP06 §2.6.4/§4.6): ONE pass over the FINAL rendered text. Blocking: facts (C1–C11), meta, platform/system/profile rules,
 * language, emoji. Advisory (never fails, never triggers a call): generic filler and repeated phrasing. No style score, no AI-authorship
 * claim, no detector evasion. `qc_text_pass` means only "eligible for the differentiation round"; it is not a fact-check.
 */
export type QcIssue = { rule: string; code: string; seq?: number };
export type QcResult = { outcome: "qc_text_pass" | "qc_fail" | "skipped"; blocking: QcIssue[]; warnings: QcIssue[]; qcCodeVersion: string };

const EMOJI = /\p{Extended_Pictographic}/gu;
const REWARD = /(share|chia se|tag|like)\s+(ngay\s+)?(de|va)\s+nhan\s+(qua|thuong|code)|nhan qua|trung thuong|quay so may man/;
const VI_LETTERS = /[ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ]/iu;
const EN_STOP = new Set("the and is are was were of to in for with that this it on at by from be as".split(" "));

export function runQc(item: Item, rendered: string, profile: Snapshot, check: CheckContext, opts: { hasImage: boolean; sensitive: boolean }): QcResult {
  const blocking: QcIssue[] = [], warnings: QcIssue[] = [];
  const block = (rule: string, code: string, seq?: number) => blocking.push({ rule, code, seq });
  if (!isSupportedLanguage(profile)) return { outcome: "skipped", blocking: [{ rule: "language", code: "language_unsupported" }], warnings, qcCodeVersion: QC_CODE_VERSION };

  const hard = Math.min(technicalLimit(profile.platform, opts.hasImage).hardLimit, profile.hardLimit);
  if (rendered.length > hard) block("length_hard", "over_hard_limit");
  if (profile.targetLength) {
    const dev = Math.abs(rendered.length - profile.targetLength) / profile.targetLength;
    if (profile.mandatory.has("target_length") ? dev > 0.15 : dev > 0.3) block("length_target", "outside_target");
    else if (dev > 0.15) warnings.push({ rule: "length_target", code: "target_deviation" });
  }
  const emojiN = (rendered.match(EMOJI) ?? []).length;
  const emojiMax = opts.sensitive || profile.sensitiveEmojiNone || profile.emoji === "none" ? 0 : 2;
  if (emojiN > emojiMax) block("emoji", opts.sensitive ? "system_rule:sensitive_topic_no_emoji" : "emoji_over_mode");
  const tags = item.hashtags.length;
  if (tags > profile.hashtagsMax) block("profile_conformance", "hashtags_over_max");

  const folded = fold(rendered);
  if (REWARD.test(folded)) block("profile_conformance", "reward_cta_never_conforms");
  const hasCta = item.segments.some((s) => s.field === "cta" || s.intent === "cta");
  if (profile.cta === "none" && hasCta) block("profile_conformance", "cta_not_allowed");
  const first = item.segments[0];
  if (profile.hook === "question" && !(first.text.trim().endsWith("?") && first.intent === "question")) (profile.mandatory.has("hook") ? block : (r: string, c: string) => warnings.push({ rule: r, code: c }))("profile_conformance", "hook_type_mismatch");
  if (profile.hook === "fact" && first.claim_ids.length === 0) (profile.mandatory.has("hook") ? block : (r: string, c: string) => warnings.push({ rule: r, code: c }))("profile_conformance", "hook_type_mismatch");

  const letters = (rendered.match(/\p{L}/gu) ?? []).length;
  const toks = folded.split(/\s+/).filter(Boolean);
  if ((letters >= 40 && !VI_LETTERS.test(rendered)) || (toks.length >= 8 && toks.filter((t) => EN_STOP.has(t)).length / toks.length > 0.25)) block("language", "language_mismatch");

  if (META.test(rendered.normalize("NFC").toLowerCase())) block("meta", "meta_language");
  for (const v of checkPost(item.segments, check) as Violation[]) block("facts", v.code, v.seq);
  // hashtags are publishable text too: judged like a segment linked to the item's claims (no QC bypass via tags)
  const allIds = [...new Set(item.segments.flatMap((x) => x.claim_ids))];
  for (const t of item.hashtags) {
    const words = t.replace(/^#/, "").replace(/_/g, " ").replace(/(\p{Ll})(\p{Lu})/gu, "$1 $2");
    for (const v of checkSegment({ field: "body", text: words, break_after: false, intent: "rhetoric", claim_ids: allIds }, 0, check, false)) block("facts", `hashtag_${v.code}`);
  }

  if (FILLER.test(rendered.normalize("NFC").toLowerCase())) warnings.push({ rule: "filler_repeat", code: "generic_filler" });
  const sents = rendered.split(/(?<=[.!?…])\s+|\n+/u).map((s) => fold(s).replace(/[^a-z0-9 ]/g, "").trim()).filter((s) => s.split(" ").length >= 4);
  if (new Set(sents).size < sents.length) warnings.push({ rule: "filler_repeat", code: "repeated_phrasing" });
  return { outcome: blocking.length ? "qc_fail" : "qc_text_pass", blocking, warnings, qcCodeVersion: QC_CODE_VERSION };
}
