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


---

## Cập nhật theo quyết định Owner (scope reset 2026-12-04) — ghi TRƯỚC khi đo v4

Phạm vi sản phẩm thu hẹp (xem `docs/product/PRODUCT_ROADMAP.md` CP02): bỏ sắp xếp theo điểm, lọc khoảng điểm và nhảy trang offset sâu; thêm cửa sổ 7/30 ngày + keyset cursor. **Ngưỡng KHÔNG nới.** Bảng ngưỡng v1 ở trên được giữ làm lịch sử; áp dụng cho v4:

| Kịch bản v4 (còn lại sau scope reset) | median (20 lần nóng) | p95 | Ghi chú |
|---|---|---|---|
| Trang 1 mặc định (7 ngày, mới nhất) | ≤ 20 ms | ≤ 50 ms | giữ nguyên ngưỡng "trang 1" |
| Trang kế tiếp bằng keyset cursor (cũ hơn), cửa sổ 7 ngày và 30 ngày | ≤ 20 ms | ≤ 50 ms | cùng ngưỡng trang 1 (cursor là điều kiện index, không offset) |
| Trang trước (mới hơn) bằng cursor | ≤ 20 ms | ≤ 50 ms | |
| Lọc nguồn / khoảng ngày ≤ 30 ngày | ≤ 50 ms | ≤ 100 ms | ngưỡng "lọc ngày/nguồn" giữ nguyên |
| Lọc trạng thái xuất bản (pending/sent…) trong cửa sổ | ≤ 50 ms | ≤ 100 ms | ngưỡng lọc giữ nguyên |
| Tìm kiếm văn bản (ILIKE) trong cửa sổ 7 / 30 ngày | ≤ 100 ms | ≤ 200 ms | ngưỡng tìm kiếm giữ nguyên |

Các kịch bản **bị loại khỏi sản phẩm** (`deep_offset_4975`, `filter_score_*`, `sort_score_*`): không còn là đường được hỗ trợ nên không còn ngưỡng; số đo lịch sử ở `RESULTS.md` giữ nguyên, không xoá. Không điều tra lại các tính năng đã bỏ; đề xuất index trước đây được hoãn (không cần cho phạm vi mới).

**Phương pháp v4:** cùng fixture 12k (`seed.sql`), thêm biến thể **mật độ cao** (12k hàng trong ~25 ngày ⇒ cửa sổ 30 ngày chứa toàn bộ 12k); đo bằng PostgREST thật qua `listNewsroom`-equivalent requests (page + batch song song), PG17 (khớp Production) và SQL EXPLAIN; 3 lần làm nóng + 20 lần đo; median/p95; schema hiện tại, không index mới. Nếu một ngưỡng không đạt, báo cáo đúng số, không nới.
