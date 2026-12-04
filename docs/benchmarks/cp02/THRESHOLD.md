# CP02 — Ngưỡng thời gian đề xuất (ghi TRƯỚC khi đo)

Roadmap CP02 yêu cầu "danh sách 10k hàng phân trang ≤ ngưỡng đặt ở QC" nhưng không nêu số. Đề xuất dưới đây được ghi và commit **trước** lần đo đầu tiên; Reviewer/Owner có thể điều chỉnh.

**Phạm vi đo:** thời gian thực thi phía Postgres (`EXPLAIN (ANALYZE, BUFFERS)` → "Execution Time") của truy vấn trang chính `listNewsroom` (25 + 1 hàng, không chọn `image_base64`) trên bảng `sports_news_items` có ≥ 10.000 hàng tổng hợp trong 1 workspace, DB tạm cục bộ (không mạng, không PostgREST/RLS overhead).

| Kịch bản | Ngưỡng (median của 20 lần chạy nóng) | Ngưỡng p95 |
|---|---|---|
| Trang 1, mới nhất, không lọc | ≤ 20 ms | ≤ 50 ms |
| Trang sâu (offset 4.975), mới nhất | ≤ 50 ms | ≤ 100 ms |
| Lọc điểm / ngày / nguồn | ≤ 50 ms | ≤ 100 ms |
| Tìm kiếm văn bản (ILIKE, chưa có index trigram) | ≤ 100 ms | ≤ 200 ms |

**Lý do:** ngân sách render server-side cho một trang quản trị ~300–500 ms gồm round-trip Supabase (RTT + PostgREST + RLS) và các truy vấn batch; phần thực thi SQL thuần nên chiếm ≲ 10–20 % (≤ 50 ms) để còn dư cho mạng. Phép đo cục bộ **không** bao gồm RTT mạng/PostgREST/RLS nên chỉ là cận dưới; không dùng để tuyên bố thời gian end-to-end trên Production.

**Tiêu chí kèm theo (không phải thời gian):** danh sách không đọc `image_base64`; số truy vấn mỗi trang cố định (1 truy vấn trang + tối đa 4 truy vấn batch, không phụ thuộc số hàng); thumbnail ≤ ~10 KB mỗi ảnh.
Kết quả thực tế: xem `RESULTS.md` cùng thư mục.
