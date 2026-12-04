# CP02 — Kết quả benchmark thực tế (DB tạm)

**Môi trường:** GitHub Actions runner (Linux, 4 vCPU, ~16 GB RAM), PostgreSQL 18.7 cục bộ qua socket Unix (cluster tạm do `scripts/cp02-bench.sh` tạo/xoá), `shared_buffers`/`work_mem` mặc định. Migration thật của repo (đến `20261201090000`) + shim Supabase `tests/db/00_supabase_shim.sql`. Dữ liệu tổng hợp: **12.000 hàng `sports_news_items`** trong workspace đo (+2.000 hàng tenant khác), 7.200 hàng có ảnh gốc ~24 KB (nằm trong TOAST; production cho phép tới 2 MB), ~4.800 request/delivery, 4.000 quyết định dedup. Truy vấn chạy bằng `EXPLAIN (ANALYZE, BUFFERS)` dưới role `authenticated` (RLS áp dụng). 3 lần chạy làm nóng + 20 lần đo mỗi truy vấn. Thô: `raw.json`. Ngưỡng ghi trước khi đo: `THRESHOLD.md`.

**Giới hạn:** SQL tương đương (không phải PostgREST thật); không có RTT mạng, PostgREST hay Supabase thật; một máy, cache nóng; seed ngẫu nhiên không phản ánh phân bố Production. Đây là cận dưới, **không** là thời gian end-to-end.

| Truy vấn | Ngưỡng median/p95 (ms) | Hiện tại: median / p95 | Plan hiện tại | Kết quả | Có index đề xuất: median / p95 | Plan đề xuất | Kết quả |
|---|---|---|---|---|---|---|---|
| page1_newest | 20 / 50 | 65.66 / 65.88 | Seq Scan | KHÔNG ĐẠT | 0.84 / 0.87 | Index Scan on sports_news_items_ws_recent | ĐẠT |
| deep_offset_4975 | 50 / 100 | 73.6 / 74.27 | Seq Scan | KHÔNG ĐẠT | 73.45 / 74.27 | Seq Scan | KHÔNG ĐẠT |
| filter_score_7_9 | 50 / 100 | 62.62 / 63.44 | Seq Scan | KHÔNG ĐẠT | 62.57 / 64.11 | Seq Scan | KHÔNG ĐẠT |
| filter_date_1day_dubai | 50 / 100 | 1.9 / 1.96 | Index Scan on sports_news_items_project_recent | ĐẠT | 0.84 / 0.87 | Index Scan on sports_news_items_ws_recent | ĐẠT |
| filter_source_tuoitre | 50 / 100 | 61.7 / 62.85 | Seq Scan | KHÔNG ĐẠT | 1.32 / 1.37 | Index Scan on sports_news_items_ws_recent | ĐẠT |
| search_title_ilike | 100 / 200 | 76.92 / 77.42 | Seq Scan | ĐẠT | 76.55 / 77.0 | Seq Scan | ĐẠT |
| sort_score_page1 | 20 / 50 | 66.54 / 67.5 | Seq Scan | KHÔNG ĐẠT | 0.9 / 1.43 | Index Scan on sports_news_items_ws_score | ĐẠT |
| filter_status_pending | 50 / 100 | 4.39 / 4.47 | Bitmap Heap Scan, Bitmap Index Scan on content_publish_requests_one_pending, Index Scan on content_posts_pkey, Index Scan on sports_news_items_post_id_key | ĐẠT | 4.37 / 4.67 | Bitmap Heap Scan, Bitmap Index Scan on content_publish_requests_one_pending, Index Scan on content_posts_pkey, Index Scan on sports_news_items_post_id_key | ĐẠT |
| filter_status_sent | 50 / 100 | 44.9 / 45.37 | Index Scan on content_posts_pkey, Index Scan on sports_news_items_post_id_key, Seq Scan | ĐẠT | 45.09 / 46.31 | Index Scan on content_posts_pkey, Index Scan on sports_news_items_post_id_key, Seq Scan | ĐẠT |
| batch_requests_by_post | (batch, không có ngưỡng riêng) | 64.51 / 65.39 | Seq Scan | — | 0.98 / 1.03 | Bitmap Heap Scan, Bitmap Index Scan on content_publish_requests_post_idx, Index Scan on sports_news_items_ws_recent | — |
| batch_deliveries_by_post | (batch, không có ngưỡng riêng) | 64.27 / 64.62 | Seq Scan | — | 0.94 / 0.98 | Bitmap Heap Scan, Bitmap Index Scan on publish_deliveries_post_idx, Index Scan on sports_news_items_ws_recent | — |
| batch_matches_by_event_key | (batch, không có ngưỡng riêng) | 21.69 / 21.84 | Bitmap Heap Scan, Bitmap Index Scan on sports_news_items_event_key, Seq Scan | — | 1.25 / 1.31 | Index Scan on sports_news_event_matches_ws_matched, Index Scan on sports_news_items_ws_recent | — |
| batch_matches_by_source_url | (batch, không có ngưỡng riêng) | 64.07 / 65.1 | Index Scan on sports_news_event_matches_project_id_source_url_decision_key, Seq Scan | — | 0.86 / 0.95 | Index Only Scan on sports_news_items_ws_recent, Index Scan on sports_news_event_matches_ws_source | — |

## Kết luận (trung thực)
- **Schema hiện tại KHÔNG đạt ngưỡng** cho trang chính: truy vấn lọc theo `workspace_id` không dùng được index duy nhất hiện có `(project_id, created_at desc)` nên Seq Scan (+ RLS từng hàng) ≈ 62–77 ms ở 12k hàng, và tăng tuyến tính theo số hàng. Các truy vấn batch theo `post_id` / `source_url` / `matched_event_key` cũng Seq Scan.
- **Với index đề xuất** (`proposal.sql`, **chưa nằm trong `supabase/migrations`**): trang 1, lọc ngày/nguồn, sắp xếp theo điểm và các truy vấn batch giảm còn ≈ 1 ms (dùng index).
- **Vẫn KHÔNG đạt ngưỡng đã ghi trước** ngay cả khi có index đề xuất: trang rất sâu (offset 4.975, ≈ 73 ms), lọc khoảng điểm (≈ 63 ms) và lọc trạng thái "Đã gửi" (≈ 45 ms, sát ngưỡng) — planner chọn Seq Scan. Tìm kiếm văn bản (ILIKE) ≈ 77 ms Seq Scan, nằm trong ngưỡng riêng (≤ 100 ms) nhưng tăng tuyến tính; cần `pg_trgm` nếu dữ liệu lớn hơn (chưa đề xuất/đo). Giảm thiểu hiện có trong code: trang tối đa 200 (offset ≤ 5.000). Hướng xử lý nếu cần: keyset pagination (follow-up, cần quyết định sản phẩm) hoặc index bổ sung `(workspace_id, score)`.
- Ảnh: danh sách không bao giờ chọn `image_base64` (chỉ cột sinh `has_image`). Thumbnail 96×96 do route `/api/sports-news/thumb/{postId}` sinh theo yêu cầu từ ảnh đã lưu. Đo một ảnh tổng hợp 3,6 MB → thumbnail **326 byte** (ảnh nhiễu quá đơn giản; ảnh thật thường ~2–5 KB, **chưa đo bằng ảnh thật**), ~39 ms CPU. **Lần đầu mỗi thumbnail vẫn đọc ảnh gốc của đúng 1 hàng** (không nằm trong query danh sách) rồi trình duyệt cache 24 h; lưu sẵn thumbnail là thay đổi schema → chỉ đề xuất, chưa làm.
