# CP02 — Đề xuất schema/index (BLOCKER cho hiệu năng; tách riêng)

Code CP02 **chạy đúng trên schema hiện tại** (không phụ thuộc migration), nhưng chưa đạt ngưỡng thời gian ở 10k+ hàng nếu không có index. Không có migration nào được thêm vào `supabase/migrations`, không chạm Production.

Đề xuất (additive, `docs/benchmarks/cp02/proposal.sql`): 2 index cho `sports_news_items` theo `(workspace_id, created_at|score desc, …, project_id, source_url)`, 2 index cho `sports_news_event_matches`, 1 index mỗi cho `content_publish_requests(post_id)` và `publish_deliveries(post_id)`.
Rủi ro: tăng dung lượng/ghi nhẹ; tạo index trên bảng Production nên dùng `create index concurrently` ngoài transaction. Rollback: `drop index`. Cần Owner duyệt + migration riêng + test DB trước khi áp dụng.
Chưa đề xuất: cột thumbnail lưu sẵn (tránh đọc ảnh gốc lần đầu), `pg_trgm` cho tìm kiếm, keyset pagination.

## Cập nhật remediation (v2)
- Đã làm **trong schema hiện tại** (không migration): `listNewsroom` lọc thêm `project_id` (project Football HUB đã cấu hình) để dùng index hiện có `sports_news_items_project_recent`. Trang 1/lọc ngày/lọc nguồn: Seq Scan ≈ 40 ms → ≈ 0,6–0,9 ms (xem `RESULTS.md`, phần v2).
- **Phụ thuộc index còn lại (không tránh được, chưa migrate, cần Owner duyệt):**
  1. `sports_news_items (workspace_id|project_id, score desc, created_at desc, project_id desc, source_url desc)` — sắp xếp theo điểm trang 1 (≈ 39 ms > ngưỡng 20 ms nếu thiếu).
  2. `content_publish_requests (post_id)` và `publish_deliveries (post_id)` — 2 truy vấn batch trạng thái xuất bản (Seq Scan ≈ 41 ms mỗi truy vấn nếu thiếu).
  3. `sports_news_event_matches (workspace_id, source_url)` và `(workspace_id, matched_event_key) where matched_event_key is not null` — 2 truy vấn batch lịch sử trùng (≈ 14–41 ms nếu thiếu).
- Không có migration nào trong PR này; không chạm Production.
