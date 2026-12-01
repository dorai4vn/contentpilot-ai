# CP00 — Báo cáo kiểm toán & quyết định (docs only)

- Issue: #63 (Owner phê duyệt). Base: `main` @ `456d618fa21c7bf7670875ba03f3cac55134904b` (FN12 PR #58). Chỉ tài liệu: không code/config/workflow/migration.
- Không truy cập DB live, không gọi API trả phí, không gửi bài thật, không đọc secret. Mọi kết luận về runtime live đều là **Unknown** trừ khi có bằng chứng lịch sử ghi rõ.

## 1. Quy ước nhãn bằng chứng

| Nhãn | Nghĩa |
|---|---|
| **[V]** | Verified source: đọc trực tiếp trong mã/migration/test ở base commit, kèm đường dẫn. |
| **[H]** | Historical release evidence: do tài liệu/PR/Owner nêu (README, `docs/**`), chưa được kiểm lại trong phiên này. |
| **[A]** | Assumption: giả định thiết kế, phải kiểm chứng trước khi dựa vào. |
| **[U]** | Unknown live runtime: trạng thái Production/Vercel/Supabase/nền tảng ngoài, không thể xác nhận từ repo. |

## 2. Hiện trạng đã kiểm chứng (base 456d618)

### 2.1 Stack, route, auth
- [V] Next.js 16 + Supabase (`package.json`: `next 16.4.6`, `@supabase/ssr`, `openai`, `sharp 0.35.5`, `fast-xml-parser`); `engines.node = 24.x`, CI `node-version: 24` (`.github/workflows/ci.yml`). *Lưu ý:* hướng dẫn phiên làm việc nêu Node 22; repo thực tế yêu cầu Node 24 → ghi nhận như lệch môi trường, không đổi cấu hình.
- [V] Route chính: `/` (`src/app/page.tsx`, landing "Social Automation"), `/dashboard` (`src/app/dashboard/page.tsx`, danh sách workspace — bước chọn workspace mà CP01 sẽ bỏ qua cho workspace mặc định), `/w/[workspaceId]/{news,automation,approvals,studio,agent,settings,p/[projectId],posts/[postId]}`, API: `/api/cron/sports-news`, `/api/sports-news/image/[postId]`, `/api/agent`, `/api/health`.
- [V] Auth/RLS: `src/lib/auth/dal.ts` (`requireUser`), `src/proxy.ts`; RLS bật trên mọi bảng `public.*` (migrations `20261120000100_workspaces.sql`, `…120000_content_management.sql`, …); bảng vận hành tự động nằm ở schema `contentpilot_private` với `revoke all … from public, anon, authenticated, service_role` và chỉ truy cập qua RPC `SECURITY DEFINER` (vd. `20261128090000_sports_automation_modes.sql`).
- [V] Theme tokens trong `src/app/globals.css` (light `#f1f5f4/#152b27/#087f5b/#d6f5e5`, dark `#101820/#f1f5f9/#34d399/#193d34`), khớp Design System V1.0 trong `docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`.

### 2.2 Worker và ràng buộc "một đích" / ENV
- [V] Cron: `.github/workflows/sports-news.yml` chạy `0 */2 * * *`, `POST` tới `vars.SPORTS_NEWS_CRON_URL` (không có URL → job bị bỏ qua). Route `src/app/api/cron/sports-news/route.ts` (`maxDuration = 180`), xác thực `CRON_SECRET` bằng `timingSafeEqual`; `mode=deliver` → `runSportsDelivery`; còn lại → `runSportsNews`.
- [V] **Một workspace + một project cho mỗi deployment**: `readSportsNewsConfig()` (`src/lib/sports-news/delivery-worker.ts`) đọc `SPORTS_NEWS_WORKSPACE_ID`, `SPORTS_NEWS_PROJECT_ID`, một tài khoản worker (`SPORTS_NEWS_WORKER_EMAIL/PASSWORD`, vai trò Member), **một** `SPORTS_NEWS_TELEGRAM_DESTINATION_ID` tuỳ chọn.
- [V] **Token nằm trong ENV**: `SPORTS_NEWS_SOCIAL_TOKENS` là JSON `{destinationUuid: token}` với `.refine(len <= 12)`. → Thêm kênh = sửa ENV + redeploy; tối đa 12 token. Bot review Telegram dùng `SPORTS_NEWS_REVIEW_TELEGRAM_BOT_TOKEN`; hàm `resolveTokens` tái dùng token này cho đích Telegram cấu hình.
- [V] **Auto Post một đích**: `sendTemporarySportsPost` (`auto-delivery.ts`) hard-code `getPublisher("telegram")`, `postVersion: 1`, và `claim_sports_auto_publish(p_destination_id, p_post_id)` — một post → một đích Telegram; idempotency key `rss-auto:${lease.id}`.
- [V] **Delivery queue (Semi / approved)**: bảng `publish_deliveries` (`20261121120000_publishing_destinations.sql`): ràng buộc `publish_deliveries_one_per_request unique(request_id)`, `…_idempotency_key unique`, FK tới `content_publish_requests`, `publishing_destinations`, `content_posts`. RPC `claim_social_deliveries` (định nghĩa mới nhất ở `20261128220000_rss_image_evidence_binding.sql`) claim `limit 6 … for update skip locked`, `attempt_count < 4`, chỉ khi đích có mode `semi|auto`, và `rss_image_ok(post_id, version)`. Hằng số `DELIVERY_CLAIM_BATCH=6`, `DELIVERY_MAX_ROUNDS=5`, `DELIVERY_TIME_BUDGET_MS=100_000`, `DISPATCH_TIME_BUDGET_MS=40_000`. **Các đường giao tách biệt [V]:** (i) `runSportsDelivery` (`delivery-worker.ts`) lặp `sendApproved` ≤5 vòng × ≤6 = ≤30 *lượt claim đường Semi/approved* mỗi lần gọi (tick `mode=deliver`, hoặc tick quét chưa đến hạn — `worker.ts` dòng ~97); (ii) khi tick quét **đến hạn** (`begin_sports_scan().due`), `worker.ts` gọi `sendApproved` **một lần** (dòng ~135, ≤6), không lặp 5 vòng; (iii) Auto trực tiếp đi qua `sendTemporarySportsPost` → `claim_sports_auto_publish` (tối đa theo `posts_per_scan` và quota ngày, không qua `claim_social_deliveries`); (iv) dispatch sau approval (`dispatch.ts`) gọi `runSportsDelivery` với ngân sách 40 s. Cadence mặc định: cron GitHub `0 */2 * * *` (12 tick/ngày), Scan Interval mặc định 2 h (`begin_sports_scan` chọn tick `due`). Do đó 30 là *cận trên theo vòng lặp cho riêng đường giao Semi/approved*, không phải năng lực tổng hợp đã đo, và không phải năng lực Auto.
- [V] **Xử lý kết quả không xác định hiện hữu (đã đối chiếu lại, sửa kết luận R0)**: định nghĩa mới nhất của `claim_social_deliveries` (`20261128220000_rss_image_evidence_binding.sql`, dòng 121–124) chuyển dòng `sending` quá 5 phút sang `status='failed'`, `last_error_code='delivery_unconfirmed'` và **`next_attempt_at = null`**; tập ứng viên (dòng 147–148) yêu cầu `q.next_attempt_at <= now()` — so sánh với NULL không đúng nên dòng này **không** được claim lại tự động, kể cả khi `attempt_count < 4`. `finish_social_delivery` (chỉ định nghĩa một lần, `20261126133056_sports_news_automation.sql` dòng 151–174; không migration nào sau đó ghi đè — đã `grep` toàn bộ `supabase/migrations`) đặt `next_attempt_at` khác NULL **chỉ** khi `p_error_code = 'rate_limited'` và `attempt_count < 4` (backoff 5 phút × 2^(n−1)); mọi lỗi khác, gồm `delivery_unconfirmed` do adapter trả khi timeout/5xx/mất kết nối/thiếu id (`adapters/social.ts` dòng 118–122), để `next_attempt_at = NULL` → không tự retry. Kết luận: **không có bằng chứng** về blind retry tự động hay lỗi gửi trùng hiện hữu trên đường này; lỗi 429 (`rate_limited`) được retry có chủ đích vì nền tảng từ chối trước khi đăng. Những bảo vệ hiện có: `publish_deliveries_one_per_request`, idempotency key unique, `attempt_count<4`, `next_attempt_at` NULL cho kết quả không xác định, Discord `nonce`+`enforce_nonce`. **Chưa có** (yêu cầu CP07, chưa phải lỗi hiện hữu): trạng thái `outcome_unknown` tường minh, đối soát với nền tảng, chặn mọi đường người/RPC khác đặt lại `next_attempt_at` của dòng `delivery_unconfirmed`. Phạm vi kiểm tra: mã SQL/TS tại base; trong `src/` `next_attempt_at` chỉ được **đọc** (`destinations.ts` dòng 23/53); các `UPDATE publish_deliveries` chỉ nằm trong RPC claim/finish ở migration và dòng `INSERT` khi tạo delivery (`20261121120000_publishing_destinations.sql` dòng ~551) [V]; hành vi Production [U].
- [V] Adapter (`src/lib/publishing/adapters/social.ts`, `registry.ts`): `telegram`, `discord`, `facebook`, `internal`. Telegram `sendMessage/sendPhoto` (caption ≤1024 khi có ảnh, ≤4096 khi không); Discord `allowed_mentions:{parse:[]}`, ≤2000 ký tự; Facebook Graph `photos|feed`, mặc định `v25.0` (`FACEBOOK_GRAPH_VERSION`), giới hạn nội bộ 60 000 ký tự. `fetch` có `redirect:"error"` và timeout 15 s; mã lỗi an toàn (`PublisherErrorCode`). **Chưa có bằng chứng** rằng Discord/Facebook đã được gửi thật trên Production [U]; Facebook yêu cầu Page access token/quyền Meta có thể cần App Review [U]. `PublisherSecret` (`types.ts`) che token khỏi log.
- [V] Công thức gửi ảnh: `attachImage` luôn đóng gói `image/jpeg`, tên `sports-news.jpg`.

### 2.3 Quota, mode, dedup
- [V] Ba chế độ Off/Semi/Auto: `contentpilot_private.sports_automation_modes` (khóa `workspace_id, project_id`, có `destination_id`), RPC `set_sports_automation_mode` (chỉ Owner/Admin, có audit `sports_automation_events`), thiếu hàng = **Off** (`20261128090000_…`, `20261128120000_…`). Emergency Stop = Off. `assertAutomationNotOff`/`readAutomationMode` kiểm tra trước claim và ngay trước cuộc gọi ngoài (`auto-delivery.ts`; `delivery-worker.ts` kiểm tra Off trước claim).
- [V] Cadence (`docs/ops/auto-post-cadence.md`, `20261128150000_…`): Daily Limit mặc định 20 (1–120, ngày Asia/Dubai), Scan Interval 2–24 h, Posts per Scan mặc định 2 (1–10), `begin_sports_scan()` chọn đúng một tick `due`. Hằng số `SPORTS_NEWS_OUTPUT_PER_SCAN = 2`, `SPORTS_NEWS_DRAFT_CALL_BUDGET = 10` (`scoring.ts`). **Ngữ nghĩa quota đã kiểm** (`claim_sports_auto_publish`, `20261129140000_auto_scan_cap_persistent_only.sql`): quota ngày (`daily_quota`) và `posts_per_scan` đếm số hàng `sports_auto_publish_deliveries` được **tạo lúc claim** (state `sending`, đếm theo `slot`/`started_at` ngày Dubai, không lọc kết quả cuối) — tức là *lần giữ chỗ/thử gửi tại thời điểm claim*, không phải số story được chấp nhận hay số gửi thành công; lần gửi thất bại vẫn tiêu hao quota. Đường Semi/approved (`claim_social_deliveries`) không có quota ngày riêng, chỉ giới hạn `limit 6`/vòng và `attempt_count<4`. Chưa có quota theo variant hay theo kênh. Ngân sách ứng viên đánh giá (`SPORTS_NEWS_DRAFT_CALL_BUDGET`) là giới hạn chi phí AI riêng. Auto bền vững (FN08) **không có thời hạn** (`ends_at` null → `nullif(...,'infinity')`); cửa sổ tạm thời có `ends_at` là cơ chế legacy tách biệt (`auto-delivery.ts`: `lease.ends_at === null || now + 15_000 < ends_at`).
- [V] Dedup: URL + `headline_key` 48 h (`worker.ts` `headlineKey`), semantic event identity (`event-identity.ts`, bảng `sports_news_event_matches`, index `event_key`/`cluster_key` — `20261127120000_sports_news_semantic_dedup.sql`), một cửa `sports_auto_one_open_persistent`, `sports_auto_publish_deliveries … on conflict(request_id) do nothing`. Dedup hiện là **theo project/đích đơn**, chưa theo kênh.
- [V] Chấm điểm `sports-v2` 30/25/25/20, ngưỡng 8, `fallback_mode highest|strict` (`scoring.ts`, `sports_news_scoring_configs`).

### 2.4 Ảnh
- [V] RSS-first: `image-acquisition.ts` (`acquireSourceImage`): ảnh từ RSS (`imageUrl`), sau đó `og:image`/lead image từ bài gốc (`discoverCandidates`, `leadImage`), tối đa `IMAGE_MAX_CANDIDATES=5` ứng viên, ngân sách `IMAGE_SCAN_BUDGET_MS=90_000`. An toàn: HTTPS, host allow-list (`SPORTS_IMAGE_ALLOWED_HOSTS` + host bài), redirect thủ công ≤3 hop có kiểm tra lại SSRF (`isPrivateAddress`, `assertSafeUrl`), `MAX_BYTES=5_000_000`, MIME + chữ ký `jpeg|png|webp`, kích thước `400…8000` px, tỉ lệ ≤3, `TIMEOUT_MS=8000`, đọc giới hạn (`readBounded`). Chính sách `IMAGE_POLICY_VERSION="ipl-1.0"` (`image-policy.ts`: age-group/entity conflict). Không có sinh ảnh AI.
- [V] Gate: `requireRssImage` (`image-gate.ts`), mã `no_image|image_invalid|image_evidence_missing`; bằng chứng `contentpilot_private.sports_image_evidence (post_id, post_version) pk, image_sha256` (`20261128210000/…220000`), `rss_image_ok()` được gọi trong claim; nhật ký skip `sports_image_skips` (unique once). Ảnh lưu **base64 trong Postgres**: `sports_news_items.image_base64` (≤2 000 000 ký tự), `sports_news_revision_photos` cho version >1.
- [V] Không có fallback tìm ảnh Internet. Comment `docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`: module xác minh giấy phép ảnh nằm ngoài phạm vi hiện tại — vì vậy **quyền sử dụng ảnh chưa được chứng nhận** [V].
- [V] Ảnh gắn theo `(post_id, post_version)`, 1 post = 1 ảnh; chưa có asset dùng chung giữa nhiều biến thể.

### 2.5 AI / chi phí
- [V] `src/lib/sports-news/editor.ts` dùng client `openai` (`OPENAI_API_KEY`, `OPENAI_MODEL`) cho bản nháp caption (guard emoji 1–2, ghi ở `editor.ts` dòng ~174/239) và đánh giá điểm trong cùng lời gọi; có `caption-quality.ts`. Xử lý ảnh = `sharp` + heuristic; **không có AI vision/generation** cho ảnh (thống kê `sharp.stats`) → CR14/CR16 hiện đúng cho đường RSS/bài gốc [V]. Giá/ token thật: [U].

### 2.6 Telemetry
- [V] FN12: `sports_automation_runs/run_feeds/run_events` (`20261130210000_automation_live_monitor.sql`), RPC `get_sports_automation_monitor` (+ analytics `20261130210100_…`), `run-monitor.ts`, `monitor-view.ts`, UI `automation/live-monitor.tsx`, `publication-analytics.tsx`; "unknown" tách khỏi "zero" theo `AutoSendOutcome` (comment "A throw before any of these = unknown/pending", `auto-delivery.ts`). Retention 30 ngày (`purge_sports_automation_history`, `docs/ops/auto-post-history-retention.md`).

### 2.7 Test & CI
- [V] CI: lint, typecheck, `npm test`, build, `scripts/test-db.sh` (disposable Postgres) — `.github/workflows/ci.yml`. DB tests `tests/db/*.sql` (RLS, dedup, modes, cadence, image guard, monitor, analytics); integration `tests/integration`; e2e `tests/e2e`. Unit tests đi kèm module (`*.test.ts`). `import-boundary.test.ts` bảo vệ ranh giới import của delivery worker.

### 2.8 Hosting / storage / chi phí
- [V] Vercel Functions: `maxDuration = 180` cho cron; GitHub Actions gọi HTTP (timeout 4 phút job). Tài liệu `docs/ops/VERCEL_PREVIEW_BUILD_POLICY.md` ghi sự cố/ràng buộc **Functions Storage** (issue #59): chỉ build preview cho nhánh `preview/*`; `src/lib/sports-news/delivery-worker.ts` tách khỏi pipeline quét để không kéo `sharp`/LLM vào bundle approve. Dung lượng thật phía Vercel/Supabase, backup, PITR: [U].
- [V] Ảnh base64 trong Postgres làm tăng kích thước DB (≤ ~2 MB ký tự/ảnh) → là ràng buộc lưu trữ cho CP06/CP10.

## 3. Đối chiếu PR #40 (cũ, stale; không merge/đóng/sửa)

PR #40 (`docs(fn06): synchronize README and sports-news architecture`, head `4a079e45`, base `44ebaf37`, 2 file: `README.md`, `docs/architecture/sports-news.md`, cập nhật 2026-11-28). Chạy Claude terminal run `46123237742` [H]. Chỉ đọc metadata, không thay đổi. Đối chiếu với `main`:

| Sự thật trong tài liệu cũ | Trạng thái trên main 456d618 |
|---|---|
| "3 bài mỗi lượt quét (`OUTPUT_PER_SCAN=3`)" | Lỗi thời: mặc định **2**, cấu hình 1–10 (FN09, `scoring.ts`, `auto-post-cadence.md`). |
| "Hạn mức ngày mặc định 40" | Lỗi thời: mặc định **20**, 1–120 (FN09). |
| "FN08 chưa áp migration Production" | [H] README main còn câu này; trạng thái migration Production hiện tại = [U] — README cần nêu "đã có FN08–FN12 trong main; Production READY theo báo cáo Owner cho FN12" mà **không** khẳng định từng migration. |
| Ba chế độ Off/Semi/Auto, thiếu cấu hình = Off | Còn đúng [V]. |
| Barem `sports-v2` 30/25/25/20, ngưỡng 8 | Còn đúng [V]. |
| Cửa sổ chỉ bài cùng ngày Asia/Dubai | Còn đúng [V] (`publication-day.ts`). |
| Không có bằng chứng giấy phép ảnh/fact-check | Còn đúng [V]; thêm IPL/ảnh evidence guard (FN11/IPL) mà PR #40 chưa có. |
| Không đề cập FN09–FN12 (cadence, retention, image evidence, IPL, Live Monitor/analytics) | Thiếu — được CP00 README mới bao phủ. |

Kết luận: nội dung PR #40 không được dùng làm nguồn; tài liệu mới dựa trên main. PR #40 để nguyên cho Owner quyết định.

## 4. Khoảng trống & điều chưa biết (ghi nhận, không suy diễn)

1. [U] Trạng thái migration/ENV/mode Production hiện tại; số kênh thực đang cấu hình; Discord/Facebook đã từng gửi thật chưa.
2. [U] Yêu cầu quyền/duyệt Meta (Pages API), chính sách spam/hạn mức Telegram/Discord/Facebook hiện hành — cần xác minh từ tài liệu chính thức tại CP04/CP05; phiên CP00 không có xác minh mạng nên **không trích dẫn con số hạn mức**.
3. [U] Kích thước DB thực, quota storage Supabase/Vercel, backup/PITR, chi phí OpenAI thực tế/variant.
4. [U] Quyền sử dụng ảnh: chưa có kiểm chứng giấy phép (ngoài phạm vi hiện tại).
5. [V] Chưa có: bảng channel/group/profile/variant/asset-chung/job; credential store mã hoá; worker runtime tách khỏi Vercel cron; nhật ký per-channel dedup.

## 5. Quyết định (DEC) được đề xuất cho Owner phê duyệt

| ID | Quyết định | Lý do |
|---|---|---|
| DEC-01 | Giữ Vercel (UI/control plane) + Supabase (dữ liệu); **đánh giá** runtime worker tách (không cam kết dịch vụ trả phí) ở CP07. | Ràng buộc 180 s/function và bundle (§2.8). |
| DEC-02 | Mô hình canonical story → variant → delivery, **không** nhân bản pipeline theo kênh. | Chi phí AI/ảnh tuyến tính theo kênh nếu nhân bản. |
| DEC-03 | Credential kênh lưu mã hoá (envelope/Vault — lựa chọn cuối ở CP04), không ENV, không trả về client. | `SPORTS_NEWS_SOCIAL_TOKENS` ≤12 và cần redeploy. |
| DEC-04 | Kết quả không xác định → `outcome_unknown` + reconcile, cấm blind retry (yêu cầu thiết kế cho CP07; hiện hữu đã không tự retry, §2.2). | Biến bảo vệ ngầm (`next_attempt_at = NULL`) thành trạng thái tường minh, kiểm thử được. |
| DEC-05 | Kênh/HUB mới luôn inert (disabled, mode Off) cho tới khi Owner/Admin bật. | CR09, CP03. |
| DEC-06 | CR13 (fallback tìm ảnh Internet sau RSS và ảnh bài gốc) **đã được Owner duyệt thuộc CP06**; **triển khai** ở CP06 (không phải CP00), chỉ khi Owner duyệt milestone CP06 và qua các cổng: allow-list nguồn uy tín, quyền sử dụng/provenance được ghi nhận, độ liên quan tới đúng story, SSRF/size/MIME, QC; không ảnh AI, không dịch vụ ảnh AI trả phí, không stock không liên quan; không đạt → skip. | CR13/CR16. |
| DEC-07 | Content Studio & AI Agent đóng băng; không thêm calendar/media/AI copilot/engine nền tảng khác. | Phạm vi Owner. |

## 6. Rủi ro mở
Meta approvals/API · dung lượng thực tế của runtime/hosting · quyền sử dụng ảnh · quota storage/backup · chi phí token · tương thích khi `claim_social_deliveries` được viết lại (đã bị override 5 lần qua các migration — bắt buộc đọc định nghĩa mới nhất) · hiệu năng RLS với hàng triệu hàng delivery.
