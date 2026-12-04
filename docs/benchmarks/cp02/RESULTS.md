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


---

## Lần đo lại v2 (remediation, cùng fixture 12k + cùng ngưỡng; ngưỡng KHÔNG đổi)

**Môi trường lần đo v2:** GitHub Actions runner, PostgreSQL 18.7 cục bộ qua socket Unix (cluster tạm do `scripts/cp02-bench.sh` tạo/xoá), `shared_buffers=128MB`, `work_mem=4MB`, 14.000 hàng `sports_news_items` (12.000 trong workspace đo, ~209 MB bảng), `EXPLAIN (ANALYZE, BUFFERS)` dưới role `authenticated` (RLS áp dụng), 3 lần làm nóng + 20 lần đo. Thô: `raw-v2-workspace-scope.json`, `raw-v2-project-scope.json`. **Lưu ý biến thiên:** lần chạy này nhanh hơn lần v1 trên cùng truy vấn (v1 workspace-scope Seq Scan ≈ 62–77 ms, v2 ≈ 40–47 ms) do máy/runner khác; chỉ so sánh các cột TRONG CÙNG lần chạy v2.

**Thay đổi truy vấn (không đổi schema):** `listNewsroom` thêm `project_id = <project Football HUB đã cấu hình>` (từ `sportsControlTarget`, chỉ khi cấu hình có), để Postgres dùng index hiện có `sports_news_items_project_recent (project_id, created_at desc)`.

| Truy vấn | Ngưỡng median/p95 (ms) | v1: workspace-scope, schema hiện tại | **v2: project-scope, schema hiện tại** | v2 + index đề xuất (chưa migrate) |
|---|---|---|---|---|
| page1_newest | 20 / 50 | 41.86 / 42.28 ❌ | 0.56 / 0.6 ✅ | 0.54 / 0.57 ✅ |
| deep_offset_4975 | 50 / 100 | 47.17 / 57.88 ✅ | 43.72 / 44.62 ✅ | 42.75 / 43.17 ✅ |
| filter_score_7_9 | 50 / 100 | 40.34 / 47.64 ✅ | 36.95 / 37.62 ✅ | 36.85 / 38.33 ✅ |
| filter_date_1day_dubai | 50 / 100 | 1.19 / 1.29 ✅ | 0.57 / 0.59 ✅ | 0.56 / 0.62 ✅ |
| filter_source_tuoitre | 50 / 100 | 39.56 / 40.08 ✅ | 0.86 / 0.87 ✅ | 0.83 / 0.85 ✅ |
| search_title_ilike | 100 / 200 | 50.27 / 50.67 ✅ | 46.47 / 47.6 ✅ | 46.19 / 47.33 ✅ |
| sort_score_page1 | 20 / 50 | 42.42 / 42.86 ❌ | 38.95 / 40.07 ❌ | 0.6 / 0.62 ✅ |
| filter_status_pending | 50 / 100 | 2.74 / 2.79 ✅ | 2.46 / 2.61 ✅ | 2.48 / 2.5 ✅ |
| filter_status_sent | 50 / 100 | 28.33 / 28.64 ✅ | 26.67 / 27.13 ✅ | 26.93 / 31.25 ✅ |
| batch_requests_by_post | (batch, không ngưỡng riêng) | 41.53 / 42.22 | 42.22 / 60.81 | 0.69 / 0.72 |
| batch_deliveries_by_post | (batch, không ngưỡng riêng) | 41.07 / 41.56 | 41.12 / 41.54 | 0.66 / 0.68 |
| batch_matches_by_event_key | (batch, không ngưỡng riêng) | 13.68 / 13.82 | 13.76 / 14.16 | 0.9 / 0.92 |
| batch_matches_by_source_url | (batch, không ngưỡng riêng) | 40.88 / 50.54 | 41.33 / 41.94 | 0.61 / 0.64 |

### Kết luận v2 (trung thực)
- Với schema hiện tại, thêm `project_id` đưa trang 1 mới nhất từ Seq Scan ≈ 42 ms xuống ≈ 0,6 ms (Index Scan), lọc ngày/nguồn ≈ 0,6–0,9 ms. Trang sâu (offset 4.975), lọc điểm, tìm kiếm ILIKE vẫn quét ~11k hàng (Bitmap Heap Scan): ≈ 44 / 37 / 46 ms — **nằm trong ngưỡng đã ghi trước (50/100, 50/100, 100/200) trong lần đo này**, nhưng biên độ hẹp (deep offset ≈ 88 % ngưỡng median) và không có cải thiện đáng kể so với workspace-scope (47 / 40 / 50 ms): đây là do biến thiên máy chứ không phải do truy vấn mới. Lọc trạng thái pending ≈ 2,5 ms; "sent" ≈ 27 ms (trong ngưỡng).
- **Vẫn KHÔNG đạt với schema hiện tại:** `sort_score_page1` (sắp xếp theo điểm, trang 1) ≈ 39 ms median > ngưỡng 20 ms. Cần index `(workspace_id|project_id, score desc, …)` — với index đề xuất `sports_news_items_ws_score` còn ≈ 0,6 ms. **Phụ thuộc index (BLOCKER riêng, chưa migrate).**
- Các truy vấn batch (`content_publish_requests` / `publish_deliveries` theo `post_id`, `sports_news_event_matches` theo `source_url`/`matched_event_key`) vẫn Seq Scan ≈ 41–42 ms mỗi truy vấn khi không có index đề xuất (chạy song song; không có ngưỡng riêng) và ≈ 0,6–0,9 ms khi có index. Không có cách nào trong schema hiện tại để dùng index cho các tra cứu này (index duy nhất hiện có là partial theo `(post_id, destination_id)` chỉ cho pending/approved, không phủ rejected/cancelled/mọi trạng thái).
- Trang sâu/lọc điểm/ILIKE ở Production lớn hơn 12k hàng sẽ tăng tuyến tính; index đề xuất không giúp chúng (planner vẫn Bitmap/Seq). Giữ giới hạn trang ≤ 200 (offset ≤ 5.000); keyset pagination là follow-up cần quyết định sản phẩm.
- Đo **thực tế PostgREST** (không chỉ SQL) chưa có timing: Supabase local chạy được, nhưng chỉ kiểm tính đúng (test tích hợp `tests/integration/newsroom.integration.test.ts`, 18 test), không đo thời gian end-to-end.
