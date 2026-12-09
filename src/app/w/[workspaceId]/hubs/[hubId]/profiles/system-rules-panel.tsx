import { ExternalLink, Lock } from "lucide-react";

import { SYSTEM_RULES, type SystemRule } from "@/lib/content-profiles/system-rules";

import { Badge } from "../../../../_components/ui";

/**
 * Presentation-only Vietnamese summaries keyed by rule id. The catalogue (src/lib/content-profiles/system-rules.ts), its policy
 * version and hash are NOT changed; unknown ids fall back to the catalogue text. "[U]" (unverified) is kept wherever the source says so.
 */
export const SYSTEM_RULE_VI: Record<string, string> = {
  telegram_text_4096: "Tin nhắn Telegram dài 1–4096 ký tự (sau khi phân tích entities).",
  telegram_caption_1024: "Chú thích ảnh Telegram dài tối đa 1024 ký tự (sau khi phân tích entities).",
  discord_content_2000: "Tin nhắn Discord tối đa 2000 ký tự (cách đếm chưa được tài liệu nêu [U]).",
  discord_no_mass_mention: "Adapter luôn gửi allowed_mentions.parse rỗng nên @everyone/@here/role/user không bao giờ ping.",
  facebook_length_unverified: "[U] Tài liệu Meta đã đọc không nêu giới hạn độ dài; mức 60000 của adapter là trần nội bộ, không phải khẳng định của nền tảng.",
  facebook_permissions_unverified: "[U] Đăng lên Page cần Page token và pages_manage_posts; chưa rõ có cần App Review/Advanced Access. Cấu hình hồ sơ không phải khả năng đăng bài.",
  platform_content_policies_unverified: "[U] Chính sách nội dung/cộng đồng và rate limit của Telegram, Discord, Meta CHƯA được đọc ở milestone này. Không bảo đảm tuân thủ.",
  sensitive_topic_no_emoji: "Chủ đề nhạy cảm (ví dụ tang lễ) không bao giờ dùng emoji, dù hồ sơ cấu hình thế nào.",
  facts_integrity_gate: "Hồ sơ không bao giờ thay đổi dữ kiện; các cổng kiểm tra FN11/FN12 vẫn là chuẩn.",
  image_gate: "Các cổng bằng chứng/nguồn gốc ảnh hiện có không bị hồ sơ ảnh hưởng.",
  security_rls_acl: "Auth, RLS và ACL HUB (CP04.1) áp dụng cho mọi thao tác đọc/ghi hồ sơ.",
  delivery_protections: "Dừng khẩn cấp, chống trùng, Human Approval đúng phiên bản và Auto Publish có thời hạn hoạt động độc lập, không bị ảnh hưởng.",
};

const PLATFORM_LABEL: Record<string, string> = { telegram: "Telegram", discord: "Discord", facebook: "Facebook Page" };
const GROUPS = ["telegram", "discord", "facebook", "internal"] as const;
const groupOf = (r: SystemRule) => (r.platform ?? "internal") as (typeof GROUPS)[number];
const groupTitle = (g: string) => (g === "internal" ? "Bảo vệ nội bộ & chính sách chung" : PLATFORM_LABEL[g]);

/** Compact summary + collapsed, grouped details (all rules stay in the DOM). */
export function SystemRulesPanel() {
  const unverified = SYSTEM_RULES.filter((r) => r.verification === "unverified").length;
  return (
    <details className="module-disclosure" data-testid="system-rules-panel">
      <summary data-testid="system-rules-summary">
        <Lock size={14} aria-hidden="true" />
        <span>Quy tắc hệ thống</span>
        <small>{SYSTEM_RULES.length} quy tắc khóa, luôn thắng quy tắc biên tập · {unverified} mục [U] chưa xác minh</small>
      </summary>
      <div className="module-disclosure-body">
        <p>Cố định trong mã, có phiên bản chính sách; không ai tắt được. Chưa bảo đảm tuân thủ toàn bộ chính sách của nền tảng.</p>
        <ul aria-label="Quy tắc hệ thống (khóa)" data-testid="system-rules" className="module-rule-groups">
          {GROUPS.map((g) => {
            const rules = SYSTEM_RULES.filter((r) => groupOf(r) === g);
            if (!rules.length) return null;
            return (
              <li key={g}>
                <h3>{groupTitle(g)}</h3>
                <ul>
                  {rules.map((r) => (
                    <li key={r.id} data-testid={`system-rule-${r.id}`}>
                      <Lock size={12} aria-hidden="true" />
                      <span>
                        {r.verification === "unverified" ? <><Badge tone="amber">[U] Chưa xác minh</Badge>{" "}</> : null}
                        {SYSTEM_RULE_VI[r.id] ?? r.summary}
                        {r.source ? <> <a href={r.source} target="_blank" rel="noopener noreferrer" className="module-source">Nguồn chính thức<ExternalLink size={11} aria-hidden="true" /></a></> : null}
                      </span>
                    </li>
                  ))}
                </ul>
              </li>
            );
          })}
        </ul>
      </div>
    </details>
  );
}
