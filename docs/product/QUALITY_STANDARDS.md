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
| CP05 | resolver kế thừa (property test: mandatory thắng) | revision bất biến | golden profile | chính sách chưa xác minh bị gắn cờ |
| CP06 | LLM giả: variant khác biệt, emoji, facts-only QC, ngân sách token | unique `(story,channel)`, asset 1/story, chặn chéo story | snapshot QC | không gọi API ảnh sinh; 0 AI cho ảnh |
| CP07 | backoff/jitter, phân loại outcome | claim song song không trùng (`SKIP LOCKED`), lease hết hạn, `outcome_unknown` không resend | benchmark worker với MockPublisher | fair scheduling, rate-limit |
| CP08 | mode × stop × quota | quota đồng thời không vượt; stop chặn lời gọi ngoài | hồi quy toàn bộ `tests/db/9x`, `worker-*.test.ts` | giữ hành vi 1 kênh FN12 |
| CP09 | tổng hợp, unknown≠0 | RPC analytics + RLS | e2e dashboard | không KPI bịa |
| CP10 | — | chaos/failover tạm | mô phỏng 1/10/90/250/500 | báo cáo đo thật hoặc "chưa đo" |

## 4. QC nội dung (mỗi variant)
Checklist tự động (bản ghi kết quả + mã lý do): (1) facts ⊆ canonical facts; (2) không thực thể/số liệu lạ; (3) đúng profile revision và rule `mandatory`; (4) độ dài/định dạng theo nền tảng (Telegram caption 1024 khi có ảnh; Discord 2000 và không mass-mention [V trong `social.ts`]); (5) emoji theo ngữ cảnh, xung đột → compliance thắng; (6) khác biệt có ý nghĩa so với variant anh em (không thay từ bề mặt); (7) ảnh hợp lệ + evidence khớp; (8) không trùng đã gửi cho kênh đó.

## 5. Báo cáo kết quả
Mỗi PR báo bằng tiếng Việt: base/head SHA, danh sách file, kết quả check thực tế, giới hạn/blocker; không tuyên bố đạt khi chưa chạy.

## 6. Giới hạn đã biết của CP00
Không truy cập DB live, không xác minh chính sách nền tảng trực tuyến, không đo hiệu năng; mọi mục đó được đánh dấu [U] ở các tài liệu liên quan.
