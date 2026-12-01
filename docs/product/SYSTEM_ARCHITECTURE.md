# ContentPilot AI 2.0 — Kiến trúc hệ thống (CP00)

**Chỉ là thiết kế đề xuất.** Không có file migration nào được tạo; mọi tên bảng/cột dưới đây là *đề xuất* (`proposed`). Đường dẫn/ký hiệu trích từ main `456d618`. Nhãn bằng chứng: xem `CP00_AUDIT_AND_DECISIONS.md` §1.

## 1. Hiện tại (đã xác minh [V])

```
GitHub Actions cron (0 */2 * * *)  ──POST──►  Vercel Function /api/cron/sports-news (maxDuration 180)
        │                                             │ readSportsNewsConfig(): 1 workspace, 1 project, 1 worker account, ENV tokens (≤12)
        │                                             ▼
        │                          runSportsNews (worker.ts)  ─► RSS(11 nguồn) ► dedup ► score ► OpenAI draft ► ảnh (sharp) ► post+version
        │                                             │
        │                  Auto: sendTemporarySportsPost (auto-delivery.ts) → Telegram duy nhất, version 1
        │                  Semi: publish_requests → publish_deliveries → claim_social_deliveries (≤6) → adapter.publish
        ▼
 Supabase Postgres (RLS; schema contentpilot_private + RPC SECURITY DEFINER; ảnh base64 trong bảng)
```
Ràng buộc then chốt: (a) config theo ENV cho **một** cặp workspace/project (`delivery-worker.ts: configSchema`); (b) `SPORTS_NEWS_SOCIAL_TOKENS` ≤12 và cần redeploy; (c) Auto Post hard-code `getPublisher("telegram")`; (d) thông lượng giao tối đa lý thuyết `DELIVERY_CLAIM_BATCH(6) × DELIVERY_MAX_ROUNDS(5) = 30` mỗi run; 12 run/ngày ⇒ trần ≈ 360 giao/ngày cho đường cron (chưa tính dispatch sau approval ≤40 s) — **thấp hơn rất nhiều** so với 1 800/ngày của kịch bản 20×90; (e) 1 delivery ↔ 1 publish_request (`publish_deliveries_one_per_request`).

## 2. Mục tiêu (đề xuất)

```
RSS ──► Canonical Story (facts, dedup, score) ──► Selection Snapshot (kênh đủ điều kiện tại thời điểm chọn)
                                     │                         │
                         Shared Image Asset (1/story)          ▼
                                     └────────►  Variant Batches (theo nền tảng, theo profile revision)
                                                          │ QC từng variant
                                                          ▼
                                   Delivery (story × channel)  ──►  Job queue (lease, rate-limit, DLQ)
                                                          │                       │
                                          Semi: approval(variant version + destination)     Delivery worker(s) ► Adapter ► nền tảng
```
Tách bền vững **generation** và **delivery**: sinh nội dung ghi vào DB rồi kết thúc; delivery đọc từ DB, không gọi LLM/RSS.

## 3. Mô hình dữ liệu đề xuất

Tất cả bảng mới: `workspace_id` (HUB) + RLS bật + revoke `anon`; bảng vận hành đặt ở `contentpilot_private` và truy cập qua RPC `SECURITY DEFINER` như mô hình hiện hữu; bảng dành cho UI có policy select cho thành viên.

| Thực thể (proposed) | Khoá/unique chính | Ghi chú |
|---|---|---|
| `hubs` (registry) | `(workspace_id, id)`; `slug` unique/workspace | CP03; `status active|archived`, `inert` mặc định. Map 1-1 `content_projects` hiện có (giữ `project_id`) để tương thích. |
| `platform_accounts / channels` | `(workspace_id, id)`; unique `(workspace_id, platform, external_target)` | CP04; `enabled=false` mặc định; trường `health_status`, `last_health_at`. Tương thích `publishing_destinations` (có thể là view/bảng kế thừa; `target_ref` giữ regex hiện có). |
| `channel_groups`, `channel_group_members` | `(group_id, channel_id)` pk | nhóm theo nền tảng/thương hiệu; bulk. |
| `channel_credentials` | `channel_id` pk, `key_version` | **Không** trả ra client; mã hoá (envelope hoặc Supabase Vault — chọn ở CP04); chỉ worker role đọc qua RPC; có `rotated_at`, `revoked_at`. |
| `content_profiles` + `content_profile_revisions` | revision bất biến `(profile_id, revision)`; scope `hub|platform|brand|channel` | CP05; cờ `mandatory` cho rule compliance. |
| `canonical_stories` | unique `(project_id, dedup_key)` — tái dùng `event_key/cluster_key`, `headline_key` | gom `sports_news_items` + `facts jsonb` (có `fact_id`, `verified bool`). |
| `story_selections` | pk `selection_id`; unique `(story_id, run_id)` | **snapshot** danh sách `channel_id` đủ điều kiện + `profile_revision_id` + `mode` tại thời điểm chọn. |
| `shared_image_assets` | unique `(story_id)` cho asset gốc; `sha256`, `source_kind`, `source_url`, `policy_version` | nối với `sports_image_evidence` hiện có; `asset_derivatives (asset_id, spec)` unique. |
| `content_variants` | unique `(story_id, channel_id, variant_no)`; chỉ một `active` | `profile_revision_id`, `fact_ids[]`, `qc_status`, `token_in/out`, hash khung câu. |
| `variant_qc_results` | `(variant_id, check)` | mã lý do an toàn; vị trí lưu kết quả QC. |
| `deliveries` | unique `(variant_id, channel_id)`; `idempotency_key` unique | trạng thái §7; thay/kế thừa `publish_deliveries` (CP07 quyết định mở rộng vs bảng mới). |
| `delivery_jobs` | pk `id`; `lease_owner`, `lease_expires_at`, `available_at`, `attempt`, `status` | hàng đợi bền vững. |
| `delivery_attempts` | `(delivery_id, attempt)` | mỗi lần gọi ngoài: bắt đầu/kết thúc/outcome, không nội dung nhạy cảm. |
| `rate_limit_buckets` | `(scope, scope_id, window_start)` | theo nền tảng/bot/kênh. |
| `quota_counters` | `(hub_id, day_dubai, kind)` | `kind ∈ source, variant, delivery`. |
| `emergency_stops` | `(scope, scope_id)` | `scope ∈ hub|group|channel`. |
| `ai_usage_ledger` | `(run_id, step)` | token thật; thiếu = null (unknown). |

**Khoá & tính duy nhất cốt lõi:** 1 story ↔ ≤1 asset gốc; 1 `(story, channel)` ↔ ≤1 variant active ↔ ≤1 delivery; idempotency key = hash(`story_id`,`channel_id`,`variant_revision`) ổn định qua retry.

## 4. Ranh giới transaction

| Bước | Transaction | Ghi chú |
|---|---|---|
| T1 Ingest+select | 1 tx: upsert canonical story, ghi `story_selections` (snapshot), tăng `quota_counters.source` có điều kiện (`update … where used < cap returning`) | Một cửa như `begin_sports_scan()` hiện có. |
| T2 Generate batch | Ngoài tx cho LLM; mỗi variant ghi 1 tx (variant + QC) | Reserve token budget trước (§9). Lỗi → variant `failed`, không ảnh hưởng variant khác. |
| T3 Enqueue | 1 tx: variant `qc_passed` → tạo `deliveries` + `delivery_jobs`, tăng `quota.variant`; Semi: tạo approval request gắn `(variant, version, destination)` | Unique `(variant_id, channel_id)` làm `ON CONFLICT DO NOTHING`. |
| T4 Claim | 1 tx: `FOR UPDATE SKIP LOCKED` + đặt lease + tăng `quota.delivery` có điều kiện + kiểm tra stop/mode/channel enabled | Tái dùng mẫu `claim_social_deliveries`. |
| T5 Finish | 1 tx: ghi attempt + trạng thái + external id (public id) | Nếu ghi thất bại sau khi nền tảng đã nhận → trạng thái `outcome_unknown` (§7). |

Gọi mạng **không bao giờ** nằm trong transaction giữ khoá hàng.

## 5. Snapshot chọn vs an toàn tại runtime
Snapshot cố định *tập ứng viên* và *profile revision* để kết quả tái lập được; nhưng **không** là giấy phép gửi. Ngay trước cuộc gọi ngoài, worker kiểm lại (cùng tx với claim và một lần nữa ngay trước `fetch`, theo mẫu `auto-delivery.ts` "Final checkpoint"): mode ≠ Off, `emergency_stops` không khớp HUB/nhóm/kênh, `channels.enabled`, credential chưa revoke, `quota` còn, ảnh evidence còn hợp lệ, story chưa stale (`sportsArticleIsCurrent`). Bất kỳ điều kiện fail → delivery `skipped` với mã lý do (tách khỏi `failed`, theo quy ước FN hiện hữu).

## 6. Chiến lược migration (chỉ đề xuất)
1. **Expand:** thêm bảng mới (additive), không đụng bảng cũ; kênh cũ (`publishing_destinations`, ENV) được ánh xạ sang `channels` bằng bước backfill idempotent do Owner chạy riêng.
2. **Dual-run:** luồng FN12 một đích tiếp tục; luồng mới chạy sau flag theo HUB (mặc định tắt); đối chiếu kết quả (shadow, dry-run, không gửi).
3. **Cut-over theo HUB** khi Owner chấp nhận; luồng cũ giữ làm fallback.
4. **Contract:** chỉ khi ổn định nhiều chu kỳ; tránh `drop` ngoài milestone riêng.
5. Mọi migration: timestamp mới, không sửa migration cũ, test `tests/db/*` (RLS + concurrency), chạy trên DB tạm; **không migration Production** nếu chưa có phê duyệt Owner.
6. Chú ý: `claim_social_deliveries` đã bị `create or replace` ở 5 migration; bản đúng là bản mới nhất — kế thừa hành vi đó (image gate, mode, `attempt_count<4`) rồi mới mở rộng.

## 7. Retry, kết quả không xác định, idempotency
Máy trạng thái delivery (đề xuất): `queued → leased → sending → succeeded | failed_retryable | failed_final | skipped | outcome_unknown | dlq`.
- Lỗi rõ ràng chưa gửi (401/403/4xx nội dung, 429): phân loại theo `PublisherErrorCode` hiện có; 429 → backoff theo `Retry-After`/bucket.
- Timeout/5xx/mất kết nối sau khi request đã rời đi (hiện `delivery_unconfirmed`): → **`outcome_unknown`**, không resend tự động. Reconcile: truy vấn nền tảng (nếu API cho phép: Telegram/Discord/Facebook — khả năng tra cứu phải xác minh [U]) hoặc đánh dấu "cần người xem"; chỉ resend khi bằng chứng chắc chắn *chưa* gửi hoặc Owner xác nhận.
- Discord đã có `nonce`+`enforce_nonce` (`social.ts`); Telegram/Facebook không có idempotency phía nền tảng → dựa vào "no blind retry" + external-id.
- Backoff: mũ + jitter, trần số lần, sau đó DLQ có lý do.
- Lease: hết hạn → chuyển `outcome_unknown` nếu đã `sending`, ngược lại `queued`.

## 8. Quota & stop dưới đồng thời
Ba quota độc lập: **source** (số story chấp nhận/ngày), **variant** (số variant sinh/ngày), **delivery** (số lần gửi/ngày). Tăng bằng `UPDATE … SET used = used + 1 WHERE used < cap RETURNING` trong tx claim (không đọc-rồi-ghi). Ngày = Asia/Dubai (`publication-day.ts`). Stop: ghi `emergency_stops` + chuyển mode Off (giữ nghĩa FN12 "Emergency Stop = Off"); worker đọc ngay trước `fetch`; job đã `leased` nhưng chưa `sending` bị huỷ; job đang `sending` hoàn tất rồi dừng — ghi nhận cửa sổ race tối đa = thời gian một cuộc gọi (≤15 s timeout hiện tại).

## 9. Ngân sách token & kích thước batch
- Công thức: `batch_tokens = shared_prompt(facts+profiles) + Σ variants (out_i)`; chọn kích thước batch theo nền tảng sao cho `shared_prompt + n·avg_out ≤ budget_ctx` và ≤ giới hạn ký tự nền tảng (Telegram caption 1024 khi có ảnh/4096; Discord 2000 — các giá trị hiện có trong `social.ts` [V]).
- Giữ chỗ (reserve) ngân sách trước khi gọi LLM: `ai_usage_ledger` ghi dự kiến, hoàn trả khi không dùng; vượt ngân sách/ngày → ngừng sinh (skip có lý do), không âm thầm giảm chất lượng.
- Con số token/giá **chưa có số đo** — phải đo ở CP06/CP10 [U]. Xem `SCALING_STRATEGY.md`.

## 10. Bảo mật, cô lập HUB, secrets
- Mọi bảng có `workspace_id`; RLS member-select, ghi qua RPC kiểm tra vai trò Owner/Admin (mẫu `set_sports_automation_mode`). Test chéo HUB bắt buộc ở `tests/db`.
- Credential: mã hoá, chỉ giải mã trong worker; không trong log (`PublisherSecret`), không trong prompt, không trả browser; xoay/thu hồi; mỗi kênh một credential tối thiểu quyền (Telegram bot chỉ trong kênh cần; Facebook Page token đúng Page; Discord bot chỉ kênh được mời).
- Worker dùng tài khoản máy giới hạn, **không service-role**; nếu cần nâng quyền → RPC `SECURITY DEFINER` hẹp, có tài liệu.
- Health-check: chỉ endpoint đọc, không gửi.
- Nhập liệu zod; lỗi chung chung; `safeRedirectPath` giữ nguyên.

## 11. Tương thích bằng chứng ảnh
Giữ `sports_image_evidence (post_id, post_version)` & `rss_image_ok()`. Mô hình mới: variant tham chiếu `asset_id`; khi delivery, kiểm `asset.sha256` khớp evidence của canonical post; derivative resize (spec nền tảng) ghi `parent_sha256` + spec, không tạo evidence mới nếu ảnh gốc đã được attest. Chặn dùng chéo story: `asset.story_id = variant.story_id` ràng buộc FK composite. Lưu trữ: ảnh base64 trong Postgres tăng DB (≤2 MB/asset) → xem §12/`SCALING_STRATEGY.md`; đánh giá chuyển sang object storage là quyết định mở, **không** làm ở CP00.

## 12. Hosting & runtime (đánh giá, không cam kết dịch vụ trả phí)
Vercel = UI + control plane (cron nhẹ, Server Actions). Supabase = dữ liệu. Worker delivery/generation: phương án A: tiếp tục Vercel Function + GitHub cron (trần 180 s, 30 giao/run — không đủ cho kịch bản ≥90 kênh [V suy ra]); B: worker chạy dài (container/VM/runner theo lịch) gọi cùng RPC claim; C: Supabase Edge/queue. Quyết định theo benchmark CP07/CP10; không bản sao pipeline theo kênh. Ràng buộc storage Vercel (issue #59, `VERCEL_PREVIEW_BUILD_POLICY.md`) → giữ ranh giới import (`import-boundary.test.ts`) khi thêm worker.

## 13. Phụ thuộc, rollout, rollback
Xem `PRODUCT_ROADMAP.md`. Rollback tổng: flag HUB → luồng FN12; mode Off dừng mọi gửi.

## 14. Kế hoạch kiểm thử theo kiến trúc
Xem `QUALITY_STANDARDS.md` (publisher mock/dry-run; test song song claim; chaos ambiguous outcome).

## 15. Quyết định mở & rủi ro
Lưu credential (Vault vs envelope) · runtime worker (A/B/C) · mở rộng `publish_deliveries` vs bảng mới · object storage cho ảnh · Meta approval/API (Pages) · hạn mức/chính sách từng nền tảng [U] · quyền sử dụng ảnh · quota storage/backup/PITR · hiệu năng RLS ở quy mô lớn · chi phí token thật.
