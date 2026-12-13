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
Ràng buộc then chốt: (a) config theo ENV cho **một** cặp workspace/project (`delivery-worker.ts: configSchema`); (b) `SPORTS_NEWS_SOCIAL_TOKENS` ≤12 và cần redeploy; (c) Auto Post hard-code `getPublisher("telegram")`; (d) `DELIVERY_CLAIM_BATCH(6) × DELIVERY_MAX_ROUNDS(5) = 30` là cận theo vòng lặp của `runSportsDelivery` **chỉ cho đường giao Semi/approved**; tick quét đến hạn gọi `sendApproved` **một lần** (`worker.ts`), Auto trực tiếp dùng đường riêng `claim_sports_auto_publish` (giới hạn bởi `posts_per_scan`/quota ngày), dispatch sau approval là đường riêng ≤40 s. 360/ngày = 12 tick × 30 chỉ là **cận lý thuyết lạc quan** cho giao Semi/approved nếu cả 12 tick đều chạy đủ 5 vòng — **không** phải số đo, không phải năng lực Auto, và không dùng để suy ra "thiếu hụt k lần" (chưa có benchmark); (e) 1 delivery ↔ 1 publish_request (`publish_deliveries_one_per_request`).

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

**Phân biệt:** `workspace` = tenant/ranh giới Auth+RLS hiện hữu; **HUB** = đơn vị nội dung/vận hành *bên trong* tenant (hiện ánh xạ 1-1 `content_projects`, giữ `project_id`). RLS theo workspace **không** tự cô lập các HUB cùng workspace. Do đó mọi bản ghi thuộc HUB phải có `workspace_id` **và** `hub_id` tường minh, FK/unique **composite** có phạm vi `(workspace_id, hub_id, …)` (ví dụ `channels` unique `(workspace_id, hub_id, id)`, mọi bảng con tham chiếu bằng khoá composite này để không thể trỏ chéo HUB/workspace), chính sách RLS/RPC kiểm tra **cả membership workspace lẫn quyền với HUB**, và `channel_group_members`/`profile` chỉ hợp lệ khi kênh, nhóm, profile cùng `(workspace_id, hub_id)` (kiểm bằng FK composite + test `tests/db` chéo HUB).

Tất cả bảng mới: `workspace_id` + `hub_id` + RLS bật + revoke `anon`; bảng vận hành đặt ở `contentpilot_private` và truy cập qua RPC `SECURITY DEFINER` như mô hình hiện hữu; bảng dành cho UI có policy select cho thành viên.

| Thực thể (proposed) | Khoá/unique chính | Ghi chú |
|---|---|---|
| `hubs` (registry) | `(workspace_id, id)`; `slug` unique/workspace | CP03; `status active|archived`, `inert` mặc định. Map 1-1 `content_projects` hiện có (giữ `project_id`) để tương thích. |
| `platform_accounts / channels` | `(workspace_id, id)`; unique `(workspace_id, platform, external_target)` | CP04; `enabled=false` mặc định; trường `health_status`, `last_health_at`. Tương thích `publishing_destinations` (có thể là view/bảng kế thừa; `target_ref` giữ regex hiện có). |
| `channel_groups`, `channel_group_members` | `(group_id, channel_id)` pk | nhóm theo nền tảng/thương hiệu; bulk. |
| `channel_credentials` | `channel_id` pk, `key_version` | **Không** trả ra client; mã hoá (envelope hoặc Supabase Vault — chọn ở CP04); chỉ worker role đọc qua RPC; có `rotated_at`, `revoked_at`. |
| `content_profiles` + `content_profile_revisions` | revision bất biến `(profile_id, revision)`; scope `hub|platform|brand|channel` | CP05 (đã triển khai trong PR #105): cờ `mandatory`/`enabled` cho rule **editorial** do Owner điều khiển; system rule nằm trong code (`policy_version`+hash), cộng `content_profile_snapshots` tham chiếu mọi revision tổ tiên. |
| `canonical_stories` | unique `(project_id, dedup_key)` — tái dùng `event_key/cluster_key`, `headline_key` | gom `sports_news_items` + `facts jsonb` (có `fact_id`, `verified bool`). |
| `story_selections` + `selection_channels` | pk `selection_id`; unique `(story_id, run_id)`; `selection_channels` unique `(selection_id, channel_id)` | **snapshot** danh sách `channel_id` đủ điều kiện + **`profile_revision_id` bất biến cho từng kênh** + `mode` tại thời điểm chọn; một kênh chỉ xuất hiện một lần/selection. |
| `generation_jobs` | unique `(selection_id, channel_id)` hoặc `(selection_id, platform_batch_key)`; lease, `attempt`, `status` | **job sinh nội dung bền vững** (song song với `delivery_jobs`): worker sinh claim bằng lease, ghi variant rồi kết thúc; chết giữa chừng → hết lease → job được nhận lại an toàn (idempotent theo khoá unique, không sinh trùng variant); regenerate có `attempt` giới hạn. |
| `shared_image_assets` | unique `(story_id)` cho asset gốc; `sha256`, `source_kind` ∈ {rss, article}, `source_url`, `policy_version` | nối với `sports_image_evidence` hiện có; `asset_derivatives (asset_id, spec)` unique. |
| `content_variants` | unique `(story_id, channel_id, variant_no)`; chỉ một `active` | `profile_revision_id`, `fact_ids[]`, `qc_status`, `token_in/out`, hash khung câu. **Variant active ≠ snapshot đã duyệt**: bản duyệt/gửi tham chiếu một revision **bất biến** (`variant_id` + `variant_no` + hash nội dung + destination); sửa/regenerate tạo `variant_no` mới, không sửa bản đã duyệt. |
| `variant_qc_results` | `(variant_id, check)` | mã lý do an toàn; vị trí lưu kết quả QC. |
| `deliveries` | **định danh logic** unique `(workspace_id, hub_id, story_id, channel_id)` (ổn định xuyên mọi variant revision); mỗi lần gửi cụ thể tham chiếu `variant_id`; `idempotency_key` unique | trạng thái §7; thay/kế thừa `publish_deliveries` (CP07 quyết định). Variant revision mới **không** tạo delivery thứ hai thành công cho cùng `(story, channel)`; chỉ **repost được uỷ quyền riêng** (hành động Owner/Admin tường minh, có audit, tạo `repost_of`) mới cho phép. Guard: partial unique index trên delivery `succeeded|outcome_unknown` cho định danh logic. |
| `delivery_jobs` | pk `id`; `lease_owner`, `lease_expires_at`, `available_at`, `attempt`, `status` | hàng đợi bền vững. |
| `delivery_attempts` | `(delivery_id, attempt)` | mỗi lần gọi ngoài: bắt đầu/kết thúc/outcome, không nội dung nhạy cảm; là **đơn vị** tiêu hao quota delivery và định danh ledger. |
| `rate_limit_buckets` | `(scope, scope_id, window_start)` | theo nền tảng/bot/kênh. |
| `quota_counters` | `(hub_id, day_dubai, kind)` | `kind ∈ source, variant, delivery_attempt` + chỉ số thành công tách riêng (`delivery_succeeded`); ngữ nghĩa ở §8. |
| `emergency_stops` | `(scope, scope_id)` | `scope ∈ hub|group|channel`. |
| `ai_usage_ledger` | **định danh theo lần gọi**: `(run_id, step, attempt_id)` (mỗi lần gọi LLM/regenerate là một dòng, không chỉ run/step) | `reserved_tokens`, `actual_tokens` (null = unknown), `status reserved|consumed|released`. |

**Khoá & tính duy nhất cốt lõi:** 1 story ↔ ≤1 asset gốc; 1 `(hub, story, channel)` ↔ ≤1 variant active ↔ ≤1 delivery logic thành công; idempotency key của **một lần gửi** = hash(`hub_id`,`story_id`,`channel_id`,`delivery_seq`) ổn định qua retry của cùng lần gửi (không phụ thuộc `variant_revision`, để regenerate không tạo khoá mới cho cùng đích).

## 4. Ranh giới transaction

| Bước | Transaction | Ghi chú |
|---|---|---|
| T1 Ingest+select | 1 tx: upsert canonical story, ghi `story_selections` (snapshot), tăng `quota_counters.source` có điều kiện (`update … where used < cap returning`) | Một cửa như `begin_sports_scan()` hiện có. |
| T2 Generate batch | Claim `generation_jobs` (lease) → **1 tx đặt chỗ ngân sách nguyên tử** (`ai_usage_ledger` `reserved` + cập nhật tổng ngày có điều kiện `where used + reserve <= cap`) **trước** lời gọi LLM; LLM ngoài tx; mỗi variant ghi 1 tx (variant + QC) và chuyển ledger `consumed` (hoặc `released`) | Lỗi → variant `failed`, không ảnh hưởng variant khác; job chết → hết lease → reconcile ledger `reserved` quá hạn thành `released`/`unknown`. |
| T3 Enqueue | 1 tx: variant `qc_passed` → tạo/nhận `deliveries` (định danh logic) + `delivery_jobs`; Semi: tạo approval request gắn `(variant, variant_no, destination)` | `ON CONFLICT DO NOTHING` trên định danh logic `(hub, story, channel)`. |
| T4 Claim | 1 tx: `FOR UPDATE SKIP LOCKED` + kiểm tra stop/mode/channel enabled/credential + **đặt chỗ quota delivery_attempt nguyên tử** + đặt lease/`permit` | Tái dùng mẫu `claim_social_deliveries`. |
| T5 Finish | 1 tx: ghi attempt + trạng thái + external id (public id) + chuyển quota từ *reserved* sang *consumed*/*released* | Nếu ghi thất bại sau khi nền tảng đã nhận → `outcome_unknown` (§7). |

Gọi mạng **không bao giờ** nằm trong transaction giữ khoá hàng.

## 5. Snapshot chọn vs an toàn tại runtime
Snapshot cố định *tập ứng viên* và *profile revision* để kết quả tái lập được; nhưng **không** là giấy phép gửi. Ngay trước cuộc gọi ngoài, worker kiểm lại (cùng tx với claim và một lần nữa ngay trước `fetch`, theo mẫu `auto-delivery.ts` "Final checkpoint"): mode ≠ Off, `emergency_stops` không khớp HUB/nhóm/kênh, `channels.enabled`, credential chưa revoke, `quota` còn, ảnh evidence còn hợp lệ, story chưa stale (`sportsArticleIsCurrent`). Bất kỳ điều kiện fail → delivery `skipped` với mã lý do (tách khỏi `failed`, theo quy ước FN hiện hữu). **Chuyển Auto→Semi:** snapshot được gắn `mode` lúc chọn nhưng quyền gửi lấy từ mode *hiện hành* tại claim; variant chưa có phê duyệt đúng `(variant_no, destination)` mà mode hiện hành là Semi thì bị `skipped`/chuyển sang hàng chờ duyệt, **không** được gửi theo snapshot Auto cũ.

## 6. Chiến lược migration (chỉ đề xuất)
1. **Expand:** thêm bảng mới (additive), không đụng bảng cũ; kênh cũ (`publishing_destinations`, ENV) được ánh xạ sang `channels` bằng bước backfill idempotent do Owner chạy riêng.
2. **Dual-run:** luồng FN12 một đích tiếp tục; luồng mới chạy sau flag theo HUB (mặc định tắt); đối chiếu kết quả (shadow, dry-run, không gửi).
3. **Cut-over theo HUB** khi Owner chấp nhận; luồng cũ giữ làm fallback.
4. **Contract:** chỉ khi ổn định nhiều chu kỳ; tránh `drop` ngoài milestone riêng.
5. Mọi migration: timestamp mới, không sửa migration cũ, test `tests/db/*` (RLS + concurrency), chạy trên DB tạm; **không migration Production** nếu chưa có phê duyệt Owner.
6. Ánh xạ HUB↔`content_projects` giữ nguyên `project_id`; kênh cũ backfill vào `channels` cùng `hub_id`.
7. Chú ý: `claim_social_deliveries` đã bị `create or replace` ở 5 migration; bản đúng là bản mới nhất — kế thừa hành vi đó (image gate, mode, `attempt_count<4`) rồi mới mở rộng.

## 7. Retry, kết quả không xác định, idempotency
Máy trạng thái delivery (đề xuất): `queued → leased → sending → succeeded | failed_retryable | failed_final | skipped | outcome_unknown | dlq`.
- Lỗi rõ ràng chưa gửi (401/403/4xx nội dung, 429): phân loại theo `PublisherErrorCode` hiện có; 429 → backoff theo `Retry-After`/bucket.
- Hiện hữu (đã kiểm, xem audit §2.2): kết quả không xác định được adapter báo `delivery_unconfirmed` và `finish_social_delivery` để `next_attempt_at = NULL` → claim không nhận lại (ngầm định, không có trạng thái riêng, không đối soát); chỉ `rate_limited` (429) được lên lịch retry. Mục tiêu CP07: timeout/5xx/mất kết nối sau khi request đã rời đi → **`outcome_unknown`** tường minh, không resend tự động. Reconcile: truy vấn nền tảng (nếu API cho phép: Telegram/Discord/Facebook — khả năng tra cứu phải xác minh [U]) hoặc đánh dấu "cần người xem"; chỉ resend khi bằng chứng chắc chắn *chưa* gửi hoặc Owner xác nhận.
- Discord đã có `nonce`+`enforce_nonce` (`social.ts`); Telegram/Facebook không có idempotency phía nền tảng → dựa vào "no blind retry" + external-id.
- Backoff: mũ + jitter, trần số lần, sau đó DLQ có lý do.
- Lease: hết hạn → chuyển `outcome_unknown` nếu đã `sending`, ngược lại `queued`.

## 8. Quota & stop dưới đồng thời
**Hiện tại [V]:** quota Auto đếm hàng `sports_auto_publish_deliveries` tạo lúc claim (đặt chỗ/lần thử, kể cả thất bại), không phải story chấp nhận hay gửi thành công (audit §2.3).

**Mục tiêu (đề xuất)** — ba quota độc lập, mỗi quota có vòng đời *reserve → consume | release*, đặt chỗ **nguyên tử trước khi làm việc** bằng `UPDATE … SET reserved = reserved + 1 WHERE reserved + used < cap RETURNING` (không đọc-rồi-ghi):
| Quota | Đơn vị | Reserve | Consume | Release |
|---|---|---|---|---|
| source | story *duy nhất* được chấp nhận/ngày | T1 khi chọn story (khoá dedup chống đếm đôi) | story được ghi vào `story_selections` | selection bị huỷ trước khi sinh |
| variant | variant được sinh (mỗi lần regenerate là đơn vị riêng) | trước lời gọi LLM (cùng ledger token) | variant ghi thành công | LLM lỗi/không dùng |
| delivery_attempt | **mỗi lần gọi gửi**, kể cả retry | trong tx claim | attempt có kết quả xác định (đã gửi hoặc bị từ chối) | huỷ trước khi gọi ngoài (stop/skip) |
Chỉ số **thành công** (`delivery_succeeded`, số story thành công) được đếm riêng và không dùng làm cap. Retry cùng một delivery tiêu hao thêm `delivery_attempt` nhưng **không** tiêu hao thêm `source`/`variant`; khoá idempotency ngăn đếm đôi. **Cuộc gọi mơ hồ** (`outcome_unknown`): giữ quota ở trạng thái *consumed* (bảo thủ, coi như đã gửi) cho tới khi đối soát xác định → có thể điều chỉnh (không tự release). Ngày = Asia/Dubai (`publication-day.ts`).

**Stop dưới đồng thời (ranh giới thử được, không tuyên bố tuyệt đối).** Có read-before-fetch TOCTOU: worker đọc trạng thái stop rồi gọi `fetch` — giữa hai thời điểm stop có thể được bật, và request đã rời đi thì không thể thu hồi; do đó **không** hứa "0 lời gọi ngoài sau thời điểm stop theo đồng hồ", cũng không coi race được chặn chỉ bởi timeout HTTP (15 s). Hợp đồng kiểm thử: (1) **sau khi worker quan sát stop (hoặc claim bị từ chối) không có lần gửi mới nào bắt đầu**; (2) claim là nguyên tử và kiểm tra stop/mode/enabled/credential trong cùng tx cấp `permit` có hạn ngắn; permit được kiểm lại ngay trước `fetch`; (3) job `leased` chưa `sending` bị huỷ/thu hồi permit khi stop; (4) cuộc gọi đã rời đi trước stop là *residual race*: kết quả được ghi nhận như bình thường hoặc `outcome_unknown` rồi đối soát; (5) phạm vi stop theo `emergency_stops(scope, scope_id)`: stop **nhóm/kênh chỉ chặn đúng nhóm/kênh**, không chuyển cả HUB sang Off; stop **HUB** giữ nghĩa FN12 "Emergency Stop = Off". Mock publisher đếm lời gọi với đồng hồ giả để dựng các thứ tự xen kẽ.

## 9. Ngân sách token & kích thước batch
- Công thức: `batch_tokens = shared_prompt(facts+profiles) + Σ variants (out_i)`; chọn kích thước batch theo nền tảng sao cho `shared_prompt + n·avg_out ≤ budget_ctx` và ≤ giới hạn ký tự nền tảng (Telegram caption 1024 khi có ảnh/4096; Discord 2000 — các giá trị hiện có trong `social.ts` [V]).
- Giữ chỗ (reserve) ngân sách trước khi gọi LLM: `ai_usage_ledger` ghi dự kiến, hoàn trả khi không dùng; vượt ngân sách/ngày → ngừng sinh (skip có lý do), không âm thầm giảm chất lượng.
- Con số token/giá **chưa có số đo** — phải đo ở CP06/CP10 [U]. Xem `SCALING_STRATEGY.md`.

## 10. Bảo mật, cô lập HUB, secrets
- Mọi bảng HUB có `workspace_id` + `hub_id` (§3); RLS member-select kèm kiểm quyền HUB, ghi qua RPC kiểm tra vai trò Owner/Admin (mẫu `set_sports_automation_mode`). Test chéo HUB *và* chéo workspace bắt buộc ở `tests/db` (workspace RLS đơn thuần không đủ để cô lập HUB).
- Credential: mã hoá, chỉ giải mã trong worker; không trong log (`PublisherSecret`), không trong prompt, không trả browser; xoay/thu hồi; mỗi kênh một credential tối thiểu quyền (Telegram bot chỉ trong kênh cần; Facebook Page token đúng Page; Discord bot chỉ kênh được mời).
- Worker dùng tài khoản máy giới hạn, **không service-role**; nếu cần nâng quyền → RPC `SECURITY DEFINER` hẹp, có tài liệu.
- Health-check: chỉ endpoint đọc, không gửi.
- Nhập liệu zod; lỗi chung chung; `safeRedirectPath` giữ nguyên.

## 11. Tương thích bằng chứng ảnh
Giữ `sports_image_evidence (post_id, post_version)` & `rss_image_ok()`. Mô hình mới: variant tham chiếu `asset_id`; khi delivery, kiểm `asset.sha256` khớp evidence của canonical post; derivative resize (spec nền tảng) ghi `parent_sha256` + spec, và **hash/kích thước/spec của chính byte được gửi** (`derivative_sha256`, `bytes`, `width×height`, `mime`) — chỉ evidence của ảnh gốc là **không đủ** vì byte thật khác ảnh đã attest; gate trước gửi so khớp `derivative_sha256` với bản ghi derivative do pipeline sinh từ đúng `parent_sha256` đã có evidence hợp lệ (sinh bằng phép resize xác định, không qua AI). Không làm yếu IPL: `rss_image_ok`/evidence hiện hữu giữ nguyên; derivative chỉ *thêm* một lớp kiểm. Chặn dùng chéo story: `asset.story_id = variant.story_id` ràng buộc FK composite. Lưu trữ: ảnh base64 trong Postgres tăng DB (≤2 MB/asset) → xem §12/`SCALING_STRATEGY.md`; đánh giá chuyển sang object storage là quyết định mở, **không** làm ở CP00.

## 12. Hosting & runtime (đánh giá, không cam kết dịch vụ trả phí)
Vercel = UI + control plane (cron nhẹ, Server Actions). Supabase = dữ liệu. Worker delivery/generation: phương án A: tiếp tục Vercel Function + GitHub cron (trần 180 s; cận lý thuyết đường Semi/approved 30 giao/lần `runSportsDelivery` — chưa đo; khả năng đáp ứng kịch bản ≥90 kênh phải được **đo** ở CP07/CP10, không kết luận từ hằng số); B: worker chạy dài (container/VM/runner theo lịch) gọi cùng RPC claim; C: Supabase Edge/queue. Quyết định theo benchmark CP07/CP10; không bản sao pipeline theo kênh. Ràng buộc storage Vercel (issue #59, `VERCEL_PREVIEW_BUILD_POLICY.md`) → giữ ranh giới import (`import-boundary.test.ts`) khi thêm worker.

## 13. Phụ thuộc, rollout, rollback
Xem `PRODUCT_ROADMAP.md`. Rollback tổng: flag HUB → luồng FN12; mode Off dừng mọi gửi.

## 14. Kế hoạch kiểm thử theo kiến trúc
Xem `QUALITY_STANDARDS.md` (publisher mock/dry-run; test song song claim; chaos ambiguous outcome).

## 15. Quyết định mở & rủi ro
Lưu credential (Vault vs envelope) · runtime worker (A/B/C) · mở rộng `publish_deliveries` vs bảng mới · object storage cho ảnh · Meta approval/API (Pages) · hạn mức/chính sách từng nền tảng [U] · quyền sử dụng ảnh · quota storage/backup/PITR · hiệu năng RLS ở quy mô lớn · chi phí token thật.

## 16. Owner clarification — pipeline dùng chung cho Auto/Semi
Mode không thay đổi cardinality: một accepted story × N selected eligible channels tạo N logical variants cho cả hai mode. T2 generation và QC dùng chung. T3 Auto enqueue QC-pass; Semi lưu N approval candidates (mỗi revision + destination riêng, bất biến), chỉ enqueue khi được duyệt đúng snapshot và qua gate hiện hành. Bulk approval là tập request/version/destination được người dùng xác nhận rõ, kết quả riêng từng item; reject/partial approval không làm thay đổi các item khác; edit/regenerate làm mất hiệu lực duyệt cũ đối với bản sửa. T4 kiểm mode hiện hành, stop, channel, quota, QC và image evidence; không dùng snapshot Auto để bỏ qua duyệt khi chuyển Semi. Không có đường gửi Semi một kênh riêng trong kiến trúc mục tiêu. Quyết định chi tiết transaction trước CP08.
