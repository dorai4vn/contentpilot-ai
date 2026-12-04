# CP02 — Đề xuất schema/index (BLOCKER cho hiệu năng; tách riêng)

Code CP02 **chạy đúng trên schema hiện tại** (không phụ thuộc migration), nhưng chưa đạt ngưỡng thời gian ở 10k+ hàng nếu không có index. Không có migration nào được thêm vào `supabase/migrations`, không chạm Production.

Đề xuất (additive, `docs/benchmarks/cp02/proposal.sql`): 2 index cho `sports_news_items` theo `(workspace_id, created_at|score desc, …, project_id, source_url)`, 2 index cho `sports_news_event_matches`, 1 index mỗi cho `content_publish_requests(post_id)` và `publish_deliveries(post_id)`.
Rủi ro: tăng dung lượng/ghi nhẹ; tạo index trên bảng Production nên dùng `create index concurrently` ngoài transaction. Rollback: `drop index`. Cần Owner duyệt + migration riêng + test DB trước khi áp dụng.
Chưa đề xuất: cột thumbnail lưu sẵn (tránh đọc ảnh gốc lần đầu), `pg_trgm` cho tìm kiếm, keyset pagination.
