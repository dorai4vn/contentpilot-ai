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

## Cập nhật v3 (thay thế đề xuất 6 index ở trên)
Đo lại với ID literal cho thấy **4 index cho truy vấn batch không cần** (batch 0,7–2,4 ms không index; số ≈ 41 ms trước đây là chi phí RLS của subquery đo, không phải thiếu index). Chỉ còn **1 index additive** cho sắp xếp theo điểm — `proposal-min.sql`:
`create index sports_news_items_project_score on public.sports_news_items (project_id, score desc, created_at desc, source_url desc);`

- **Chứng minh cục bộ:** trang 1 theo điểm 62 → 1,5 ms (PostgREST thật PG17), 55,7 → 0,58 ms (SQL PG17), 57,3 → 0,81 ms (SQL PG18); kết quả đồng nhất 5 offset (RESULTS v3). `listNewsroom` đã lọc `project_id`, nên index theo `project_id` dẫn đầu khớp; khi không cấu hình project (fallback theo workspace) index này **không** giúp.
- **Khoá/ghi:** `CREATE INDEX` thường giữ SHARE lock (chặn INSERT/UPDATE `sports_news_items` của worker) trong thời gian build — ≈ 21 ms ở 12k hàng, tăng ~tuyến tính theo số hàng (ngoại suy, chưa đo). Production lớn: dùng `CREATE INDEX CONCURRENTLY` **ngoài transaction** (không chặn ghi, build lâu hơn, có thể để lại index INVALID nếu lỗi → `drop index` rồi chạy lại). Mỗi INSERT/UPDATE `score` thêm 1 entry index (nhẹ).
- **Dung lượng:** ≈ 109 B/hàng (1,3 MB/12k hàng; ngoại suy 1M hàng ≈ 110 MB, chưa đo).
- **Rollback:** `drop index public.sports_news_items_project_score;` (tức thì, mã ứng dụng không phụ thuộc vào index → không cần rollback mã).
- **Mã ứng dụng không phụ thuộc migration**: có thể phát hành mã CP02 trước, index sau; chỉ trang sắp xếp theo điểm chậm ≈ 60 ms (không sai kết quả) tới khi có index.

### Lựa chọn cho Owner
1. **Duyệt migration 1 index** (khuyến nghị): PR/migration riêng + test DB, áp dụng bằng `CONCURRENTLY` ngoài giờ cao điểm. Đạt ngưỡng score page 1.
2. **Phát hành CP02 không index**, ghi nhận ngoại lệ: sort theo điểm ≈ 60–70 ms (< 100 ms ngưỡng "lọc/ILIKE" nhưng > 20/50 ms của trang 1); không đổi kết quả.
3. **Tạm ẩn sắp xếp theo điểm** cho tới khi có index — cần Owner duyệt vì thay đổi phạm vi (tôi không tự làm).
Không có lựa chọn nào đổi RLS (không làm: ảnh hưởng bảo mật). `deep_offset`/`filter_score` ≈ 53–66 ms ở bench SQL cần quyết định sản phẩm riêng (keyset).
