# ContentPilot AI 2.0 — Product Requirements (CP00)

> **One RSS Story. N Channels. N Complete Posts. Fully Automated.**
> Tài liệu **định hướng đã được Owner phê duyệt (Issue #63)**, không phải mô tả tính năng đã chạy. Nhãn [V]/[H]/[A]/[U] xem `CP00_AUDIT_AND_DECISIONS.md`. Mọi con số 1/10/90/250/500 là **mục tiêu benchmark**, không phải năng lực được cam kết.

## 1. Hiện tại vs tương lai

| | Hiện tại (main `456d618`, FN12) [V] | Tương lai (2.0) |
|---|---|---|
| Phạm vi | 1 workspace + 1 project cho 1 deployment worker; 1 đích Telegram cho Auto Post | HUB (workspace/project) → nhiều nền tảng → nhiều thương hiệu → N kênh |
| Nội dung | 1 caption/ bài cho 1 đích | N biến thể hoàn chỉnh, khác biệt có ý nghĩa theo khán giả |
| Kênh | ≤12 token trong ENV, redeploy khi thêm | Kết nối động trong UI, credential mã hoá |
| Hàng đợi | Claim ≤6/lượt, ≤5 vòng/run, cron 2 giờ | Job bền vững, lease, rate-limit, DLQ |
| Ảnh | 1 ảnh/(post, version), RSS → ảnh bài gốc, có evidence | Asset dùng chung cho mọi biến thể cùng câu chuyện |
| Telemetry | FN12 Live Monitor/analytics theo run & post | + theo kênh/nền tảng/chi phí/hàng đợi |

## 2. Người dùng & vai trò
Owner/Admin (cấu hình, bật mode, duyệt, dừng khẩn cấp), Member (xem), Worker (tài khoản máy với quyền tối thiểu — không dùng service-role). Quyền do RLS và RPC `SECURITY DEFINER` bắt buộc ở backend, không chỉ UI [V hiện tại; giữ nguyên].

## 3. Nguyên tắc bất biến (giữ từ FN12)
1. Auth/RLS & cô lập HUB: không truy cập chéo workspace.
2. Mode Off/Semi/Auto; thiếu cấu hình = Off; Semi cần duyệt **đúng phiên bản + đích**; Auto có giới hạn thời gian/quota; Emergency Stop → Off, kiểm tra ngay trước mỗi cuộc gọi ngoài.
3. Không kênh/HUB mới nào tự bật; không kế thừa credential hay auto publish.
4. Không sinh ảnh AI; không fabricate KPI; "unknown" ≠ "0".
5. Content Studio và AI Agent đóng băng, giữ nguyên.
6. Không secret trong repo/browser/log; không dùng service-role để vượt RLS.

## 4. Core Requirements — truy vết milestone & tiêu chí nghiệm thu đo được

Mỗi AC phải kiểm bằng test tự động (mock publisher/dry-run, không gửi thật) trừ khi ghi khác. "Ngoài phạm vi hiện tại" nghĩa là chưa có trong main.

| ID | Yêu cầu | Hiện trạng [V] | Milestone | Tiêu chí nghiệm thu đo được |
|---|---|---|---|---|
| CR01 | Thu thập RSS tự động | Có: `sources.ts` 11 nguồn, cron 2 giờ, `begin_sports_scan` | Giữ nguyên; CP08/CP09 tích hợp | AC01: mọi lượt `due` ghi run + feed result (FN12) với 0 regression test hiện có; số nguồn lấy từ `sportsFeeds`, không hard-code ở UI. |
| CR02 | Số kênh linh hoạt, không cap 9/90/500 | ENV ≤12 token | CP04, CP10 | AC02: tạo 1, 10, 90, 250, 500 kênh giả lập (mock) không đổi code/ENV/redeploy; test chứng minh không có hằng số cap ngoài giới hạn cấu hình có ghi chú; phân trang server. |
| CR03 | N kênh được chọn đủ điều kiện → N bài chỉnh riêng; khác biệt có ý nghĩa | 1 caption/đích | CP05, CP06 | AC03: với S story × C kênh đủ điều kiện sinh đúng S·C variant (mỗi cặp story-channel đúng 1 variant active); bộ đo khác biệt (đặc điểm khán giả, hook, độ dài, CTA theo profile) ≥ ngưỡng cấu hình; **không** chấp nhận chỉ đổi từ/ký tự để né bộ lọc spam (test cấm template-swap: so khớp facts khác nhau không bắt buộc, nhưng hash khung câu không trùng quá ngưỡng). |
| CR04 | Mọi bài đăng có ảnh hợp lệ, liên quan | Có cho đường RSS: `requireRssImage`, `rss_image_ok` | CP06, CP08 | AC04: 0 delivery `succeeded` mà variant thiếu `image_evidence` hợp lệ (DB test + mock); gate chạy lại trong claim. |
| CR05 | Emoji ngữ cảnh mỗi bài (trong giới hạn nền tảng) | Guard 1–2 emoji trong `editor.ts`; chủ đề nhạy cảm không emoji | CP05, CP06 | AC05: mỗi variant có emoji hợp ngữ cảnh theo profile; xung đột (vd. chủ đề tang lễ/nhạy cảm, nền tảng cấm/giới hạn emoji) → quy tắc **compliance thắng**, ghi `conflict_resolution` vào QC log; test fixture 100% nhạy cảm → 0 emoji. |
| CR06 | Tôn trọng profile Platform/Brand/Channel; compliance bắt buộc không ghi đè | Chưa có | CP05 | AC06: kế thừa HUB→Platform→Brand→Channel có version; test chứng minh tầng thấp không gỡ được rule `mandatory`; mọi variant lưu `profile_revision_id`. |
| CR07 | Giữ đúng sự kiện nguồn; không bịa; phân biệt xác minh/chưa | Có `uncertain_facts`, `unresolved_identity`; không fact-check độc lập [V] | CP06 | AC07: mỗi variant tham chiếu `fact_ids` của canonical story; QC từ chối variant chứa thực thể/số liệu không có trong tập facts; nhãn "chưa xác minh" được giữ. Không tuyên bố fact-check độc lập. |
| CR08 | QC tự động mọi variant | Có QC caption/ảnh cho 1 bài (`caption-quality.ts`) | CP06 | AC08: mỗi variant có bản ghi QC (rule, kết quả, mã lý do); variant fail không vào hàng đợi; regenerate có giới hạn lần/ngân sách. |
| CR09 | Auto: gửi variant QC-pass không cần duyệt; Semi: duyệt đúng snapshot; Off: dừng an toàn; không tự bật kênh mới | Có ở cấp project/đích đơn | CP08 | AC09: 3 mode × {pass, fail, stop giữa chừng} test pass; kênh mới tạo có `enabled=false`; Semi approval ràng buộc `(variant_id, version, destination_id)`. |
| CR10 | Theo dõi/dedup/cô lập lỗi theo kênh | Dedup theo project | CP07, CP08 | AC10: unique `(canonical_story_id, channel_id)`; 1 kênh lỗi (mock 5xx/401) không đổi trạng thái kênh khác; test chaos. |
| CR11 | Ưu tiên ảnh từ RSS | Có (`imageUrl` rồi fallback) | CP06 | AC11: thứ tự nguồn ảnh được ghi trong evidence (`source_kind`). |
| CR12 | Fallback ảnh bài gốc | Có (`og:image`/lead) | CP06 | AC12: tương tự; giữ giới hạn SSRF/size/MIME hiện có. |
| CR13 | Fallback tìm ảnh Internet chỉ khi gốc thiếu/không đạt; nguồn uy tín, quyền sử dụng phù hợp; không stock không liên quan | **Chưa có** | Tương lai sau CP06; audit riêng trước khi làm | AC13: chưa triển khai trong CP00–CP10 trừ khi Owner phê duyệt; yêu cầu tiền đề: allow-list nguồn, provenance, kiểm tra SSRF/size/MIME, quyền sử dụng được ghi nhận; không đạt → bài bị skip (không dùng stock). |
| CR14 | Không sinh ảnh AI | Đúng [V] | Mọi | AC14: test tĩnh/CI: không import/gọi API tạo ảnh; evidence `source_kind` ∈ {rss, article, (future) search}. |
| CR15 | 1 asset dùng chung cho các variant cùng canonical story; resize khi cần; không N bản sao; bind evidence; chặn dùng lại chéo story | 1 ảnh/(post,version) | CP06 | AC15: số hàng asset gốc = 1/story; variant tham chiếu `asset_id`; derivative (resize) tính theo kích thước nền tảng, cache theo `(asset_id, spec)`; test: dùng asset của story A cho story B bị từ chối. |
| CR16 | Chi phí xử lý ảnh bằng AI mục tiêu = 0 (không phải 0 tổng chi phí hạ tầng/mạng) | Đường RSS/bài gốc không dùng AI cho ảnh [V]; fallback Internet chưa có | CP06, CP09, CP10 | AC16: đồng hồ chi phí AI tách `image_ai_calls = 0` trong telemetry; dashboard chỉ hiển thị giá trị đo thật, thiếu = "unknown". |

## 5. Yêu cầu phi chức năng
- **Bảo mật:** mã hoá credential, least privilege per kênh, health-check **không gửi bài**, SSRF/size/MIME cho mọi tải ảnh; log chỉ mã an toàn.
- **Độ tin cậy:** idempotency theo `(variant, channel)`, outcome không xác định không retry mù, DLQ.
- **Hiệu năng:** phân trang server, truy vấn có index, tối ưu ảnh; không N+1 trên danh sách kênh.
- **Quan sát:** unknown ≠ zero; mọi KPI trên UI là số đo thật.
- **UX:** Premium Sports SaaS, Light/Dark/System, responsive, a11y (xem `DESIGN_SYSTEM.md`).
- **Chi phí:** công thức & kịch bản ở `SCALING_STRATEGY.md`; không giả định giá.

## 6. Ngoài phạm vi (đóng băng)
Content Studio, AI Agent; lịch đăng (calendar) mới; media library mới; AI copilot; engine nội dung cho nền tảng/HUB khác; sinh ảnh AI; kiểm chứng giấy phép ảnh độc lập; fact-check độc lập.

## 7. Câu hỏi/quyết định mở
Xem `CP00_AUDIT_AND_DECISIONS.md` §4–§6 và `SYSTEM_ARCHITECTURE.md` §12.
