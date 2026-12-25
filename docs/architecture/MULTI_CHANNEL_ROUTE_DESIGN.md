# Multi-channel per HUB — khảo sát và thiết kế (Issue #203)

**Trạng thái: DESIGN ONLY.** Không migration, không code, không test, không workflow, không activation, không live send, không API trả phí.
Mọi kết quả kiểm thử dưới đây là **kế hoạch, UNRUN**. Locks không đổi: CP06/CP07 OFF, CP08 live send DENY, FQ-7 (#182) là pre-live blocker, live = NO-GO (`docs/agents/HANDOFF.md:16`). CP10 Stage D (PR #201) ở HOLD cho đến khi thay đổi này vào `main`.

Base: `main` `616fdde`. Quy ước trích dẫn: `M/` = `supabase/migrations/`, `T/` = `tests/db/`. Số dòng đã đọc trực tiếp trên base này. Điều gì không đọc/không chạy được ghi **UNVERIFIED**.

## 0. Tóm tắt và khuyến nghị

- Chặn thật sự chỉ là cờ `social_channels.enabled`, không phải route. Route cho phép đúng một kênh được bật; CP07/CP08 yêu cầu mọi kênh gửi phải `enabled`.
- CP08 **đã** chủ ý không so sánh kênh của route với kênh của delivery (`M/20261220090000_cp08_phase4_send_authorization.sql:80`, test `T/99zf_cp08_phase4_send_authorization.sql:182-183` "G7d … NOT a deny").
- **Khuyến nghị: Option B** — giữ `sports_delivery_routes` một dòng/project (route = cổng + kênh "primary"), tách `enabled` thành quyết định Owner theo từng kênh qua RPC mới, và chỉ cho bật khi project có dynamic route. Không thêm bảng mới, thay 2 hàm bằng `create or replace`, thêm 1 RPC. Chi tiết §1, §3.

## 1. Data model: hiện trạng và phương án

### 1.1 Hiện trạng (đã xác minh)

| # | Hành vi hiện tại | Nguồn |
|---|---|---|
| C1 | Route là một dòng cho mỗi `(workspace, project)`; binding `route='dynamic'` ⇔ có `channel_id` và `destination_id` | `M/20261209090000_cp04_1_roles_and_delivery_route.sql:121-135` (PK `:131`, check `:134`) |
| C2 | Một HUB = một project (UNIQUE `(workspace, project)`) | `docs/architecture/CP10_DESIGN.md:40` (nguồn gốc `M/20261206090000_hub_registry.sql`, **UNVERIFIED** dòng cụ thể, chỉ đọc qua CP10_DESIGN) |
| C3 | Chọn route chỉ Owner (`:188`), mode phải Off (`:198`), kênh phải Telegram + `active` + credential `active` + HUB `active` (`:207-210`); upsert một `channel_id` (`:221-229`) | `M/20261209090000…roles_and_delivery_route.sql` |
| C4 | `enabled` chỉ được đặt cho Telegram (CHECK) | `M/20261209120000_cp04_1_worker_route_credential.sql:13` (cột: `M/20261207100000_social_channels.sql:46`) |
| C5 | `guard_channel_enabled`: chỉ cho `enabled=true` khi tồn tại route dynamic có `r.channel_id = new.id` | `M/20261209120000…worker_route_credential.sql:15-28` (điều kiện `:20-21`) |
| C6 | `sync_route_channel_enabled`: đổi kênh được chọn ⇒ **tắt kênh cũ** (`:34-36`), bật kênh mới (`:37-39`) | cùng file `:31-43` |
| C7 | `read_route_channel_credential` trả đúng MỘT kênh (join `r.channel_id`, yêu cầu `c.enabled`) | cùng file `:93-107` (`:106`) |
| C8 | `route_send_state` tìm route theo `destination_id` (`:62-64`) và yêu cầu `c.enabled` (`:70`) — đường claim của Football News legacy | cùng file `:46-81` |
| C9 | `guard_mode_route` yêu cầu kênh của route `enabled` khi mode ≠ off | `M/20261209150000_cp04_1_dynamic_activation.sql:8-35` (`:22`, CP503 `:27`) |
| C10 | `pq_h1_reason` trả `channel_ineligible` nếu `not c.enabled` | `M/20261213100000_cp07_queue_rpcs.sql:51-52` (tên hàm theo issue; đầu hàm không đọc ⇒ tên **UNVERIFIED**); `pq_enqueue_delivery` gọi tại `:102`, raise CP711 `:103` |
| C11 | `cp08_authorize` bước 4 đòi `c.enabled` (kênh của delivery), bước 6 gọi lại `pq_h1_reason` | `M/20261220090000_cp08_phase4_send_authorization.sql:106-111`, `:123-124`; bản precall: `M/20261221090000_cp08_phase5_precall_check.sql:73-75` |
| C12 | CP08 yêu cầu project có route `dynamic` và `route.destination = mode.destination` (không so kênh) | phase4 `:79-82`; phase5 `:48-49`; quota: `M/20261219090000_cp08_phase3_stop_config_quota.sql:222`; sự kiện reserved: `M/20261217090000_cp08_phase1_schema.sql:243-248` (comment multi-channel `:238-239`) |
| C13 | Quota theo kênh đã độc lập: `cp08_channel_automation` (`participates` `:127`, `daily_quota` `:136`), cap hiệu lực = min(kênh, FN12), thêm cap HUB/platform | `M/20261217090000…phase1_schema.sql:123-144`; `M/20261219090000…:209-228` |
| C14 | Stop có phạm vi kênh/nhóm/HUB; dòng stop theo kênh tự tạo cho mọi kênh | phase1 `:60-80`, `:108`, `:117`; kiểm tra tại phase4 `:58-71` |
| C15 | Chặn đổi route dynamic→legacy khi có quota/delivery đang chạy hoặc từng có bằng chứng CP08 | `M/20261217090000…phase1_schema.sql:410-429` (`:422-425` "unproven_lock") |
| C16 | Worker TS Football News legacy chỉ đọc 1 credential: `rpc("read_route_channel_credential")` | `src/lib/sports-news/route-resolution.ts:30-32`; destination `:52-54`; revalidate `:61-71` |
| C17 | Test khẳng định bất biến một-kênh: "route enables ONLY the selected channel" | `T/99f_cp04_1_worker_route.sql:70`; rollback tắt kênh `:149`; không API UPDATE `:158`; guard bật ngoài route `:44-50` |
| C18 | Test CP08 H1 N-5: kênh bị tắt ⇒ `deny:channel_ineligible` | `T/99zf_cp08_phase4_send_authorization.sql:185-188` |
| C19 | Fixture CP10 chỉ bật được 1 kênh/project qua RPC route (lý do r10 fail) | `T/lib/cp10_chain.sql:15`; topology `docs/architecture/CP10_DESIGN.md:30-44`, `:186-193` |
| C20 | Giải mã credential nằm ở app (không plaintext trong DB); đọc ciphertext theo kênh dành cho manager | `M/20261207100000_social_channels.sql:307-315`; `route-resolution.ts:35-37` |

Phạm vi "đường gửi": **UNVERIFIED** rằng hiện chưa có entrypoint worker thật của CP07 (HANDOFF mô tả CP07 Phase 1 "No entrypoint, worker, cron, network", `docs/agents/HANDOFF.md:40`; chưa kiểm tra lại trạng thái sau CP08 Phase 6). Vì vậy việc "đọc credential nhiều kênh cho worker CP07" là việc của một mốc sau, không thuộc thay đổi này.

### 1.2 Phương án

**Option A — bảng con `sports_delivery_route_channels(route, channel_id)`**
- Route giữ nguyên; tập kênh là bảng con, `enabled` được *dẫn xuất* từ membership (mở rộng C6).
- Ưu: tập kênh có version/audit cùng route; một nguồn sự thật.
- Nhược: bảng + RLS + trigger mới; phải quyết bump `version` (C8 so `route_version`); song song với `cp08_channel_automation.participates` ⇒ hai nơi cùng nói "kênh nào tham gia"; down/rollback phức tạp hơn; nhiều test hơn.

**Option B — `enabled` độc lập theo kênh dưới một dynamic route (khuyến nghị)**
- Route giữ vai trò: cổng project (dynamic, mode, destination) và **kênh primary** cho worker Football News legacy (C16 không đổi).
- `enabled` được Owner bật/tắt từng kênh qua RPC SECURITY DEFINER mới; guard (C5) đổi điều kiện từ "là kênh của route" sang "HUB của kênh thuộc project có route dynamic".
- Ưu: thay đổi nhỏ nhất; CP08 đã sẵn quota/stop/mode theo kênh (C13, C14) và đã bỏ so sánh kênh route (C12); không bảng mới.
- Nhược: hai cờ theo kênh (`enabled` của Owner, `participates` của CP08) — phải ghi rõ hiệu lực = `enabled AND participates AND quota>0 AND không bị stop`; kênh primary mang nghĩa "route chọn" chứ không còn "kênh duy nhất".

**Option C — bỏ cổng `enabled` ở CP07/CP08, chỉ dùng `participates`.** Loại: làm yếu bất biến CP04.1 "bật là quyết định Owner, chỉ Telegram, chỉ trong dynamic route" và đụng nhiều hàm đã nghiệm thu (C10, C11, C15).

**Khuyến nghị: Option B.** Lý do: bề mặt thay đổi nhỏ nhất, không cần bảng mới, không nới lỏng gate nào của CP08, phù hợp ponytail. Option A chỉ đáng làm nếu Owner muốn tập kênh có version/audit riêng (xem câu hỏi Q2).

## 2. Bảo đảm an toàn phải giữ nguyên (và nơi áp dụng sau thay đổi)

| Bảo đảm | Hiện được áp dụng ở | Sau thay đổi (Option B) |
|---|---|---|
| Chỉ Owner bật | `set_sports_delivery_route` Owner-only (`roles_and_delivery_route.sql:188`); `enabled` không API-writable (`T/99f:158`) | RPC mới Owner-only (`has_workspace_role … owner`), authenticated không có UPDATE trên bảng; guard C5 vẫn là lớp thứ hai |
| Chỉ Telegram | CHECK `worker_route_credential.sql:13`; guard `:19` | Giữ CHECK; RPC và guard cùng kiểm `platform='telegram'` |
| Credential active | guard `:19`; `route_send_state` `:75-78`; `cp08_authorize` `phase4:108` | Không đổi (bật cần `credential_status='active'`; mỗi lần gửi vẫn kiểm lại) |
| HUB active | `roles_and_delivery_route.sql:208`; `route_send_state :72`; `phase4:108` | Không đổi; RPC kiểm lại khi bật |
| Cần dynamic route | guard C5 (qua `r.channel_id`) | Guard mới: tồn tại route dynamic của project sở hữu HUB của kênh (`hubs.project_id`) |
| Stop / kill switch | `cp08_authorize` bước 2 (`phase4:58-71`) theo HUB/nhóm/kênh; mode Off (`phase4:73-78`) | Không đổi. Tắt `enabled` luôn được phép (fail closed) bất kể mode |
| Quota theo kênh | `cp08_quota_reserve` (`phase3:214-228`) | Không đổi; test mới chứng minh hai kênh độc lập |
| Pre-call check | `cp08_precall_check`/`pq_abort_before_call` (`phase5:48-49`, `:73-75`) | Không đổi; vẫn đọc `c.enabled` của kênh delivery |
| Không cross-tenant | điều kiện `workspace_id` ở mọi truy vấn (vd `route_send_state :52,:69`) | RPC mới tra `(workspace_id, hub_id, id)`; kênh của workspace khác ⇒ từ chối; test âm mới |
| Route switch an toàn | `cp08_route_switch_guard` (`phase1:410-429`) | Không đổi. Khi route → legacy phải tắt **mọi** kênh của HUB (C6 chỉ tắt 1) |
| Legacy không fallback | `route_send_state :54-59` | Không đổi |

Không có gate nào bị bỏ hoặc nới; thay đổi duy nhất: thời điểm/đối tượng được phép `enabled=true`.

## 3. Kế hoạch migration (forward-only)

Một migration mới, tên đề xuất `2026122x…_multi_channel_route_enable.sql` (không sửa migration đã áp dụng):

1. `create or replace function contentpilot_private.guard_channel_enabled()` — điều kiện mới theo project của HUB (xem §2).
2. `create or replace function contentpilot_private.sync_route_channel_enabled()` — chọn kênh ⇒ bật kênh được chọn (tương thích CP04.1) nhưng **không** tắt kênh cũ; route → legacy ⇒ tắt mọi kênh của HUB (giữ nghĩa "rollback tắt kênh" `T/99f:149`).
3. `public.set_route_channel_enabled(workspace, channel, enabled)` — Owner-only, SECURITY DEFINER, `search_path=''`; bật: Telegram, `active`, credential `active` (+ ciphertext hiện hành), HUB `active`, project có route dynamic, và (đề xuất) project mode Off để không đổi tập kênh khi đang gửi; tắt: luôn được. Ghi audit (tái dùng `hub_audit_events` hoặc `sports_delivery_route_events` — **UNVERIFIED** cấu trúc cột `hub_audit_events` chưa đọc). Revoke from public/anon/service_role, grant authenticated.
4. Cập nhật `src/types/database.ts` (thêm RPC) — thuộc PR migration, **không** thuộc PR này.
5. **Backfill: không cần.** Dòng route hiện có đã có đúng 1 kênh `enabled` (C6); kênh khác vẫn `false`. Kiểm tra preflight (UNRUN): không có kênh `enabled` nào ngoài kênh của route trong DB đích.
6. **Rollback** (`supabase/rollback/…_down.sql`, theo mẫu các file `*_down.sql` hiện có): trước hết `update social_channels set enabled=false` cho mọi kênh không phải `route.channel_id` (mất các cờ bật phụ — không có dữ liệu nào khác bị mất), rồi khôi phục chính xác thân hai hàm cũ và drop RPC. Phải đăng ký ownership migration mới trong `tests/db/rollback/cp04_rollback.sh` và các vòng coverage tương ứng (bài học CP09: `docs/agents/HANDOFF.md:34`). Lưu ý: đổi route dynamic→legacy của chính route bị chặn sau khi có bằng chứng CP08 (C15), nên rollback route là một thao tác riêng, không nằm trong down này.

Ngoài phạm vi (cố ý): không đổi `read_route_channel_credential` (vẫn trả kênh primary cho worker Football News legacy, C7/C16); không thêm RPC đọc credential nhiều kênh cho worker CP07 (cần khi có entrypoint thật, mốc sau; có thể dùng mẫu `read_channel_credential_ciphertext`, C20).

## 4. Kế hoạch test (UNRUN)

**Assertion đổi/giữ** (đã đọc):
- `T/99f:70` "route enables ONLY the selected channel" → sửa thành: chọn route bật kênh được chọn; kênh khác **vẫn tắt** cho tới khi Owner bật.
- `T/99f:149` rollback → kiểm mọi kênh của HUB bị tắt.
- `T/99f:44-50` (không bật ngoài route, non-Telegram bị từ chối) → **giữ**, chỉ đổi thông điệp nếu cần.
- `T/99zf:185-188` H1 N-5 → **giữ nguyên ý nghĩa** (kênh bị tắt vẫn `deny:channel_ineligible`); *đề xuất không lật* như issue gợi ý. Thêm cặp dương: kênh phụ đã bật ⇒ `allow` (cùng G7d `:182-183`).
- `T/99e:159,164-165` (tắt/bật lại kênh fixture) và `T/99zi:131` → chạy lại, **UNVERIFIED** có cần sửa.
- `T/lib/cp10_chain.sql:15` → fixture CP10 bật N kênh qua RPC mới (xem §5).

**Test mới (RLS/negative):** Owner bật OK; manager/viewer/anon/user ngoài workspace ⇒ `42501`; kênh non-Telegram, `status≠active`, credential không active, HUB archived ⇒ từ chối; project legacy ⇒ từ chối; kênh của workspace khác ⇒ từ chối (cross-tenant); mode ≠ off ⇒ từ chối bật (nếu Q3 chọn vậy); tắt luôn được; route→legacy tắt tất cả; hai kênh bật: stop kênh A không chặn kênh B, quota A/B độc lập, B vẫn qua pre-call check; `UPDATE social_channels.enabled` trực tiếp bởi authenticated vẫn bị từ chối; catalog/ACL: RPC mới không cho anon/service_role.
**Worker TS:** `route-resolution.test.ts` và các `worker-*dynamic*.test.ts` **không đổi** (hợp đồng một credential primary giữ nguyên) — chỉ kiểm lại bằng CI. Rollback script mới + ownership như §3. Cần `npm run check` + test:db trên PG17 dùng CI (job bot này bị hạn chế chạy lệnh; UNRUN).

## 5. Tác động lên CP10

- Topology/caps (§2 `CP10_DESIGN.md:30-44`) **không đổi**; thất bại r10 `sql_error:channel_ineligible` biến mất khi fixture bật N kênh/HUB qua RPC mới thay vì chỉ qua route (`cp10_chain.sql:15`).
- Việc phải làm sau khi migration vào main: (1) cập nhật fixture/chain để bật đủ N kênh (R10 1×10, R90 3×30, …, `:186-193`); (2) tạo lại baseline fingerprint `node tests/cp10/preflight.mjs --write-baseline` vì có hàm/ACL mới (`:220`); (3) chạy lại R1 như hồi quy rồi mới R10→R500; (4) R500-HOT (1 HUB × 500 kênh) cần bật 500 kênh — bổ sung ước lượng thời gian fixture (`:232-236` đang UNMEASURED).
- PR #201 giữ HOLD; không đổi workflow trong thay đổi này.

## 6. Rủi ro, ETA, quota

**Rủi ro:** (R1) hai cờ `enabled`/`participates` gây hiểu nhầm — giảm bằng tài liệu hiệu lực và `cp08_read_effective_state` (đã tính `c.enabled`, `M/20261222090000_cp08_read_effective_state.sql:83`); (R2) bật phụ trong lúc đang gửi — giảm bằng "chỉ khi mode Off" và re-check từng lần gửi (phase4/5); (R3) route→legacy bị chặn vĩnh viễn sau bằng chứng CP08 (`phase1:422-425`) — tồn tại sẵn, không do thay đổi này; (R4) route `version` không bump khi bật kênh phụ — worker legacy không bị ảnh hưởng (UNVERIFIED hoàn toàn trên đường auto-publish, cần review); (R5) sửa hàm đã nghiệm thu CP04.1 ⇒ chạy lại hồi quy CP04/05/06/07/08 và rollback; (R6) FQ-7 (#182) vẫn là blocker pre-live độc lập.
**ETA (ước lượng, UNMEASURED):** duyệt thiết kế ~0.5 ngày; migration + down ~1; test DB + rollback ~1.5; vòng CI/sửa ~1; cập nhật fixture CP10 ~0.5 ⇒ ~4–5 ngày làm việc, khoảng 3–4 phiên Claude.
**Quota/CI:** chưa đo được số phút CI của Full gate (UNVERIFIED); ladder CP10 ước tính ~150 runner-phút (`CP10_DESIGN.md:234`) chỉ chạy sau khi có Owner GO riêng. Không có số liệu quota Claude đã đo.

## 7. Câu hỏi mở cho Owner

Xem phần cuối PR body (Q1–Q6).
