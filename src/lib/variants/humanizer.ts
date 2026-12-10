/**
 * CP06 §2.6 Path 2 runtime guidance: SELECTED, compact Vietnamese rules adapted from Humanizer v4.0.0 (MIT, © 2025 Siqi Chen),
 * upstream blader/humanizer @ a32f24407364c74c812b43c15926d638bee1e072 (see /NOTICE). Native Vietnamese text; upstream English examples and
 * lists are not carried over, and no upstream code is imported. It rides inside the existing generation call: no extra model/API/dependency,
 * no rewrite pass, no standalone Anti-Slop gate, no score and no claim about detectors. Precedence: facts/hedges always win.
 */
export const HUMANIZER_REF = "blader/humanizer@a32f24407364c74c812b43c15926d638bee1e072";
export const HUMANIZER_VERSION = "humanizer-vi-1";
export const HUMANIZER_MAX_TOKENS = 300; // UNVERIFIED proposal (design §2.6.3): no tokenizer is bundled and none was run, so 300 is NOT a measured bound. Verify it against the real
// provider tokenizer before activation (D-2/D-8 gate).

export const HUMANIZER_GUIDANCE = [
  `Văn phong (${HUMANIZER_VERSION}, ${HUMANIZER_REF}). Dữ kiện và mức độ chắc chắn của claim luôn thắng các gợi ý này.`,
  "- Chủ ngữ rõ, động từ chủ động; một chi tiết cụ thể thay cho lời khen chung chung.",
  "- Đổi cách mở bài, nhịp câu và câu kết; không lặp câu hỏi/CTA cuối bài, không dựng bối cảnh dài dòng trước ý chính.",
  "- Tránh ba ý xếp hàng cho đủ nhịp, \"không chỉ… mà còn…\", chuỗi từ bổ nghĩa chồng nhau, \"nhiều người cho rằng\" không rõ nguồn, lời nâng tầm quan trọng.",
  "- Không giọng trợ lý, không câu dẫn kiểu \"dưới đây là\".",
  "- Không bịa người xem, trải nghiệm cá nhân, phản ứng người hâm mộ hay lời hứa tương tác.",
  "- Giọng, độ dài, emoji, CTA, IN HOA theo profile của kênh.",
  "- Giữ nguyên rào đón và nguồn mà claim yêu cầu; không thêm dữ kiện, số, tên, trích dẫn nào ngoài claim được cấp.",
].join("\n");
