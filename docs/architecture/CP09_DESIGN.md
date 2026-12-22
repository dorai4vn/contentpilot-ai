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
| Unknown vs 0 | `coverage.status`: `no_data` (HUB chưa có delivery), `partial` (cửa sổ bắt đầu trước `observed_from` = `min(created_at)` delivery của HUB), `ok`. 0 chỉ có nghĩa khi cửa sổ đã được quan sát. `unavailable.*` = không có nguồn ⇒ UI hiển thị "unknown", không 0. |
| Brand | Không có taxonomy ⇒ `unavailable.brand`. Không alias `channel_groups` thành brand. |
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
- FN12 giữ ACL cũ (`is_workspace_member`); RPC này **không** đọc dữ liệu FN12 nên không mở rộng quyền cho dữ liệu đó.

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
| D | HUB không delivery / cửa sổ trước observed_from | `no_data` / `partial`, không phát tỉ lệ |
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
| C | DAL `src/lib/analytics` + zod + RPC token/FN12/RSS (manager/ACL gốc) nếu owner giữ | ~1 ngày code, vitest đích |
| D | trang `/w/[id]/analytics` + 6 trạng thái + e2e đích | ~1–1.5 ngày |
| E | hồi quy, HANDOFF, **một** Full CI trên exact head | ~0.5 ngày |

## 8. Khoảng trống / quyết định owner (residual)

- GAP-1 mode per-delivery: chỉ `semi_authorized`/`unprovable`; muốn Auto cần instrument mới (ngoài phạm vi).
- GAP-2 `image_ai_calls`: AC16 residual.
- GAP-3 brand: unavailable.
- GAP-4 retention analytics; GAP-5 ngưỡng rollup (CP10).
- GAP-6 chất lượng QC, token, FN12/RSS: **chưa** có trong RPC checkpoint B; cần RPC riêng + ACL gốc ở checkpoint C.
- GAP-7 không có dữ liệu runtime thật; FQ-7 #182 chặn live.
