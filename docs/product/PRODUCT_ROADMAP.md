# ContentPilot AI 2.0 — Roadmap CP00–CP10

ID milestone **giữ nguyên** theo Issue #63. Mỗi milestone cần: Owner phê duyệt riêng, một feature branch/PR, `npm run check` (+ `npm run test:db` khi đụng migration/RLS), QC độc lập, **không** merge/Production nếu chưa có Owner. Không bắt đầu milestone kế tiếp khi chưa có chỉ thị.

## Bản đồ phụ thuộc
```
CP00 ─► CP01 ─► CP02
  │       └──► CP03 ─► CP04 ─► CP04.1 ─► CP05 ─► CP06 ─► CP07 ─► CP08 ─► CP09 ─► CP10
  └────────────────────────────────────────────────────────────────────►(QC)
```
CP02 cần dữ liệu FN12 (đã có); CP03 trước CP04 (HUB registry); CP04 → CP04.1 (một kênh Telegram động cho Football HUB, chưa cutover) → CP05 (kênh để gắn profile); CP06 cần CP05; CP07 cần CP04+CP06; CP08 cần CP07 + FN12 mode; CP09 cần CP07/CP08; CP10 cuối cùng.

## Chiến lược rollout & rollback chung
- **Incremental:** migration cộng thêm (additive), feature-flag theo HUB (mặc định tắt), expand→migrate→contract; backfill sau.
- **Rollback:** mỗi milestone nêu cách tắt (flag/mode Off) mà không mất dữ liệu; migration không phá (không `drop`), có script down thủ công đã kiểm trên DB tạm; luồng cũ (FN12 một đích) vẫn hoạt động song song đến khi CP08 được Owner chấp nhận.
- **Kiểm thử:** dry-run/mock publisher; **không gửi thật, không migration Production** nếu không có phê duyệt riêng.

## CP00 — Product Reset & Scalable Architecture
Phạm vi: audit, PRD, kiến trúc dữ liệu, UX, hosting, QC (bộ tài liệu này). Không runtime change.
AC: 6 tài liệu + báo cáo audit + README; mỗi CR01–CR16 và CP00–CP10 có tiêu chí truy vết; không đổi file ngoài `docs/**`, `README.md`. Rollback: revert PR.

## CP01 — Unified Control Center
Landing tên **ContentPilot AI**; người dùng đã đăng nhập vào thẳng app; bỏ qua màn chọn workspace khi có workspace mặc định được phép; fallback an toàn cho 0/nhiều workspace; giữ Auth/RLS và dữ liệu; Overview toàn cục, sidebar HUB, light/dark/system/mobile.
AC: (1) user 1 workspace → vào thẳng; (2) 0 workspace → màn tạo/hướng dẫn; (3) nhiều → chọn hoặc ghi nhớ mặc định hợp lệ (kiểm membership phía server, `safeRedirectPath`); (4) không lộ workspace khác (test RLS); (5) KPI Overview chỉ từ dữ liệu thật. Test: unit cho resolver mặc định, e2e `tests/e2e`, DB test RLS. Rollback: flag giữ `/dashboard` cũ. Phụ thuộc: CP00.

## CP02 — Football HUB Newsroom
**Phạm vi đã được Owner duyệt lại (scope reset, 2026-12-04):** Newsroom là **màn vận hành gọn**, không phải kho lưu trữ/CMS. Thay thế phạm vi cũ (sắp xếp toàn cục theo điểm, nhảy trang sâu ngẫu nhiên, lọc khoảng điểm) — các tính năng đó **bị bỏ**, không cần giữ. Dữ liệu cũ vẫn nguyên vẹn (không purge/đổi retention).
Thumbnail nhỏ, lazy, từ asset thật truy cập được (honest fallback); danh sách mới nhất trước, 25 hàng/trang; tìm kiếm, lọc nguồn, trạng thái xuất bản; **cửa sổ thời gian hiển thị rõ ràng**: mặc định 7 ngày gần nhất, tuỳ chọn 30 ngày hoặc khoảng ngày tự chọn ≤ 30 ngày (múi giờ Dubai); điều hướng **Mới hơn / Cũ hơn** theo keyset cursor (không offset); điểm vẫn hiển thị trên từng hàng, bằng chứng điểm & lịch sử dedup xem gọn theo yêu cầu (`<details>`); trạng thái xuất bản từ bản ghi thật.
AC: danh sách trang 1 mặc định (7 ngày) ≤ **20 ms median / 50 ms p95** (ngưỡng **giữ nguyên**, xem `docs/benchmarks/cp02/THRESHOLD.md`) và các đường lọc/tìm kiếm còn lại đạt ngưỡng đã ghi trước; đo trên fixture 12k (cả phân bố thưa và cửa sổ 30 ngày mật độ cao) qua PostgREST + RLS; cursor ổn định, không bỏ sót/trùng hàng trong dữ liệu tĩnh, kể cả hàng cùng timestamp; thumbnail nhỏ sinh từ asset có sẵn, không tải ảnh gốc 2 MB mỗi hàng; **không migration/schema/RLS**; không im lặng cắt dữ liệu hay giả vờ phủ toàn bộ archive (phạm vi đang xem luôn hiển thị). Test: DB/RLS, component, tích hợp PostgREST thật, e2e Chromium. Phụ thuộc CP01.
Lịch sử: bản đo & đề xuất index trước scope reset được giữ trong `docs/benchmarks/cp02/RESULTS.md`/`PROPOSAL.md` (index hoãn lại, không cần cho phạm vi mới).

**Định hướng dữ liệu tham chiếu (Owner, 2026-12-04):** CP02 hỗ trợ hiệu chỉnh tiêu chuẩn chấm điểm về sau bằng dữ liệu hiện có: bằng chứng điểm, nguồn/chủ đề nếu có, lý do dedup/loại, phản hồi Accept/Reject thực sự của người duyệt và kết quả xuất bản tách biệt. Gửi thành công không đồng nghĩa chất lượng; không coi auto-accept là nhãn của người duyệt. Ưu tiên mẫu đại diện và tổng hợp read-only có giới hạn; không thêm kho lưu trữ, embedding, huấn luyện, AI trả phí, tự đổi điểm hoặc số liệu tương tác giả. CP02 không triển khai cơ chế hiệu chỉnh tự động; mọi chính sách retention/xóa cần Owner duyệt riêng sau audit phụ thuộc FN12, dedup và đối soát. Không thay đổi runtime/schema trong bổ sung này.

## CP03 — Settings & HUB Management
Tạo/sửa/lưu trữ HUB registry, điều hướng, tuỳ chọn, cô lập. **HUB mới inert**: không credential kế thừa, mode Off, không auto publish.
AC: tạo HUB → 0 kênh enabled, mode Off (DB test); archive không xoá dữ liệu; chỉ Owner/Admin. Migration đề xuất ở `SYSTEM_ARCHITECTURE.md` §6. Phụ thuộc CP01.

## CP04 — Social Channels & Groups
Kết nối động nhiều Telegram/Discord/Facebook Page, nhóm theo nền tảng/thương hiệu, bulk, phân trang, credential mã hoá có vòng đời (tạo/xoay/thu hồi), least privilege, **health-check không gửi tin**, thêm kênh không cần redeploy. Audit adapter hiện có so với tích hợp được hỗ trợ/xác minh thực tế.
AC: thêm kênh qua UI không đổi ENV; credential không trả về client/log (test); health-check dùng endpoint đọc (vd. getMe/identity) — việc endpoint nào hợp lệ phải **xác minh từ tài liệu chính thức** ở milestone này [U]; Facebook: ghi rõ quyền/App Review còn thiếu thay vì giả định. Phụ thuộc CP03.

## CP04.1 — Dynamic Channel Integration & UX Refinement (Issue #97; hoàn tất, live cùng hotfix UX #104)
Trạng thái: **đã triển khai và Owner đã xác minh UI** (baseline CP05: `main` b101904); xem `docs/architecture/CP04_1_DYNAMIC_CHANNEL_DESIGN.md`. Không cutover kênh Telegram test trong CP04.1. Giữ nguyên ID milestone; CP08 vẫn là **multi-channel**.
Phạm vi: (1) Auto Post động **một đích** cho Football HUB hiện có, chọn một kênh Telegram đã cấu hình ở CP04; Discord/Facebook chỉ quản lý kết nối. Route cũ (legacy, đích/ENV một kênh) vẫn là mặc định; legacy/dynamic loại trừ nhau; chỉ đổi khi mode **Off** và có Owner cho phép; rollback tường minh về Off; **không** tự fallback sang kênh test/ENV; **không cutover** trong PR này; không migrate kênh Telegram test; không fanout nhiều kênh. (2) Vai trò: Owner (toàn quyền, cấp quyền) / Admin (quản lý kênh trong HUB được cấp) / Member (chỉ đọc HUB được cấp), thực thi ở backend/RLS. (3) Sidebar Social Channels hoạt động (bỏ "Sắp có"), khoảng cách tiêu đề–mô tả 8px, hiển thị tên/email trong phạm vi thay vì member ID. (4) Cập nhật tài liệu. (5) Test DB/RLS/concurrency, harness rollback CP04 tách biên.
Thứ tự: CP04 → CP04.1 → CP05 → CP06 → CP07 → CP08 → CP09 → CP10. Không Production nếu chưa có Owner GO.

## CP05 — Platform Intelligence & Content Profiles
Kế thừa HUB → Platform → Brand → Channel, quy tắc biên tập có version, routing. Telegram: năng động/trực tiếp; Discord: cộng đồng/Markdown/không mass mention; Facebook: tiết chế/biên tập/QC thêm. Hai loại quy tắc tách bạch: **editorial** (dữ liệu; Owner đặt `mandatory`, tắt từng rule hoặc tắt TẤT CẢ rule editorial, khôi phục mặc định; mandatory editorial thắng tầng thấp khi còn bật) và **system** (bất biến trong code: giới hạn kỹ thuật API, compliance nền tảng, bảo mật/RLS, an toàn giao hàng, toàn vẹn fact/ảnh, Emergency Stop/dedup/approval — luôn thắng, không ai tắt được). Xem `docs/architecture/CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES.md`.
AC: resolver kế thừa thuần (pure function) có test property: rule `mandatory` editorial thắng tầng thấp khi còn bật, **system rule luôn thắng mọi thứ**; Owner tắt từng rule/tất cả/khôi phục, Admin/Member không vượt qua được; mỗi revision bất biến; xác minh chính sách chính thức tại thời điểm làm, mục chưa xác minh được gắn cờ [U]; không giả định quyền vô hạn. Phụ thuộc CP04.

## CP06 — Content Variant Engine & Shared Images
Canonical source/facts; batch theo nền tảng; biến thể phân biệt theo khán giả; QC/regenerate theo variant; ngân sách token; asset ảnh dùng chung. Không AI image. **CR13 đã bị gỡ theo Owner A1 (#117, comment 7615464238, 2026-12-11)**: chuỗi ảnh = RSS → ảnh bài gốc → skip (`no_valid_image`), không tìm kiếm Internet, không search API, không chi phí search/model thêm; giữ nguyên cổng nguồn/quyền/SSRF/size/MIME/QC.
AC: xem CR03/05/07/08/11–16 (AC13 đã được thay bằng A1: RSS → bài gốc → skip, chứng minh không có lời gọi search). Kiểm thử bằng LLM giả (test double chỉ trong unit test) + fixture; đo token thật chỉ khi Owner cho phép gọi AI. Phụ thuộc CP05.

## CP07 — Publishing Queue & Delivery Workers
Job bền vững có giới hạn, lease, concurrency, lập lịch công bằng, rate-limit theo nền tảng/bot/kênh, retry/backoff, đối soát kết quả không xác định (không retry mù), idempotency, DLQ, benchmark worker runtime; tách sinh nội dung và gửi. Thiết kế: `docs/architecture/CP07_PUBLISHING_QUEUE_AND_DELIVERY_WORKERS.md` (design-only, #119).
AC: test: 2 worker song song không claim trùng; job sinh nội dung bền vững và job giao tách biệt; lease hết hạn khi đang `sending` → `outcome_unknown` → reconcile, không resend (hiện hữu: `next_attempt_at=NULL` đã chặn auto-reclaim — CP07 làm nó tường minh); backoff có jitter; DLQ sau N lần. Benchmark runtime với publisher mock. Phụ thuộc CP04, CP06.

## CP08 — Multi-Channel Auto Post
Tích hợp FN12 Auto/Semi/Off; snapshot kênh đủ điều kiện đã chọn; kiểm lại enabled/stop **trước mỗi cuộc gọi ngoài**; quota source vs variant vs delivery; duyệt đúng version + đích; dedup từng kênh; image gate; Emergency Stop HUB/nhóm/kênh; giữ hành vi 1 kênh.
AC: test hồi quy toàn bộ `worker-*.test.ts`, `tests/db/9x`; sau khi worker quan sát stop → 0 lần gửi *mới* (mock đếm lời gọi; cuộc gọi đã rời đi được đối soát, không hứa 0 tuyệt đối do TOCTOU); stop nhóm/kênh không chuyển cả HUB sang Off; Auto→Semi không gửi variant chưa duyệt bằng snapshot cũ; quota đặt chỗ nguyên tử, đồng thời không vượt (DB concurrency test). Phụ thuộc CP07.

## CP09 — Multi-Channel Analytics
Hiệu suất nguồn RSS, chất lượng, giao theo nền tảng/thương hiệu/kênh, chi phí AI, chỉ số hàng đợi/worker, chẩn đoán lỗi, unknown vs zero, nối tiếp telemetry FN12.
AC: mỗi chỉ số nêu nguồn dữ liệu; thiếu dữ liệu = "unknown"; không KPI bịa; truy vấn tổng hợp dùng RPC/materialized rollup có index. Phụ thuộc CP08.

## CP10 — Scale Testing & Production Hardening
Mô phỏng 1/10/90/250/500 kênh (nghiệm thu & stress); lỗi/phục hồi; quota/bảo mật/cô lập; hosting/chi phí; rollout theo giai đoạn & rollback. **Không đăng hàng loạt thật**; các mức là mục tiêu benchmark.
AC: báo cáo đo thật (ghi môi trường) hoặc ghi "chưa đo"; chaos tests; staged rollout checklist có rollback đã diễn tập trên môi trường tạm. Phụ thuộc CP09.

## Owner clarification — phạm vi CP06–CP10
CP06 sinh N variant đầy đủ cho cả Auto và Semi từ cùng pipeline. CP07 dùng chung queue, quota, retry và rate-limit. CP08 nghiệm thu cả Auto Publish (tự gửi QC-pass) và Semi Publish (N yêu cầu duyệt riêng đúng revision + destination; duyệt từng bài/hàng loạt có xác nhận, từ chối, chỉnh sửa và duyệt lại, duyệt một phần; chỉ gửi phần được duyệt còn hợp lệ). CP09 tách thống kê theo mode; CP10 chạy cùng kịch bản tải 1/10/90/250/500 cho cả hai, mock publisher, không gửi thật. Không thay đổi FN12 trong CP00.
