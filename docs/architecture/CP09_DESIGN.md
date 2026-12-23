# CP09 — Multi-Channel Analytics (thiết kế canonical, checkpoint A–B)

Issue: #183. Baseline: `main` `bd1b2fb2e7a41ad952e4b08e131a488adee98949` (Full CI #547 PASS). Roadmap: `docs/product/PRODUCT_ROADMAP.md` CP09; yêu cầu CR01/AC01, CR16/AC16.
Owner GO 2026-12-23: SELECT-only aggregate RPC, migration additive + down, ACL EXECUTE hẹp, Analytics Dashboard (checkpoint C–D). Tài liệu này thay thế bản Stage 1 (comment #7966950008) sau các sửa bắt buộc của coordinator (#7967053044).

**Không** activation: CP06/CP07 OFF, CP08 real send DENY, FQ-7 #182 vẫn chặn live. Mọi số hiện chỉ chứng minh được trên fixture/mock, **không** là số vận hành thật (`coverage.real_runtime = 'unknown'`). CP10 không thuộc phạm vi.

## 1. Quy ước số liệu (metric contract)

| Quy tắc | Nội dung |
|---|---|
| Múi giờ | Ngày = `Asia/Dubai`; cửa sổ `[p_from 00:00, p_to+1 00:00)` đổi sang `timestamptz`; 1..31 ngày (mặc định UI 7). |
| Snapshot ≠ sự kiện | `snapshot.by_state` = trạng thái **hiện tại** của `pq_deliveries` (đủ 10 state theo CHECK, zero-fill), không theo ngày. `window.*` = sự kiện trong cửa sổ. Hai khối không được cộng/so với nhau. |
| Delivered | `window.confirmed` = `state in ('sent','reconciled_sent')` đếm theo `completed_at` (CHECK: chỉ `sent/reconciled_sent/cancelled` có `completed_at`). `reconciled_sent` tách riêng. |
| Attempts | `pq_delivery_attempts` theo `started_at`; **chỉ số riêng**, không bao giờ cộng vào delivered. `retries` = `attempt_no > 1`; `deliveries_attempted` = số delivery khác nhau. |
| Chưa kết luận | `needs_manual`, `outcome_unknown`, `held/queued/leased/sending` chỉ xuất hiện trong snapshot; **không** vào mẫu số thành công/thất bại. |
| Dead | CP07 **không có** state `failed`. `dead` có thể requeue và `completed_at` null ⇒ chỉ báo `snapshot.by_state.dead` (hiện tại) và `window.dead_letters` (sự kiện `dead_at`, gắn delivery). Không trộn với `completed_at`. |
| Tỉ lệ thành công | **Không phát** (`unavailable.success_rate = 'no_proven_cohort'`): chưa chứng minh được cohort cùng thời gian + tính chung cuộc. Chỉ đếm theo trạng thái. |
| Mode Auto/Semi | Không có cột mode, không audit theo delivery (phase4 audit chỉ có detail mode/kind). `mode.semi_authorized` = số delivery confirmed có approval `consumed` (`cp08_approvals.consumed_by_delivery`, unique) — chứng minh *một* ủy quyền Semi, **không** chứng minh mọi attempt/attempt thành công. Phần còn lại = `unprovable` (**không** phải Auto). Không thêm cột mode. |
| FN12 legacy | `sports_auto_publish_*` / `get_sports_publication_analytics` là nguồn riêng; không cộng chéo với CP07 khi chưa chứng minh tương đương + dedup. RPC này chỉ nguồn `cp07_queue`. |
| Unknown vs 0 | Mọi số đếm là **dòng quan sát được** (`basis = 'observed_rows'`), không phải "đã đo bằng 0". `coverage` chỉ là bằng chứng, **không có `ok`**: `no_data` (không có delivery trong **scope đã lọc** platform/kênh), `partial` (cửa sổ bắt đầu trước `observed_from` của scope, hoặc kết thúc ở tương lai), `unverified` (có dòng quan sát bao trùm cửa sổ nhưng `continuity = 'unproven'`, `real_runtime = 'unknown'`). Trả `observed_from/observed_to` (min/max `created_at` trong scope) và `scope {hub_id, platform, channel_id}`. Một delivery sớm nhất ở HUB **không** chứng minh telemetry liên tục hay runtime thật; dữ liệu kênh khác không bảo chứng cho kênh đã lọc. Snapshot có thể đếm dòng rỗng thật. `unavailable.*` = không có nguồn ⇒ UI hiển thị "unknown", không 0. |
| Brand | **Có taxonomy** (đã đọc schema CP05: `channel_brand_assignments(channel_id PK, brand_key)`, `content_profile_snapshots.brand_key`, RPC `assign_channel_brand`; kết luận `no_taxonomy` trước đó là sai). RPC trả `by_brand` (`basis = 'snapshot_at_delivery'`): brand **lịch sử** = `content_profile_snapshots.brand_key` của snapshot mà delivery dùng (FK `pq_deliveries_snapshot_fkey`, `null` = không brand lúc snapshot). Gán brand **hiện tại** (`channel_brand_assignments`) **không** dùng vì có thể đổi sau khi gửi. Tối đa 50 dòng + `has_more`. Không alias `channel_groups` thành brand. |
| Chi phí | Tiền tệ không có (`monetary_cost`). Token (`cv_budget_*`, `usage_source`, `ambiguous_tokens`) thuộc RPC manager riêng ở checkpoint C (chưa thêm). |
| `image_ai_calls` (CR16) | Không tồn tại trong `supabase/` và `src/` ⇒ `unavailable.image_ai_calls = 'not_instrumented'`. AC16 **residual**, không PASS giả; đề xuất đo (không thêm lời gọi AI) = owner decision GAP-2. |
| Real vs mock | Không phân biệt được trong schema ⇒ `real_runtime = 'unknown'`. |

## 2. Nguồn chính xác (đã đọc)

| Đầu ra | Bảng.cột |
|---|---|
| snapshot, confirmed, cancelled | `public.pq_deliveries` (`workspace_id, hub_id, channel_id, platform, state, completed_at, created_at`) |
| attempts | `public.pq_delivery_attempts` (`delivery_id, attempt_no, outcome, started_at`) — outcome ∈ sent/rejected/rate_limited/transient_prelive/unknown/late_report |
| dead letters | `public.pq_dead_letters` (`delivery_id, reason_code, dead_at`) — chỉ dòng gắn delivery (không job) |
| Semi | `public.cp08_approvals` (`consumed_by_delivery`, `status = 'consumed'`) |
| nhãn kênh | `public.social_channels` (`id, name, platform`, `workspace_id, hub_id`) |

Không trả: credential, token, `lease_token/worker_id/fence`, `external_post_id`, nội dung, định danh người dùng (`approver_id`, …), `self_approved`.

## 3. ACL

- RPC `public.cp09_delivery_analytics(p_workspace_id, p_hub_id, p_from, p_to, p_platform, p_channel_id, p_page)` — `SECURITY DEFINER` **bắt buộc**: `authenticated` không có grant bảng trên `pq_deliveries`. `search_path = ''`, tên có schema, `stable`, `revoke all … from public, anon, authenticated, service_role` rồi `grant execute … to authenticated`.
- Fail-closed (42501 đồng nhất): chưa đăng nhập, ws/hub null, `hub_access_role` ≠ manager/viewer (HUB archived/không tồn tại/ngoài workspace), `p_channel_id` không thuộc đúng `(ws, hub)`. Lỗi hình dạng (cửa sổ >31 ngày/đảo, platform lạ, page ∉ 1..500) = 22023 **sau** kiểm quyền.
- Viewer: thấy số vận hành CP07 (khớp RLS `HUB viewers read pq_*`); `mode` = `{restricted:true, null}` vì `cp08_approvals` chỉ manager đọc. Manager (gồm owner/admin) thấy thêm `mode`.
- FN12 giữ ACL cũ, **không** mở rộng. Nguồn thực tế: `get_sports_publication_analytics(uuid,uuid,integer)` (migration `20261130210100_automation_publication_analytics.sql`) kiểm `public.is_workspace_member(p_workspace_id)` trong thân hàm, `revoke all … from public, anon, authenticated, service_role` rồi `grant execute … to authenticated`; `claim_social_deliveries` / `finish_social_delivery` (`20261126133056_sports_news_automation.sql`, tái grant ở `20261128220000_rss_image_evidence_binding.sql`) cũng chỉ `authenticated`. RPC CP09 này **không** đọc dữ liệu FN12 và không có RPC riêng cho FN12/token/RSS ở checkpoint này.
- Allowlist catalog chính xác `tests/db/20_content_management.sql` (SECURITY DEFINER thực thi được bởi `authenticated`) đã thêm đúng `cp09_delivery_analytics` ngay sau `cp08_submit_human_edit`; không allowlist/bypass nào khác phải đổi (các assert cp08_*/pq_* theo tên cụ thể hoặc regex `^cp08_`/`pq\_`).

## 4. Truy vấn / index / quy mô

- Bounded: cửa sổ ≤31 ngày, trang kênh 50 (+1 lookahead), tối đa 500 trang; không materialized view; **không thêm index** ở checkpoint này.
- Snapshot dùng `pq_deliveries_state_idx (workspace_id, hub_id, state)`; `completed_at`/`started_at` hiện **không có index thời gian** ⇒ quét theo HUB. Index chỉ thêm khi `EXPLAIN` trên DB tạm chứng minh cần (kế hoạch ở checkpoint C/D; nếu không chứng minh được thì ghi residual cho CP10).
- Retention: delivery/attempt (bằng chứng audit) không xóa; chính sách retention analytics = mở (GAP-4).

## 5. Luồng EQG

```mermaid
flowchart LR
  U[User] --> P["/w/ws/analytics (checkpoint C-D)"]
  P -->|requireUser| D[src/lib/analytics DAL + zod]
  D --> R[RPC cp09_delivery_analytics]
  R --> A{hub_access_role manager/viewer?\nchannel in (ws,hub)?}
  A -- no --> X[42501 uniform]
  A -- yes --> S[pq_deliveries / attempts / dead_letters / social_channels]
  A -- manager --> M[cp08_approvals consumed]
  S --> O[aggregate + coverage + unavailable]
  M --> O
```

## 6. Ma trận kiểm thử (PG disposable; `tests/db/99zk_cp09_delivery_analytics.sql`)

| ID | Tình huống | Kỳ vọng |
|---|---|---|
| A1/A2 | catalog | DEFINER, STABLE, search_path pinned, chỉ authenticated; thân hàm không INSERT/UPDATE/DELETE/credential |
| B | anon, outsider, HUB lạ, ws sai, kênh HUB khác, null, cửa sổ >31/đảo, platform lạ, page 0/501 | 42501 / 22023; không rò |
| C1 | 3 attempts, 1 sent | confirmed=1, attempts=3 tách riêng |
| C2 | needs_manual/outcome_unknown/dead | chỉ trong snapshot, ngoài confirmed |
| C3 | ranh giới Dubai 00:00 | trong/ngoài đúng giây |
| C4 | reconciled_sent | đếm 1 delivery, nhãn riêng |
| C5 | dead requeue (completed_at null) | không vào confirmed; dead_letters theo `dead_at` |
| D | HUB không delivery / cửa sổ trước observed_from / cửa sổ tương lai / khoảng rỗng trong quá khứ / kênh không có delivery (HUB có dữ liệu kênh khác) / `±infinity` / ngày không hợp lệ | `no_data` / `partial` / `partial` / `unverified` (0 dòng quan sát) / `no_data` / 22023 / 22008; không bao giờ `ok` |
| C13 | brand | `by_brand` phân hoạch đúng confirmed/attempts theo brand snapshot; thân hàm không đọc `channel_brand_assignments` |
| E | viewer vs manager | viewer `mode` null+restricted; manager `semi_authorized` đúng, `unprovable` ≠ Auto |
| F | allowlist payload | không khóa/giá trị credential/token/post id/user id |
| G | phân trang kênh | 50 + has_more, ổn định `(name,id)` |
| H | bất biến | không ghi dữ liệu; rollback `cp09_b_rollback.sh` (catalog+data trước/sau down) |
| U | `unavailable.*` | luôn có success_rate/brand/monetary_cost/image_ai_calls/delivery_mode |

## 7. Phase và ước lượng

| Phase | Nội dung | Trạng thái |
|---|---|---|
| A | tài liệu này | checkpoint 1 |
| B | migration + down + `database.ts` + test + rollback | checkpoint 1 |
| C | DAL `src/lib/analytics/queries.ts` (server-only, 1 RPC call, user client) + zod `src/lib/validation/analytics.ts` (filter URL + payload; echoed window/scope phải khớp request) | code + vitest (UNRUN trong bot job, xem HANDOFF) |
| D | trang `/w/[id]/analytics` (`page.tsx`, `analytics-view.tsx`, `loading.tsx`) + nav "Analytics" (cùng quyền Channel Automation) | code + vitest; e2e đích **UNRUN/không thêm** (không workflow mới) |
| E | hồi quy, HANDOFF, **một** Full CI trên exact head | ~0.5 ngày |

## 8. Khoảng trống / quyết định owner (residual)

- GAP-1 mode per-delivery: chỉ `semi_authorized`/`unprovable`; muốn Auto cần instrument mới (ngoài phạm vi).
- GAP-2 `image_ai_calls`: AC16 residual.
- GAP-3 brand: đã giải quyết cho brand **lịch sử** qua snapshot FK (xem §1). Residual: không có nguồn brand cho delivery cũ không có snapshot brand (hiện `null`), và không báo cáo brand "hiện tại".
- GAP-4 retention analytics; GAP-5 ngưỡng rollup (CP10).
- GAP-6 chất lượng QC, token, FN12/RSS/queue FN12: **không** có RPC theo HUB đã chứng minh; checkpoint C–D **không** thêm migration/RPC và Dashboard ghi rõ "chưa đo" (không suy đoán). Muốn có phải là RPC riêng + ACL allowlist (gồm `20_content_management`) + down + test PG17, cần owner duyệt.

## 9. Dashboard C–D (AC matrix)

| AC | Hành vi | Bằng chứng |
|---|---|---|
| Lọc | ngày Dubai 1–31, platform, kênh (link từ bảng kênh), trang 1–500; sai => cảnh báo + mặc định; link giữ bộ lọc, đổi HUB bỏ kênh | `analytics.test.ts`, `analytics/page.test.tsx` |
| Quyền | không HUB => 404; viewer thấy số, mode `restricted`; RPC tự kiểm HUB/kênh | page test + `99zk` |
| Trung thực | `no_data` => "—"; coverage luôn kèm `observed_rows`, quan sát từ/đến, "telemetry/runtime chưa chứng minh"; snapshot ≠ khoảng ngày; attempts ≠ delivery | page test |
| Brand | brand lịch sử từ snapshot, không phải gán hiện tại | page test + `99zk` |
| Lỗi | RPC lỗi/payload sai/echo lệch => thông báo chung, không dữ liệu | DAL + page test |
| Không có | tỷ lệ thành công, chi phí, image AI, so sánh tự động: liệt kê "chưa đo" | page test |
- GAP-7 không có dữ liệu runtime thật; FQ-7 #182 chặn live.
