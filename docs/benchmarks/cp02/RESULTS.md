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


---

## v3 — khắc phục hiệu năng cuối (cùng fixture 12k, **cùng ngưỡng**, không migration)

**Môi trường:** GitHub Actions runner (4 vCPU Linux), Docker local. (a) **PostgREST thật** v12.2.12 + **PostgreSQL 17.12** (khớp Production) trong container tạm (`scripts/cp02-bench-http.sh`, JWT secret ngẫu nhiên, không dịch vụ ngoài); (b) SQL `EXPLAIN (ANALYZE)` dưới role `authenticated` trên PG 17.12 và PG 18.7 (`bench.py`). `shared_buffers=128MB`, `work_mem=4MB`, 12.000 hàng workspace đo (+2.000 tenant khác), heap 8,6 MB / tổng 216 MB (ảnh ~24 KB nằm TOAST). 3 lần làm nóng + 20 lần đo, median/p95. Thô: `v3/`. `page` = riêng truy vấn trang; `flow` = trang + 4 truy vấn batch song song (đúng `listNewsroom`). Lưu ý: runner khác lần v2 nên số tuyệt đối chậm hơn v2 (cùng truy vấn deep offset 44 ms → 66 ms); chỉ so sánh trong cùng lần chạy.

### Nguyên nhân thật (từ EXPLAIN BUFFERS, không phải heap/TOAST)
- Danh sách **không đọc TOAST** (không chọn `image_base64`; 923 trang heap ≈ 7 MB). Thời gian 55–65 ms **không** đến từ heap/ảnh.
- Nó đến từ **RLS `is_workspace_member(workspace_id)` chạy trên MỌI hàng của project (10.800 lần ≈ 5 µs/lần, ≈ 11.900 buffer hit)**. Postgres chạy điều kiện RLS **trước** mọi điều kiện người dùng không "leakproof": toán tử `numeric` (`score >= 9`) **không leakproof** (`pg_proc.proleakproof = false`; catalog PG17 không có hàm leakproof nào nhận `numeric`), `ILIKE` cũng không. Chỉ `uuid =`, `texteq`, so sánh `timestamptz` là leakproof → lọc `project_id`/`created_at` được đẩy trước RLS (vì thế trang "mới nhất" + lọc ngày dừng sớm ở index, ≈ 0,6 ms). Chạy cùng truy vấn không RLS: 9,5 ms.

### Các thí nghiệm bạn yêu cầu (kết quả thật)
1. **Bucket điểm (miền rời rạc):** schema chứng minh `score numeric(3,1) CHECK (0..10)` → 101 giá trị rời rạc, nên về lý thuyết duyệt được. **Nhưng không giảm chi phí:** vì RLS chạy trước `score = s`, mỗi lần thăm dò `score = s` / `score >= t` vẫn gọi hàm RLS trên toàn bộ ~10.800 hàng (đã đo: `score >= 9` → 1.482 hàng kết quả nhưng vẫn 10.800 lần RLS, 52 ms; `score >= 5`, `>= 8` cũng ≈ 53 ms). Thang ngưỡng k bước = k × ~55 ms ⇒ **tệ hơn** (nhiều round trip, chậm hơn hiện tại). Từ chối.
2. **Chiếu hẹp khoá trước rồi hydrate trang:** đo `select source_url,project_id` + cùng ORDER BY: 53,8–55,5 ms so với 55,8 ms cột đầy đủ (kế hoạch Bitmap Heap Scan + RLS 10.800 hàng như cũ). Không cải thiện, thêm 1 round trip. Từ chối.
3. **Tra cứu batch bằng index/FK hiện có + ID literal:** các truy vấn batch dùng subquery `array(select … from sports_news_items …)` ở v1/v2 **tự chịu ~40 ms RLS không liên quan** (đây là lỗi phương pháp đo của chính tôi, không phải thiếu index). Với ID literal của trang thật: `batch_requests` 0,9 ms, `batch_deliveries` 0,7 ms, `batch_matches_by_event_key` 1,5 ms, `by_source_url` 2,4 ms (PG17, schema hiện tại, Seq Scan trên bảng ≤ 5k hàng). **⇒ Rút lại phụ thuộc index cho 4 truy vấn batch (PROPOSAL cũ).** Qua PostgREST thật, 4 batch song song cộng ≈ 6 ms vào `flow`.
4. **Sắp xếp theo điểm không có lời giải đúng-tuyệt-đối không cần index:** top-K theo `score` cần xét mọi hàng; mọi hàng đều bị RLS gọi hàm (leakproof ở trên). Chia cửa sổ thời gian song song chỉ chia nhỏ cùng CPU (không giảm tổng, tăng round trip) → từ chối.

### Số liệu PostgREST thật, PG 17.12 — schema hiện tại (trước) vs **một** index đề xuất (sau; chưa migrate)
| Kịch bản | Ngưỡng median/p95 | Trước: page / flow (median / p95) | Sau: page / flow (median / p95) |
|---|---|---|---|
| page1_newest | 20 / 50 | 1,61 / 2,17 · 7,23 / 8,14 ✅ | 1,56 / 1,66 · 7,53 / 8,30 ✅ |
| **sort_score_page1** | **20 / 50** | **62,0 / 63,6 · 68,6 / 70,4 ❌** | **1,52 / 1,66 · 7,56 / 8,03 ✅** |
| sort_score_deep_offset_1000 | (không có ngưỡng riêng) | 65,6 / 66,1 · 72,0 / 72,4 | 7,13 / 7,31 · 13,2 / 13,8 |
| deep_offset_4975 | 50 / 100 | 30,2 / 69,4 · 36,9 / 76,4 ✅ (không ổn định, xem dưới) | 29,7 / 30,5 · 36,5 / 37,3 ✅ |
| filter_score_7_9 | 50 / 100 | 59,6 / 60,7 · 66,1 / 67,4 ❌ (median) | 1,77 / 2,05 · 8,08 / 9,05 ✅ (*) |
| filter_date_1day_dubai | 50 / 100 | 1,68 / 1,81 ✅ | 1,54 / 1,67 ✅ |
| filter_source_tuoitre | 50 / 100 | 2,12 / 2,25 ✅ | 2,19 / 2,28 ✅ |
| search_title_ilike | 100 / 200 | 68,7 / 69,9 ✅ | 2,56 / 2,76 ✅ (*) |
| filter_status_pending | 50 / 100 | 8,61 / 9,32 ✅ | 8,76 / 9,15 ✅ |
| filter_status_sent | 50 / 100 | 37,5 / 38,3 ✅ | 38,0 / 39,2 ✅ |

(*) Hai dòng này được planner chuyển sang quét theo index mới ở lần chạy này; **không dựa vào** đó (ở bench SQL `filter_score_7_9` vẫn ≈ 52 ms sau index; planner không ổn định giữa 2 kế hoạch). `deep_offset_4975` trước index có p95 69 ms vì planner luân phiên Bitmap+Sort (≈ 55–66 ms) và Index Scan (≈ 30 ms): median đạt nhưng p95/biên mỏng; bench SQL cùng runner cho 65–66 ms median (PG17 **và** PG18) — **vượt ngưỡng 50 ms** ở cách đo SQL này; index không giúp. Đây là chi phí RLS trên ~10.800 hàng, tăng tuyến tính theo kích thước project.

**SQL (EXPLAIN, `bench.py`, project-scope, literal ID) — sort_score_page1:** PG17 55,68 / 56,25 → **0,58 / 0,62 ms**; PG18 57,30 / 58,17 → **0,81 / 0,86 ms** (ngưỡng 20/50 ✅). Thô: `v3/raw-v3-pg17-sql.json`, `v3/raw-v3-pg18-sql.json`.

### Kết luận trung thực v3
- **Không có giải pháp đúng-tuyệt-đối, không-schema** đạt ngưỡng `sort_score_page1 ≤ 20/50 ms`: đã thử cả 3 hướng; nguyên nhân là RLS per-row (không leakproof với numeric). Ngưỡng **không** bị nới, sort theo điểm **không** bị bỏ.
- **Giải pháp tối thiểu (1 index, chưa migrate):** `proposal-min.sql` → `sports_news_items_project_score (project_id, score desc, created_at desc, source_url desc)`. 12k hàng: 1.312 kB (≈ 109 B/hàng, ngoại suy tuyến tính — **chưa đo** ở quy mô lớn hơn), tạo ≈ 21 ms. Kết quả trang giống hệt không-index (so md5 5 offset: 0, 25, 1000, 5000, 10775, nhiều hòa điểm) ⇒ thứ tự, tie-break, RLS, lọc không đổi.
- **Còn lại không đạt/sát ngưỡng ở cách đo SQL trên runner này, không có index đề xuất nào giải quyết:** `deep_offset_4975` (65 ms > 50), `filter_score_7_9` (≈ 53 ms > 50). Cần quyết định sản phẩm (keyset pagination / giới hạn trang sâu) hoặc đổi hàm RLS (thay đổi bảo mật — ngoài phạm vi, không làm).
- **Hạn chế:** không có Supabase thật/RTT mạng; PostgREST 12.2.12 (Production có thể khác phiên bản); PostgREST thật chỉ chạy với PG17 (PG18 chỉ bench SQL); một runner, cache nóng; seed ngẫu nhiên; ảnh gốc ~24 KB (Production tới 2 MB, không đọc ở danh sách; thumbnail route đọc 1 hàng, ≈ 0,8 ms với 24 KB). Chưa chạy lại `npm run check`/e2e vì **không có thay đổi mã ứng dụng** ở lần này (chỉ docs/benchmark).


---

## v4 — sau scope reset của Owner (2026-12-04): cửa sổ 7/30 ngày + keyset cursor, **ngưỡng giữ nguyên**, không migration

Phạm vi sản phẩm: xem `docs/product/PRODUCT_ROADMAP.md` (CP02) và phần "Cập nhật theo quyết định Owner" trong `THRESHOLD.md` (ghi và commit **trước** khi đo). Các kịch bản bị bỏ khỏi sản phẩm (`sort_score_*`, `filter_score_*`, `deep_offset_*`) **không** được đo lại; số đo lịch sử ở trên giữ nguyên, không xoá. Đề xuất index (`PROPOSAL.md`) **hoãn**, không cần cho phạm vi mới.

**Môi trường:** GitHub Actions runner (Linux 4 vCPU), Docker local; **PostgREST thật v12.2.12 + PostgreSQL 17.12** (khớp Production) trong container tạm (`scripts/cp02-bench-http.sh`, JWT secret ngẫu nhiên, role `authenticated` ⇒ RLS áp dụng); `shared_buffers=128MB`, `work_mem=4MB`; 12.000 hàng workspace đo (+2.000 tenant khác), heap 8,6 MB / tổng 216 MB (ảnh ~24 KB trong TOAST, không đọc ở danh sách); schema hiện tại, **không index mới**. 3 lần làm nóng + 20 lần đo, median/p95; `page` = truy vấn trang, `flow` = trang + các truy vấn batch song song (đúng `listNewsroom`). Thô: `v4/`. Hai phân bố: **thưa** (`SEED_STEP=7`: 7 phút/hàng ⇒ ~58 ngày; cửa sổ 7 ngày ≈ 1.300 hàng, 30 ngày ≈ 5.500 hàng của project) và **mật độ cao** (`SEED_STEP=3`: ~25 ngày ⇒ cửa sổ 30 ngày chứa **toàn bộ ~10.800 hàng của project**, 7 ngày ≈ 3.000).

### Kết quả (median / p95, ms; ngưỡng ở cột 2)
| Kịch bản | Ngưỡng | Thưa: page | Thưa: flow | Dày: page | Dày: flow | Kết quả |
|---|---|---|---|---|---|---|
| page1_7d (mặc định) | 20 / 50 | 1,63 / 1,94 | 7,07 / 7,69 | 1,64 / 2,14 | 7,2 / 8,01 | ✅ |
| page1_30d | 20 / 50 | 1,59 / 1,76 | 7,27 / 8,01 | 1,55 / 1,69 | 7,37 / 8,01 | ✅ |
| cursor_older_7d | 20 / 50 | 1,91 / 2,2 | 8,04 / 8,93 | 1,9 / 2,1 | 8,04 / 8,46 | ✅ |
| cursor_older_30d | 20 / 50 | 1,81 / 2,12 | 8,35 / 8,98 | 1,76 / 1,9 | 8,1 / 8,69 | ✅ |
| cursor_older_30d, cursor ở hàng #5000 | 20 / 50 | 1,8 / 1,88 | 7,97 / 8,28 | 1,76 / 1,89 | 8,01 / 8,66 | ✅ |
| cursor_newer_30d (Mới hơn), hàng #5000 | 20 / 50 | 2,01 / 2,22 | 7,83 / 8,63 | 2,06 / 2,18 | 8,3 / 9,0 | ✅ |
| filter_date_1day | 50 / 100 | 1,65 / 1,82 | 8,01 / 8,61 | 1,63 / 1,72 | 7,43 / 7,76 | ✅ |
| filter_range_30d | 50 / 100 | 1,52 / 1,65 | 7,17 / 8,18 | 1,5 / 1,62 | 7,24 / 8,08 | ✅ |
| filter_source_7d / 30d | 50 / 100 | 2,14 / 2,27 · 2,12 / 2,22 | 7,78 · 7,89 | 2,2 / 2,31 · 2,14 / 2,3 | 8,04 · 7,88 | ✅ |
| status_pending_7d / 30d | 50 / 100 | 8,61 / 9,71 · 8,46 / 8,58 | 14,88 · 14,42 | 8,42 / 8,81 · 8,38 / 8,95 | 14,55 · 14,66 | ✅ |
| status_sent_7d / 30d | 50 / 100 | 34,46 / 35,37 · 34,64 / 35,16 | 39,89 · 40,25 | 37,93 / 38,57 · 37,64 / 38,3 | 43,24 · 43,53 | ✅ (sát: ≈ 75 % ngưỡng median) |
| search_7d (ILIKE) | 100 / 200 | 9,49 / 9,85 | 15,65 / 16,03 | 20,35 / 20,75 | 26,76 / 27,45 | ✅ |
| search_30d (ILIKE) | 100 / 200 | 35,85 / 36,41 | 42,39 / 43,09 | **69,02 / 70,78** | 75,8 / 77,47 | ✅ (≈ 69 % ngưỡng median; quét toàn cửa sổ, tăng tuyến tính theo mật độ) |

Thumbnail (đọc nguồn): ảnh gốc ~24 KB của đúng 1 hàng 0,88 ms; revalidate chỉ đọc cờ `has_image` 0,77 ms (20 byte). Phản hồi mỗi lượt tải trang (trang + batch) ≈ 17–35 KB.

### Lỗi thật phát hiện khi đo và đã sửa (không phải nới ngưỡng)
Lần đo đầu (`v4/http-pg17-sparse-BEFORE-cursor-range-fix.json`) cho `cursor_older_30d` **32,2 / 32,65 ms ❌ (> 20/50)** dù `EXPLAIN` với literal chỉ 0,3 ms. Nguyên nhân (log `auto_explain` trên PostgREST thật): PostgREST dùng prepared statement; sau 5 lần thực thi trên một kết nối Postgres chuyển sang **generic plan**, và với predicate keyset dạng `OR` thuần planner chọn `BitmapOr` + sort quét **cả cửa sổ 30 ngày (~5.500 hàng) kèm RLS từng hàng** ≈ 35 ms (luân phiên 2 ms ↔ 36 ms giữa các kết nối). Sửa trong code (`listNewsroom`): thêm điều kiện khoảng thừa-về-logic `created_at <= cursor` (hướng cũ hơn) / `>= cursor` (hướng mới hơn) cùng với `OR` keyset ⇒ planner giữ Index Scan có thứ tự (`Incremental Sort` chỉ trên các hàng cùng timestamp): generic plan 29,9 ms → **0,26 ms**; đo lại như bảng trên. Kết quả hàng không đổi (test tích hợp so thứ tự với `ORDER BY` của DB).

### Hạn chế / không kết luận quá mức
- Chỉ PG 17.12 + PostgREST 12.2.12 cục bộ; không có RTT mạng/Supabase thật/pooler (hành vi prepared statement ở Production có thể khác — sửa trên là vô hại cả hai cách); một runner, cache nóng, seed ngẫu nhiên không phản ánh phân bố Production, ảnh gốc 24 KB (Production tới 2 MB; danh sách không đọc ảnh).
- `status_sent` (≈ 35–38 ms) và `search_30d` mật độ cao (≈ 69 ms) vẫn đạt nhưng sát; chúng quét cả cửa sổ (RLS từng hàng, xem v3) nên tăng tuyến tính theo mật độ: nếu Production dày hơn fixture (> ~12k hàng/30 ngày) cần đo lại — cửa sổ ≤ 30 ngày là giới hạn cứng của sản phẩm nên chi phí bị chặn nhưng không bằng 0.
- Không đo PG 18 ở v4 (PostgREST chỉ chạy với PG 17 trong stack này).
