# ContentPilot AI 2.0 — Tiêu chuẩn chất lượng & kế hoạch kiểm thử (CP00)

## 1. Cổng chất lượng chung (mọi milestone)
- `npm run check` (lint + typecheck + unit + build) xanh trước mỗi commit [V: `package.json`, CI].
- `npm run test:db` (migration + RLS trên Postgres tạm, `scripts/test-db.sh`) khi có migration/RLS/RPC. Không chạy trên project thật.
- e2e `BASE_URL=… npm run test:e2e*` khi đổi UI, trên môi trường được Owner cho phép.
- **Không làm yếu test hiện có**; không xoá test để qua cổng. Thay đổi test chỉ để phản ánh yêu cầu mới, có giải thích.
- Test double (LLM, publisher, clock) chỉ trong unit/integration test; **không gửi tin thật, không gọi API trả phí** trong CI.
- Review độc lập (ChatGPT QC) theo head SHA; Owner phê duyệt trước merge/release; không auto-merge.

## 2. Công cụ publisher an toàn
- `MockPublisher` (đếm lời gọi, mô phỏng 2xx/429/401/5xx/timeout/"đã nhận nhưng mất phản hồi") và chế độ **dry-run** (render + validate, không `fetch`). Adapter thật chỉ chạy trong test với `fetch` bị stub (mẫu hiện có `src/lib/publishing/publishing.test.ts`).
- Mỗi test gửi phải khẳng định số lời gọi ngoài (0 khi Off/stop/disabled).

## 3. Kế hoạch kiểm thử theo milestone

| MS | Unit | DB/RLS/concurrency | Integration/e2e | Tiêu chí đặc thù |
|---|---|---|---|---|
| CP00 | — (docs) | — | Kiểm liên kết/đường dẫn trích dẫn; `git diff --stat` chỉ `docs/**`,`README.md` | Không đổi code/config/workflow/migration |
| CP01 | resolver workspace mặc định, `safeRedirectPath` | RLS: user A không thấy HUB B | e2e: 0/1/n workspace, light/dark/mobile | không lộ dữ liệu chéo |
| CP02 | query builder filter/phân trang | index/EXPLAIN trên 10k+ hàng tổng hợp | e2e danh sách/thumbnail | thumbnail từ asset thật; Dubai TZ |
| CP03 | zod HUB | HUB mới inert; archive; cô lập | e2e Settings | không kế thừa credential/auto |
| CP04 | validate target, mã hoá/giải mã credential | RLS credential (client không đọc được); bulk | health-check mock (0 lần gửi tin) | thêm kênh không đổi ENV |
| CP05 | resolver kế thừa (property test: mandatory editorial thắng khi còn bật; system rule luôn thắng; Owner tắt/khôi phục; Admin không bypass) | revision bất biến | golden profile | chính sách chưa xác minh bị gắn cờ |
| CP06 | LLM giả: variant khác biệt, emoji, facts-only QC, ngân sách token (đặt chỗ nguyên tử); chuỗi ảnh theo A1 (RSS → bài gốc → skip; fetch giả): **dương** — RSS hợp lệ dùng RSS, RSS thiếu thì dùng ảnh bài gốc; **âm** — cả hai thiếu → skip `no_valid_image` và **0 lời gọi search**, host ngoài allow-list/IP riêng/redirect nội bộ, MIME/size sai, thiếu quyền sử dụng, ảnh story khác → từ chối/skip | unique `(hub,story,channel)`, asset 1/story, chặn chéo story, derivative hash/spec | snapshot QC | không gọi API ảnh sinh; 0 AI cho ảnh; không dịch vụ ảnh AI trả phí; không có search ảnh (A1, Owner A1 (#117, comment 7615464238, 2026-12-11)) |
| CP07 | backoff/jitter, phân loại outcome | claim song song không trùng (`SKIP LOCKED`), generation job lease/recover, lease hết hạn, `outcome_unknown` không resend, variant revision mới không gửi lần 2 cùng `(story,channel)` | benchmark worker với MockPublisher | fair scheduling, rate-limit |
| CP08 | mode × stop × quota; Auto→Semi không gửi variant chưa duyệt | quota reserve/consume/release đồng thời không vượt và không đếm đôi; sau khi worker quan sát stop không có lần gửi mới; stop kênh/nhóm không đổi mode HUB; cuộc gọi in-flight đối soát | hồi quy toàn bộ `tests/db/9x`, `worker-*.test.ts` | giữ hành vi 1 kênh FN12 |
| CP09 | tổng hợp, unknown≠0 | RPC analytics + RLS | e2e dashboard | không KPI bịa |
| CP10 | — | chaos/failover tạm | mô phỏng 1/10/90/250/500 | báo cáo đo thật hoặc "chưa đo" |

## 4. QC nội dung (mỗi variant)
Checklist tự động (bản ghi kết quả + mã lý do): (1) facts ⊆ canonical facts; (2) không thực thể/số liệu lạ; (3) đúng profile revision và rule `mandatory`; (4) độ dài/định dạng theo nền tảng (Telegram caption 1024 khi có ảnh; Discord 2000 và không mass-mention [V trong `social.ts`]); (5) emoji theo ngữ cảnh, xung đột → compliance thắng; (6) khác biệt có ý nghĩa so với variant anh em (không thay từ bề mặt); (7) ảnh hợp lệ + evidence khớp; (8) không trùng đã gửi cho kênh đó.

## 5. Báo cáo kết quả
Mỗi PR báo bằng tiếng Việt: base/head SHA, danh sách file, kết quả check thực tế, giới hạn/blocker; không tuyên bố đạt khi chưa chạy.

## 6. Giới hạn đã biết của CP00
Không truy cập DB live, không xác minh chính sách nền tảng trực tuyến (không có truy cập mạng; việc xác minh hoãn sang CP04/CP05), không đo hiệu năng; mọi mục đó được đánh dấu [U] ở các tài liệu liên quan.

## 7. Acceptance bổ sung — Auto/Semi parity
Mock N=1/10/90/250/500: cùng snapshot và dữ kiện tạo N variant mục tiêu trong cả Auto/Semi (QC fail/thiếu quota có trạng thái rõ). Auto chỉ gửi QC-pass; Semi không gửi trước duyệt, chỉ gửi tập revision/destination đã duyệt còn hợp lệ. Test duyệt một phần, bulk theo platform/brand có xác nhận, reject, edit làm mất duyệt cũ, version conflict, image gate, channel disabled, stop, Auto→Semi, concurrent approvals và duplicate delivery. Đo cả hai mode độc lập; không gửi thật.
