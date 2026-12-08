# ContentPilot AI 2.0 — Product Requirements (CP00)

> **One RSS Story. N Channels. N Complete Posts. Fully Automated.**
> Tài liệu **định hướng đã được Owner phê duyệt (Issue #63)**, không phải mô tả tính năng đã chạy. Nhãn [V]/[H]/[A]/[U] xem `CP00_AUDIT_AND_DECISIONS.md`. Mọi con số 1/10/90/250/500 là **mục tiêu benchmark**, không phải năng lực được cam kết.

## 1. Hiện tại vs tương lai

| | Hiện tại (main `456d618`, FN12) [V] | Tương lai (2.0) |
|---|---|---|
| Phạm vi | 1 workspace + 1 project cho 1 deployment worker; 1 đích Telegram cho Auto Post | HUB (workspace/project) → nhiều nền tảng → nhiều thương hiệu → N kênh |
| Nội dung | 1 caption/ bài cho 1 đích | N biến thể hoàn chỉnh, khác biệt có ý nghĩa theo khán giả |
| Kênh | ≤12 token trong ENV, redeploy khi thêm | Kết nối động trong UI, credential mã hoá |
| Hàng đợi | Đường Semi/approved: claim ≤6/vòng, ≤5 vòng/lần `runSportsDelivery` (cận lý thuyết 30, chưa đo); Auto trực tiếp qua `claim_sports_auto_publish` (theo `posts_per_scan` + quota ngày); cron 2 giờ | Job sinh nội dung + job giao bền vững, lease, rate-limit, DLQ |
| Ảnh | 1 ảnh/(post, version), RSS → ảnh bài gốc, có evidence | Asset dùng chung cho mọi biến thể cùng câu chuyện |
| Telemetry | FN12 Live Monitor/analytics theo run & post | + theo kênh/nền tảng/chi phí/hàng đợi |

## 2. Người dùng & vai trò
Owner/Admin (cấu hình, bật mode, duyệt, dừng khẩn cấp), Member (xem), Worker (tài khoản máy với quyền tối thiểu — không dùng service-role). Quyền do RLS và RPC `SECURITY DEFINER` bắt buộc ở backend, không chỉ UI [V hiện tại; giữ nguyên].

## 3. Nguyên tắc bất biến (giữ từ FN12)
1. Auth/RLS & cô lập HUB: không truy cập chéo workspace.
2. Mode Off/Semi/Auto; thiếu cấu hình = Off; Semi cần duyệt **đúng phiên bản + đích**; Auto bền vững (FN08) **không hết hạn** nhưng bị giới hạn bởi quota (ngày/lượt quét) và dừng ngay khi Off/Emergency Stop (cơ chế cửa sổ Auto tạm thời có `ends_at` chỉ là legacy; mọi cơ chế thời hạn mới ở 2.0 phải do Owner duyệt riêng); Emergency Stop → Off. Việc kiểm tra stop ngay trước cuộc gọi ngoài giảm nhưng **không xoá** cửa sổ race (xem `SYSTEM_ARCHITECTURE.md` §8).
3. Không kênh/HUB mới nào tự bật; không kế thừa credential hay auto publish.
4. Không sinh ảnh AI; không fabricate KPI; "unknown" ≠ "0".
5. Content Studio và AI Agent đóng băng, giữ nguyên.
6. Không secret trong repo/browser/log; không dùng service-role để vượt RLS.

## 4. Core Requirements — truy vết milestone & tiêu chí nghiệm thu đo được

Mỗi AC phải kiểm bằng test tự động (mock publisher/dry-run, không gửi thật) trừ khi ghi khác. "Chưa có" nghĩa là chưa có trong main.

| ID | Yêu cầu | Hiện trạng [V] | Milestone | Tiêu chí nghiệm thu đo được |
|---|---|---|---|---|
| CR01 | Thu thập RSS tự động | Có: `sources.ts` 11 nguồn, cron 2 giờ, `begin_sports_scan` | Giữ nguyên; CP08/CP09 tích hợp | AC01: mọi lượt `due` ghi run + feed result (FN12) với 0 regression test hiện có; số nguồn lấy từ `sportsFeeds`, không hard-code ở UI. |
| CR02 | Số kênh linh hoạt, không cap 9/90/500 | ENV ≤12 token | CP04, CP10 | AC02: tạo 1, 10, 90, 250, 500 kênh giả lập (mock) không đổi code/ENV/redeploy; test chứng minh không có hằng số cap ngoài giới hạn cấu hình có ghi chú; phân trang server. |
| CR03 | N kênh được chọn đủ điều kiện → N bài chỉnh riêng; khác biệt có ý nghĩa | 1 caption/đích | CP05, CP06 | AC03: với S story × C kênh đủ điều kiện sinh đúng S·C variant (mỗi cặp story-channel đúng 1 variant active); bộ đo khác biệt (đặc điểm khán giả, hook, độ dài, CTA theo profile) ≥ ngưỡng cấu hình; **không** chấp nhận chỉ đổi từ/ký tự để né bộ lọc spam (test cấm template-swap: so khớp facts khác nhau không bắt buộc, nhưng hash khung câu không trùng quá ngưỡng). |
| CR04 | Mọi bài đăng có ảnh hợp lệ, liên quan | Có cho đường RSS: `requireRssImage`, `rss_image_ok` | CP06, CP08 | AC04: 0 delivery `succeeded` mà variant thiếu `image_evidence` hợp lệ (DB test + mock); gate chạy lại trong claim. |
| CR05 | Emoji ngữ cảnh mỗi bài (trong giới hạn nền tảng) | Guard 1–2 emoji trong `editor.ts`; chủ đề nhạy cảm không emoji | CP05, CP06 | AC05: mỗi variant có emoji hợp ngữ cảnh theo profile; xung đột (vd. chủ đề tang lễ/nhạy cảm, nền tảng cấm/giới hạn emoji) → quy tắc **compliance thắng**, ghi `conflict_resolution` vào QC log; test fixture 100% nhạy cảm → 0 emoji. |
| CR06 | Tôn trọng profile Platform/Brand/Channel; compliance bắt buộc không ghi đè | Chưa có | CP05 | AC06: kế thừa HUB→Platform→Brand→Channel có version; test chứng minh tầng thấp không gỡ được rule `mandatory` **editorial** khi còn bật; **ngoại lệ Owner (đã duyệt)**: Owner được tắt từng rule editorial, tắt tất cả rule editorial (HUB) và khôi phục mặc định, có audit/revision; **system rule** (giới hạn API, compliance, bảo mật, an toàn giao hàng, fact/ảnh, Emergency Stop/dedup/approval) bất biến và luôn thắng, không bị công tắc editorial ảnh hưởng; mọi variant lưu `profile_revision_id` (tham chiếu snapshot bất biến gồm mọi revision tổ tiên + policy version/hash). |
| CR07 | Giữ đúng sự kiện nguồn; không bịa; phân biệt xác minh/chưa | Có `uncertain_facts`, `unresolved_identity`; không fact-check độc lập [V] | CP06 | AC07: mỗi variant tham chiếu `fact_ids` của canonical story; QC từ chối variant chứa thực thể/số liệu không có trong tập facts; nhãn "chưa xác minh" được giữ. Không tuyên bố fact-check độc lập. |
| CR08 | QC tự động mọi variant | Có QC caption/ảnh cho 1 bài (`caption-quality.ts`) | CP06 | AC08: mỗi variant có bản ghi QC (rule, kết quả, mã lý do); variant fail không vào hàng đợi; regenerate có giới hạn lần/ngân sách. |
| CR09 | Auto: gửi variant QC-pass không cần duyệt; Semi: duyệt đúng snapshot; Off: dừng an toàn; không tự bật kênh mới | Có ở cấp project/đích đơn | CP08 | AC09: 3 mode × {pass, fail, stop giữa chừng} test pass; kênh mới tạo có `enabled=false`; Semi approval ràng buộc `(variant_id, version, destination_id)`; chuyển Auto→Semi: variant chưa được duyệt **không** gửi qua snapshot cũ (test); sau khi worker quan sát stop không có lần gửi *mới* nào (giới hạn thử được ở `SYSTEM_ARCHITECTURE.md` §8; yêu cầu in-flight đã rời đi được đối soát, không tuyên bố 0 lời gọi tuyệt đối). |
| CR10 | Theo dõi/dedup/cô lập lỗi theo kênh | Dedup theo project | CP07, CP08 | AC10: unique `(hub_id, canonical_story_id, channel_id)` cho định danh giao logic — variant revision mới **không** cho phép lần gửi thành công thứ hai cùng kênh; đăng lại chỉ qua thao tác repost được uỷ quyền riêng; 1 kênh lỗi (mock 5xx/401) không đổi trạng thái kênh khác; test chaos. |
| CR11 | Ưu tiên ảnh từ RSS | Có (`imageUrl` rồi fallback) | CP06 | AC11: thứ tự nguồn ảnh được ghi trong evidence (`source_kind`). |
| CR12 | Fallback ảnh bài gốc | Có (`og:image`/lead) | CP06 | AC12: tương tự; giữ giới hạn SSRF/size/MIME hiện có. |
| CR13 | Fallback tìm ảnh Internet chỉ sau RSS và ảnh bài gốc, và chỉ khi cả hai thiếu/không đạt; nguồn uy tín, quyền sử dụng phù hợp; không stock không liên quan | **Chưa có** trong `main` (CP00 không triển khai) | **CP06** (đã được Owner duyệt; triển khai chỉ khi Owner duyệt milestone CP06) | AC13: (a) **triển khai ở CP06, không phải CP00**; (b) cổng bắt buộc: allow-list nguồn uy tín, provenance (URL, thời điểm, giấy phép/điều khoản) ghi vào evidence, độ liên quan tới đúng story (thực thể/sự kiện), SSRF/size/MIME giống IPL, QC; (c) không ảnh AI, không dịch vụ ảnh AI trả phí, không stock không liên quan; (d) không đạt → skip có mã lý do. Test **dương**: RSS và ảnh bài gốc đều thiếu + ứng viên hợp lệ từ nguồn allow-list → asset hợp lệ với `source_kind=search`. Test **âm**: (1) RSS hoặc ảnh bài gốc hợp lệ → *không* gọi tìm kiếm; (2) host ngoài allow-list / IP riêng / redirect sang nội bộ → từ chối; (3) MIME sai, quá lớn, quá nhỏ → từ chối; (4) thiếu provenance/quyền sử dụng → từ chối; (5) ảnh không liên quan thực thể (stock) → từ chối; (6) ảnh của story A dùng cho story B → từ chối; (7) không có ứng viên → skip, không đăng text-only. Mọi test dùng fetch/search giả, 0 lời gọi thật. |
| CR14 | Không sinh ảnh AI | Đúng [V] | Mọi | AC14: test tĩnh/CI: không import/gọi API tạo ảnh; evidence `source_kind` ∈ {rss, article, search (CP06, chỉ khi CR13 qua cổng)}. |
| CR15 | 1 asset dùng chung cho các variant cùng canonical story; resize khi cần; không N bản sao; bind evidence; chặn dùng lại chéo story | 1 ảnh/(post,version) | CP06 | AC15: số hàng asset gốc = 1/story; variant tham chiếu `asset_id`; derivative (resize) tính theo kích thước nền tảng, cache theo `(asset_id, spec)`; test: dùng asset của story A cho story B bị từ chối. |
| CR16 | Chi phí xử lý ảnh bằng AI mục tiêu = 0 (không phải 0 tổng chi phí hạ tầng/mạng) | Đường RSS/bài gốc không dùng AI cho ảnh [V]; fallback Internet (CP06) phải giữ 0 AI ảnh | CP06, CP09, CP10 | AC16: đồng hồ chi phí AI tách `image_ai_calls = 0` trong telemetry; dashboard chỉ hiển thị giá trị đo thật, thiếu = "unknown". |

## 5. Yêu cầu phi chức năng
- **Bảo mật:** mã hoá credential, least privilege per kênh, health-check **không gửi bài**, SSRF/size/MIME cho mọi tải ảnh; log chỉ mã an toàn.
- **Độ tin cậy:** định danh giao hàng logic ổn định theo `(hub, story, channel)` xuyên qua mọi revision variant; outcome không xác định không retry mù (hiện hữu: `next_attempt_at=NULL` cho `delivery_unconfirmed`, CP07 thêm `outcome_unknown` + đối soát); DLQ.
- **Hiệu năng:** phân trang server, truy vấn có index, tối ưu ảnh; không N+1 trên danh sách kênh.
- **Quan sát:** unknown ≠ zero; mọi KPI trên UI là số đo thật.
- **UX:** Premium Sports SaaS, Light/Dark/System, responsive, a11y (xem `DESIGN_SYSTEM.md`).
- **Chi phí:** công thức & kịch bản ở `SCALING_STRATEGY.md`; không giả định giá.

## 6. Ngoài phạm vi (đóng băng)
Content Studio, AI Agent; lịch đăng (calendar) mới; media library mới; AI copilot; engine nội dung cho nền tảng/HUB khác; sinh ảnh AI; kiểm chứng giấy phép ảnh độc lập; fact-check độc lập.

## 7. Câu hỏi/quyết định mở
Xem `CP00_AUDIT_AND_DECISIONS.md` §4–§6 và `SYSTEM_ARCHITECTURE.md` §12.

## 8. Owner clarification — Auto Publish và Semi Publish (bắt buộc)
Cả hai mode dùng chung RSS, snapshot N kênh đủ điều kiện được chọn, N variant riêng có ảnh hợp lệ và emoji ngữ cảnh (CR05), profile, QC, quota và delivery queue. Auto tự gửi variant đạt QC; Semi tạo yêu cầu duyệt riêng cho mỗi variant revision bất biến + destination đạt QC, cho phép duyệt/từ chối từng bài hoặc duyệt hàng loạt có xác nhận rõ phạm vi (theo platform/brand hoặc toàn bộ tập được chọn), duyệt một phần và chỉnh sửa tạo revision mới cần duyệt lại. Chỉ gửi đúng snapshot đã duyệt và vẫn đạt gate hiện hành. Off dừng cả hai. AC03/AC09/AC10 áp dụng cùng workload cho Auto và Semi; không giới hạn Semi về một kênh. QC fail được giữ lý do, không tự gửi.
