# CP08 — Multi-Channel Auto Post (DESIGN ONLY)

Trạng thái: **bản thiết kế để coordinator QC độc lập.** Không implement, không migration, không thay đổi runtime/config/workflow.
Baseline: `main` `d21b0c1dd5752afd302bbe829b5081b45696a6c5` (PR #124 merged 2026-12-15T19:58:31Z; CI push 49633763286, 2/2 PASS, đã xác minh bằng `gh`).
Issue: #139. Roadmap: `docs/product/PRODUCT_ROADMAP.md` mục CP08. Yêu cầu: CR04, CR09, CR10 trong `docs/product/PRODUCT_REQUIREMENTS.md`.

Nhãn: **[V]** đã xác minh trong source/migration/doc tại baseline; **[A]** đề xuất (chưa tồn tại); **[U]** chưa xác minh, coi như *không có* cho tới khi có bằng chứng; **[D]** quyết định Owner còn mở.

## 0. Phạm vi và cam kết an toàn

- CP06 và CP07 **giữ Off**. Provider evidence **E/F = DENY** (chưa xác minh). **CP08 real send = DENY**. Không activation, không deploy, không Production migration.
- Không tuyên bố bảo đảm của nhà cung cấp (Telegram/Discord/Facebook) ngoài những gì tài liệu chính thức đã xác minh; hiện **không có** ⇒ mọi chỗ cần là [U].
- Tài liệu này không đổi hành vi FN12 một kênh; phần "đề xuất" chỉ có hiệu lực sau Owner GO implement riêng.
- Kiểm thử chỉ dùng publisher giả và DB disposable; 0 lời gọi mạng/mô hình thật; không service-role; không credential thật.

## 1. Kiểm toán hiện trạng (source tại baseline) [V]

| # | Thành phần | Sự thật đã đọc | Nguồn |
|---|---|---|---|
| V1 | Hook gửi | `contentpilot_private.pq_send_authorization(delivery_id) returns text` là stub `language sql stable` trả `'deny:cp08_not_installed'`. | `20261213090000_cp07_queue_schema.sql` ~430 |
| V2 | Hook release | `pq_release_authorization` cũng là stub DENY, **không có RPC `pq_release` và không có nơi gọi** (grep toàn `supabase/migrations`). held→queued hiện **không có đường**. | cùng file ~432 |
| V3 | Điểm gọi hook | Chỉ trong `public.pq_begin_send`, sau `pq_assert_enabled`, khoá `cv_variants` SHARE → `pq_deliveries` FOR UPDATE → `pq_leases` FOR UPDATE, sau kiểm lease/fence và `pq_h1_reason`; nếu khác `'allow'` ⇒ `raise 'send_denied'` (CP714) ⇒ **toàn tx rollback** (không để lại audit từ chối). | `20261213100000_cp07_queue_rpcs.sql` ~262–290 |
| V4 | H1 recheck | `pq_h1_reason`: variant active_revision, snapshot khớp, outcome mới nhất = `qc_pass`, có asset binding + `cp06_assert_binding_rights`, kênh `status='active'`, `enabled`, `credential_status='active'`, `credential_version` khớp. | `…queue_rpcs.sql` 33–54 |
| V5 | Máy trạng thái giao | `held, queued, leased, sending, outcome_unknown, needs_manual, sent, reconciled_sent, cancelled, dead…`; không cạnh ra khỏi `sent/reconciled_sent/cancelled`; khoá idempotency = sha256(ws\|hub\|story\|channel\|epoch). | HANDOFF Phase 1; CP07 design §2.1 |
| V6 | Mode FN08 | `sports_automation_modes.mode in ('off','semi','auto')`, `daily_quota` 1..120 (FN09 mặc định 20), thiếu cấu hình = Off; Auto "persistent" qua window row `ends_at = infinity`; cửa sổ không persistent bị trần 8 giờ. | `20261128090000_sports_automation_modes.sql`; `automation-mode.ts` |
| V7 | Emergency Stop hiện có | Là **mode → Off** của project (`route_send_state` trả `automation_off` khi mode ∉ semi/auto). **Chưa có** cờ stop theo HUB/nhóm/kênh; chỉ có `hubs.status`, `channel_groups.status`, `social_channels.status/enabled` (active/archived). | `…cp04_1_worker_route_credential.sql` 46–80; `20261207100000_social_channels.sql` |
| V8 | Quota hiện có | FN12 đếm hàng `sports_auto_publish_deliveries` tạo lúc claim (kể cả thất bại), theo ngày Asia/Dubai; chưa có quota source/variant/delivery tách rời. | `SYSTEM_ARCHITECTURE.md` §8 |
| V9 | Semi approval hiện có | `approve_publish_request` (đơn đích, cấp project). **Chưa có** approval gắn `(variant_revision, destination)` cho CP06/07. | `20261121120000_publishing_destinations.sql` |
| V10 | Adapter | `PublisherAdapter{validateTarget, render, publish}`; `PublishOutcome = {ok,externalId} \| {ok:false, code, retryable}`; adapters `internal`, `social` (telegram/discord/facebook); credential truyền theo lời gọi, không lưu. | `src/lib/publishing/adapter.ts` |
| V11 | Worker định danh | `can_run_delivery_worker` kiểm bảng private `pq_delivery_workers` (tách `sports_news_workers` và worker sinh). Chưa cấp phát principal thật. | CP07 §3.3 N-ID; HANDOFF |
| V12 | Reconcile | Requeue từ `outcome_unknown` cần `E AND (S OR F)`; E/F [U] ⇒ requeue luôn bị từ chối. | CP07 §4.4; `CP07_ACCEPTANCE.md` |
| V13 | Handoff CP06 | H2: approval gắn `(variant_revision_id, destination)`; sửa tay = revision mới phải QC lại, không tái dùng approval; CP08 kiểm lại eligibility/Stop/quota trước mỗi lời gọi ngoài. H3: ledger token CP06 tách quota CP08. | CP06 design §3.5 |
| V14 | Cổng chưa giải | #118 (CP06 activation, OPEN): D-8, D-13, quyền tái dùng nguồn, Humanizer bound, đánh giá người ≥20, TLS peer, PG partial call-cap. Bổ sung CP07: rate limit chính thức, tra cứu/idempotency provider, hosting worker, provisioning principal. | CP06_ACCEPTANCE; CP07 §10 |
| V15 | Issue liên quan | #118 OPEN (CP06 activation, deferred); #119 CLOSED (CP07 design); #123 OPEN (CP07 impl); #124 MERGED. PR mở khác: #88, #40 (không liên quan CP08, không đụng). | `gh` |

### 1.1 Đối chiếu HANDOFF cũ (sửa trong cùng PR, chỉ docs)
`docs/agents/HANDOFF.md` mục "Current milestone" và "Next action" còn mô tả trạng thái *trước merge* ("implementation, one branch / one draft PR", baseline `b14675c`, "continue phase 2 on the same branch/PR", các migration "unmerged"). Bằng chứng hiện tại: PR #124 **MERGED** vào `main` `d21b0c1`, CI push 49633763286 2/2 PASS. Hai mục đó được viết lại; phần lịch sử phase/batch giữ nguyên (không xoá bằng chứng). Nhãn "unmerged so edited in place" trong tiêu đề phase cũ là *lịch sử* — hiện các migration CP07 đã ở `main` và **không được sửa tại chỗ nữa** (xem §14, R).

## 2. Xung đột yêu cầu cần Owner (không tự quyết)

- **[D] OD-1 — Auto có thời hạn?** `PRODUCT_REQUIREMENTS.md` §3 nguyên tắc 2 và FN08 nói Auto bền vững không hết hạn, cửa sổ `ends_at` (≤ 8h) chỉ là *legacy*; chỉ dẫn vận hành của dự án yêu cầu giữ Auto Publish **có giới hạn thời gian**. Thiết kế chọn mặc định **chặt hơn** thoả cả hai cách đọc: CP08 chỉ đánh giá mode hiệu lực qua hàm hiện có và, với kênh multi-channel, **yêu cầu cửa sổ Auto còn hạn** (`ends_at > now()`, ≤ 8h; persistent không đủ). Cho phép persistent là quyết định Owner riêng.
- **[D] OD-2** Người duyệt có được là tác giả (chỉnh tay) của revision không? Mặc định đề xuất: **không** (tách người sửa/người duyệt) — Owner xác nhận.
- **[D] OD-3** Ai được *xoá* Stop? Mặc định: manager HUB được **đặt** stop; chỉ Owner được **gỡ** stop HUB/nhóm; gỡ stop kênh: manager. Owner xác nhận.
- **[D] OD-4** Quota delivery CP08 cộng thêm hay thay `daily_quota` FN12 trên đường dynamic. Mặc định: **cả hai đều phải thoả** (hiệu lực = min), không đếm đôi.

## 3. Kiến trúc, ranh giới tin cậy

```
 Browser (user JWT, RLS)           Worker giao (principal riêng, D-3)        CP06 (sinh/QC/ảnh)
   │ approve / reject / stop          │ pq_claim_deliveries                          │ variants, revisions,
   ▼                                  ▼                                              │ snapshots, assets
 public.cp08_* RPC (SECURITY DEFINER, search_path='', authenticated + kiểm quyền HUB) │
   │                                  │ pq_begin_send ──► pq_h1_reason (CP06 gates) ◄┘
   │                                  │        └──► contentpilot_private.pq_send_authorization  ◄── CP08 thay thế stub
   ▼                                  ▼                         │ đọc: mode/window, stop, approval, quota, profile
 bảng private cp08_* (RLS, không grant) ◄───────────────────────┘ ghi (cùng tx): approval consumed, quota reserve
                                      │ commit `sending`
                                      ▼
                         Adapter (src/lib/publishing) ──mạng──► Provider  (TCB ngoài DB; DENY trong CP08 design)
```

Ranh giới: (T1) trình duyệt → RPC: không tin client, quyền do DB kiểm; (T2) worker → DB: chỉ gọi RPC có `can_run_delivery_worker`, không đọc bảng private; (T3) DB → adapter: *sau* commit `sending`, DB không còn kiểm soát được (đây là cửa sổ in-flight, §9); (T4) adapter → provider: ngoài phạm vi chứng minh; kết quả mơ hồ ⇒ `outcome_unknown`. Dữ liệu repo/RSS/nội dung sinh là **dữ liệu không tin cậy**; không thành chỉ dẫn.

## 4. Ngữ nghĩa mode và snapshot

Mode hiệu lực = `automation_mode(ws, project)` **đọc tại thời điểm `begin_send`**, không lưu ở lúc enqueue [A].

| Mode | Điều kiện gửi (mọi điều kiện đều phải đúng, cùng tx) |
|---|---|
| Off | Từ chối; delivery giữ `held` (`held_reason='mode_off'`). Thiếu cấu hình = Off. |
| Semi | Có approval `approved` đúng `(variant_id, revision, channel_id/destination, snapshot_id)`, chưa consumed, chưa revoked. |
| Auto | Revision `qc_pass` (H1) + cửa sổ Auto còn hạn (OD-1) + quota + không stop. Không cần approval. |

Chuyển Auto→Semi giữa chừng: delivery đã `queued` **không** gửi qua snapshot mode cũ — lúc `begin_send` mode là Semi, không có approval ⇒ `held('approval_required')` (CR09, test AC-N4). Chuyển →Off: deny + held; hàng đã `sending` tuân §9. Kênh/HUB mới tạo `enabled=false`, không kế thừa credential hay Auto (V6, nguyên tắc 3).

**Snapshot kênh đủ điều kiện đã chọn** = `cv_selection_channels` + `content_profile_snapshots` của CP06 (đã gắn vào delivery qua `snapshot_id`, FK restrict) [V]. CP08 **không tự chọn lại kênh**: kênh không có trong snapshot thì không có delivery. Kênh trong snapshot nhưng đã mất điều kiện lúc gửi (disabled, credential đổi, HUB/nhóm archived/stop) ⇒ H1/authorization từ chối, **không** thay kênh khác (fail closed, không fallback).

## 5. Sơ đồ trạng thái

### 5.1 Delivery (CP07, giữ nguyên; CP08 chỉ thêm *điều kiện* cho cạnh có sẵn)
```
held ──pq_release (CP08, MỚI, §6.4)──► queued ──claim──► leased ──begin_send[CP08 allow]──► sending ──finish──► sent
  ▲                                      ▲ │                │ stale/H1/deny                       ├► outcome_unknown ─► needs_manual
  └──────── held(reason) ◄───────────────┘ └─cancel─► cancelled                                    └► dead / reconciled_sent
```
Không cạnh mới; không đường nào từ `outcome_unknown/needs_manual` về `queued` ngoài `pq_reconcile_delivery` (E AND (S OR F)) ⇒ hiện bị từ chối [V12].

### 5.2 Approval (Semi) [A]
```
pending ──approve(manager)──► approved ──consume(begin_send, cùng tx)──► consumed
   │                              │ revoke / revision superseded / destination đổi
   └─reject──► rejected           └──────────────────────────────────► revoked
```
`consumed`, `rejected`, `revoked` là cuối (trigger chặn cạnh khác); approval của revision cũ không bao giờ chuyển sang revision mới.

### 5.3 Stop [A]
`inactive ──set_stop(manager+)──► active ──clear_stop(Owner/manager theo OD-3)──► inactive`; mỗi chuyển ghi audit append-only và tăng `version`.

## 6. Hợp đồng `pq_send_authorization` thật [A]

### 6.1 Chữ ký và tính chất
Giữ `(p_delivery_id uuid) returns text`; trả `'allow'` hoặc mã `deny:<code>`. Phải đổi `STABLE`→`VOLATILE` (vì ghi approval/quota) — thay đổi tính chất hàm là điểm rủi ro, cần test catalog. **Mặc định đóng:** thân hàm bắt đầu bằng kiểm `cp08_hub_settings.send_enabled`; hàng thiếu = deny. Bản implement **không** bật; công tắc `send_enabled` chỉ do migration/activation riêng sau gate §17.

### 6.2 Thứ tự kiểm (tất cả trong tx của `pq_begin_send`, khoá đã giữ theo V3)
1. Gate CP08 (`send_enabled` HUB) — thiếu ⇒ `deny:cp08_off`.
2. Stop: HUB, nhóm chứa kênh (qua `channel_group_members`), kênh — khoá SHARE theo thứ tự id; bất kỳ active ⇒ `deny:stopped_<scope>`.
3. Mode + cửa sổ (OD-1) — Off/hết hạn ⇒ deny.
4. Eligibility lại: `hubs.status`, `channel_groups.status`, kênh enabled/active/credential/target (đã có phần trong H1; CP08 bổ sung HUB/nhóm).
5. Hồ sơ/giới hạn hệ thống: độ dài/định dạng theo snapshot profile (CP05 system rules) tính lại trên revision đang gửi.
6. Image gate: tái khẳng định H1 `no_valid_image`/`asset_rights` (CP08 không nới).
7. Semi: `FOR UPDATE` approval khớp đúng bộ khoá; đánh dấu `consumed_by_delivery` (cùng tx ⇒ hoặc cùng commit `sending` hoặc cùng rollback).
8. Quota (§8): đặt chỗ nguyên tử cho delivery-attempt (và kiểm trần HUB/nền tảng/kênh).
9. Dedup từng kênh: không tồn tại delivery thành công/`sending`/`outcome_unknown` khác cho `(hub, story, channel, epoch)` (khoá idempotency CP07 đã UNIQUE ⇒ đây là kiểm lại phòng thủ).

### 6.3 Fail-closed
Bất kỳ lỗi, NULL, hàng thiếu, hoặc ngoại lệ trong thân hàm ⇒ không `'allow'` (bọc `exception when others → deny:internal`; tx vẫn rollback ở V3 nên không để lại trạng thái nửa vời). Hàm chỉ có **một** return `'allow'` ở cuối.

### 6.4 Hệ quả và khoảng trống cần thiết kế
- **G1 (V3):** từ chối bằng `raise` làm rollback — không lưu lý do. Đề xuất [A]: `pq_begin_send` (migration mới, `CREATE OR REPLACE`, cần QC coordinator vì sửa mã CP07 đã nghiệm thu) ánh xạ `deny:*` có thể phục hồi thành `held(reason)` + audit giống nhánh `h1_stale`, còn `deny:stopped_*`/`cp08_off` giữ `raise` để không ghi gì. Nếu không sửa CP07: denial không có lý do lưu (chấp nhận được nhưng khó vận hành) — **[D] DR-5**.
- **G2 (V2):** cần RPC `pq_release` (Owner/manager): `held→queued` chỉ khi `pq_release_authorization='allow'` (kiểm mode/stop/approval tồn tại), không bỏ qua `begin_send`.
- **G3:** thứ tự khoá hợp nhất (mở rộng N-H1 của CP07): `pq_hub_settings` → `cv_variants` → `pq_deliveries` → `pq_leases` → `cp08_stops` (theo id tăng) → mode row → `cp08_approvals` → `cp08_quota_*` (theo scope id tăng). Mọi RPC ghi CP08 (`set_stop`, `approve`, `revoke`, `set_mode` hiện có) phải theo cùng thứ tự; test deadlock 5 session như CP07.

## 7. Snapshot và race theo revision [A]

| Race | Cơ chế | Kết quả bắt buộc |
|---|---|---|
| Duyệt vs `pq_supersede_revision` | approve khoá `cv_variants` SHARE rồi kiểm `active_revision = approval.revision`; supersede dùng khoá của CP07 | Thắng-trước: approve thấy revision cũ ⇒ `revision_not_active`; hoặc approve commit trước ⇒ supersede revoke approval (cùng tx) |
| Duyệt vs `begin_send` | approval `FOR UPDATE` trong authorization | Đúng một: gửi (consumed) hoặc approval bị thu hồi ⇒ held |
| Hai worker cùng consume một approval | `consumed_by_delivery` unique + FOR UPDATE | Một thắng, một `held('approval_required')` |
| Sửa tay (revision mới) sau khi duyệt | H2: revision mới phải QC lại; approval cũ không áp dụng | Không bao giờ gửi bản chưa duyệt qua approval cũ |
| Đổi snapshot/profile giữa enqueue và send | `snapshot_id` bất biến trên delivery; H1 `snapshot_mismatch` | held `h1_stale` |
| Đổi mode/stop sau claim | Đọc tại `begin_send` (không cache) | deny |

Approval gắn băm nội dung revision + `destination` (kênh) + `snapshot_id`; đích đổi (retarget) ⇒ approval vô hiệu.

## 8. Quyền sở hữu quota [A]

Ba quota **độc lập** (SYSTEM_ARCHITECTURE §8), vòng đời reserve → consume | release, đặt chỗ nguyên tử bằng `UPDATE … SET reserved=reserved+1 WHERE reserved+used < cap RETURNING` (không đọc-rồi-ghi):

| Quota | Chủ sở hữu | Đơn vị | Reserve / consume / release |
|---|---|---|---|
| source | CP06 selection (không đổi) | story duy nhất/ngày | khi chọn story; CP08 **không** ghi |
| variant | CP06 budget/ledger (H3, không đổi) | variant sinh | trước lời gọi LLM; CP08 **không** ghi |
| delivery | **CP08** (`cp08_quota_ledger`, private) | mỗi lần *gọi gửi*, kể cả retry | reserve trong `pq_send_authorization`; consume khi commit `sending`; release khi tx rollback (deny) — tự động vì cùng tx |

- Retry cùng delivery tốn thêm quota delivery, **không** tốn source/variant. `outcome_unknown` giữ `consumed` (bảo thủ) tới khi đối soát xác định; không tự release.
- Phạm vi trần: theo HUB, nền tảng, kênh (+ `daily_quota` FN12 theo project, OD-4). Ngày Asia/Dubai. Trần cứng nằm ở bảng cấu hình tương tự `pq_config_cap`; không nâng quá trần.
- Chỉ số "thành công" đếm riêng, không dùng làm cap. KPI hiển thị lấy từ dữ liệu thật; thiếu = "unknown", không bịa.
- Lock đặt chỗ theo thứ tự scope id tăng (G3) để hai kênh cùng HUB không deadlock.

## 9. Ngữ nghĩa Stop và ranh giới in-flight không tránh được

- Scope: HUB, nhóm, kênh, cộng mode Off hiện có (V7). Đặt stop lấy `FOR UPDATE` trên hàng stop; `begin_send` lấy SHARE (§6.2) ⇒ sau khi `set_stop` commit, **không** `begin_send` mới nào trả `allow`; `begin_send` đã commit trước đó thì đã `sending`.
- **Ranh giới không loại được:** giữa commit `sending` và byte ghi ra socket, Stop có thể bật; request đã rời đi không thu hồi được. Tài liệu **không hứa** "0 lời gọi sau thời điểm stop theo đồng hồ" và không coi timeout HTTP là bảo vệ. Cam kết kiểm thử được: *sau khi worker quan sát stop (hoặc `begin_send` bị từ chối) không có lần gửi mới nào bắt đầu*; lần gửi in-flight đã rời đi được đối soát (kết quả `unknown` ⇒ `outcome_unknown`).
- **Tuỳ chọn O-1 [D]:** kiểm lại stop **ngay trước** `fetch` bằng RPC đọc `cp08_send_still_allowed`. Giảm cửa sổ, **không xoá**. Nếu deny, worker không có observation an toàn trong CP07 để chốt "chưa gửi" (finish chỉ có `sent|rejected|credential_invalid|connect_failed|rate_limited|unknown`) ⇒ cần RPC mới `pq_abort_before_call` (CP07 amendment, Owner/QC duyệt). Mặc định thiết kế: **không** O-1; chấp nhận cửa sổ và đối soát.
- Stop không huỷ `sending`; stop kênh không đổi trạng thái kênh khác (cô lập lỗi CR10).

## 10. H1, QC, ảnh, profile, quyền

- H1/QC/ảnh/rights: dùng nguyên `pq_h1_reason` [V4]; CP08 không nới điều kiện nào và không có đường bỏ qua ảnh (AC04: 0 delivery thành công thiếu `image_evidence` hợp lệ).
- Profile CP05: tính lại giới hạn hệ thống theo snapshot trên revision đang gửi; rule `mandatory`/system không bị tầng thấp gỡ (CR06, không đổi).
- Quyền (theo CP03/CP04): `viewer` đọc; `manager` HUB: approve/reject/revoke, set stop, cancel, release; `Owner`: bật Auto, gỡ stop HUB/nhóm (OD-3), repost, reconcile. Mọi RPC `security definer`, `search_path=''`, revoke `public/anon/service_role`, kiểm `hub_access_role` bên trong; Server Action/Route Handler gọi `requireUser()` trước.
- Repost: chỉ qua thao tác repost được uỷ quyền riêng (tăng `epoch`, CR10) — CP08 không thêm đường gửi lần hai.

## 11. Bằng chứng nhà cung cấp E/F và không blind retry

- E (tra cứu chỉ-đọc xác nhận không có post) và F (provider ép idempotency/fencing) **[U]**; CP08 không thay đổi điều đó. Kết quả: requeue từ `outcome_unknown` luôn bị từ chối (V12); CP08 **không** thêm retry/auto-requeue/resend dựa trên timeout.
- Retry chỉ cho `connect_failed` (chưa mở kết nối) theo CP07 §4.5; 429 chỉ retry khi `provider_429_rejects_<platform>`=1 (mặc định 0, và chỉ bật sau khi xác minh tài liệu chính thức).
- Không nêu giới hạn rate/idempotency của provider như sự thật: mọi số liệu là *giá trị khởi điểm cấu hình được*, hạ được, không nâng quá trần cứng.

## 12. Định danh và least privilege

| Định danh | Quyền | Không có |
|---|---|---|
| Người dùng (JWT) | RPC approve/reject/stop theo vai HUB; RLS đọc | ghi trực tiếp bảng; credential |
| Worker giao (principal riêng, D-3) | `pq_claim/begin_send/finish/heartbeat`; đọc credential qua đường CP04 riêng của worker | quyền approve/stop/quota; đọc bảng private; service-role |
| Worker sinh (riêng) | envelope sinh CP07 | gửi |
| Hàm authorization | `SECURITY DEFINER` nội bộ, không grant API | gọi từ ngoài |
Không dùng service-role ở bất kỳ đâu; nếu cần nâng quyền chỉ qua hàm `SECURITY DEFINER` có kiểm tường minh (CLAUDE.md). Không provision principal/credential thật trong CP08.

## 13. Chiến lược test mock-only

- Publisher giả triển khai `PublisherAdapter` (V10) trong test, có **bộ đếm lời gọi**; mọi case deny khẳng định đếm = 0. Lỗi giả: connect/429/5xx/401/TLS/timeout theo CP07 §4.5.
- DB: thay hook bằng bản test **chỉ trong DB disposable** (như CP07 E/F); test tĩnh bảo đảm thân hàm `cp08_*` không có mạng/LLM (strip comment `--` trước khi regex — bài học CP07).
- Race: nhiều session thật, `pg_stat_activity` xác nhận BLOCKED, ≥200 vòng/case, kỷ luật đếm như CP07 (vòng = một cuộc đua ép thứ tự).
- Không test chạm provider/mô hình thật, RSS live, hoặc gửi mạng xã hội. Unit TS: `npm run check`; DB: `npm run test:db` (PR CI PG17 là bằng chứng chính thức).

## 14. Rollback và tương thích legacy

- Chỉ **thêm** (additive): bảng/hàm `cp08_*` mới; không sửa migration đã áp dụng (CP07 ở `main`) — sửa hành vi CP07 chỉ bằng migration mới (`CREATE OR REPLACE`) có down script khôi phục chính xác thân hàm cũ.
- Down: `supabase/rollback/<ts>_cp08_*_down.sql` chạy **trước** down của CP07; khôi phục `pq_send_authorization`/`pq_release_authorization` về stub DENY, bỏ bảng CP08; FK `restrict` ⇒ down từ chối nếu còn dữ liệu approval/quota (đúng tinh thần CP06/07). Test: fingerprint catalog trước/sau, apply/down/apply, dữ liệu CP06/07 nguyên vẹn, vòng lặp bao phủ của `cp04/05/06/07_rollback.sh` chỉ bỏ đúng tên file CP08 thuộc script của nó (không nới).
- Tắt tức thì không mất dữ liệu: `cp08_hub_settings.send_enabled=false` hoặc mode Off hoặc stop; hook về DENY ⇒ về trạng thái CP07 hiện tại.
- Legacy FN12 một kênh (`claim_sports_auto_publish`, `claim_social_deliveries`, `route_send_state`, `sports_delivery_routes`) **không bị sửa**; test hồi quy R-4/`99za_cp07_r4_legacy_unchanged.sql` + e2e legacy phải còn xanh; không dual delivery (đích legacy inert khi route dynamic sở hữu project, V7).

## 15. Mã nghiệm thu và ma trận test (đề xuất; chưa có test nào được viết)

Truy vết: CR04, CR09, CR10, roadmap CP08. Mỗi dòng: ID → yêu cầu → loại test.

| ID | Khẳng định | Loại |
|---|---|---|
| P-1 | Auto: variant `qc_pass` + cửa sổ còn hạn + quota ⇒ `allow`, 1 attempt | DB |
| P-2 | Semi: approval đúng bộ khoá ⇒ allow; approval consumed trong cùng commit `sending` | DB |
| P-3 | Semi duyệt từng bài, hàng loạt có xác nhận, duyệt một phần: chỉ phần được duyệt & còn hợp lệ gửi | DB |
| P-4 | Từ chối rồi duyệt lại / sửa tay ⇒ revision mới QC lại rồi duyệt lại | DB |
| P-5 | Một kênh: hành vi y hệt FN12 (hồi quy R-4) | DB+e2e |
| P-6 | Quota delivery reserve→consume; tx rollback ⇒ release | DB |
| N-1 | Mode Off/thiếu cấu hình ⇒ deny, mock count=0 | DB+mock |
| N-2 | Auto→Semi sau claim ⇒ held `approval_required` (không dùng snapshot mode cũ) | DB |
| N-3 | Approval revision cũ / destination khác / snapshot khác / đã revoked/consumed ⇒ deny | DB |
| N-4 | Stop HUB / nhóm / kênh (mỗi scope) ⇒ deny; kênh khác không bị đổi trạng thái | DB |
| N-5 | Kênh disabled/archived, HUB/nhóm archived, credential đổi ⇒ deny, không fallback kênh khác | DB |
| N-6 | Thiếu ảnh/rights ⇒ deny; 0 delivery thành công thiếu `image_evidence` | DB |
| N-7 | Vượt trần delivery (HUB/nền tảng/kênh/FN12 daily) ⇒ deny, không vượt dù song song | DB |
| N-8 | Dedup: revision mới không cho lần gửi thành công thứ hai cùng kênh; repost cần thao tác riêng | DB |
| N-9 | Lỗi 5xx/401 mock ở kênh A không đổi trạng thái kênh B (chaos) | DB+mock |
| N-10 | Hook trả giá trị lạ/NULL/ngoại lệ ⇒ không allow (fail-closed) | DB |
| N-11 | Không đường requeue từ `outcome_unknown` khi E/F vắng; không retry do timeout | DB |
| N-12 | `anon`/`authenticated` thường/worker sai không gọi được RPC `cp08_*` và hook; RLS HUB chéo bị chặn | DB |
| N-13 | Không secret/credential/body trong audit/log/DLQ (quét canary như CP07 N-8) | DB |
| N-14 | Thân hàm `cp08_*` không mạng/LLM; mock model/network counter = 0 | tĩnh+mock |
| N-15 | Kênh/HUB mới `enabled=false`, không kế thừa Auto/credential | DB |
| C-1 | approve vs supersede (đảo thứ tự) ⇒ đúng một kết cục | race ≥200 |
| C-2 | hai worker consume cùng approval ⇒ một gửi | race |
| C-3 | `set_stop` vs `begin_send` ⇒ không `allow` sau khi stop commit | race |
| C-4 | đặt chỗ quota song song ≤ trần; hai kênh cùng HUB không deadlock | race |
| C-5 | `set_mode` Auto→Semi/Off vs `begin_send` | race |
| C-6 | kill backend giữa authorization và commit ⇒ không approval consumed nửa vời, quota không rò | race |
| C-7 | hammer 5 session hỗn hợp, thứ tự khoá G3, không deadlock | race |
| S-1 | In-flight: stop bật sau commit `sending` ⇒ tài liệu hoá, đối soát, không tuyên bố 0 tuyệt đối | DB+mock |
| R-1 | down→up: fingerprint catalog, dữ liệu CP06/07 nguyên vẹn, hook về DENY | rollback |
| R-2 | CP04–07 rollback scripts không bị nới | rollback |
| R-3 | legacy FN12 suites + `99za` xanh | CI |
| R-4 | down refuse khi còn dữ liệu approval/quota (restrict) | rollback |
| UI-1 | Màn duyệt Semi & điều khiển Stop: Light/Dark/System, desktop+mobile, bàn phím, không KPI bịa | e2e/UI |

Thiết kế yêu cầu test ở PG17 CI trên đúng head PR; test local PG khác phiên bản chỉ là phụ.

## 16. Chia giai đoạn implement (chỉ sau QC độc lập + Owner GO implement riêng)

1. Schema + RLS + công tắc `send_enabled` (đóng) + stop tables + audit + down + DB tests; hook vẫn DENY.
2. Approval Semi (RPC, state trigger, race với supersede) + `pq_release`.
3. Stop HUB/nhóm/kênh + quota delivery ledger + trần.
4. `pq_send_authorization` thật **chỉ chạy được khi `send_enabled`**, mặc định đóng; tests mock + race ≥200 + rollback; `CP08_ACCEPTANCE.md`.
5. UI (Semi approval queue, Stop, hiển thị mode) theo Design System V1.0 — skill thiết kế riêng, không phá Content Studio.
Mỗi bước không entrypoint/cron/worker thật; mỗi bước một checkpoint, CI đúng head, QC độc lập.

## 17. Blocker và cổng kích hoạt hoãn (không bước nào được coi là đạt)

- #118 (CP06 activation) còn OPEN: D-8, D-13, quyền tái dùng nguồn, Humanizer bound, đánh giá người, TLS peer, PG partial call-cap.
- E/F provider evidence; giới hạn rate chính thức của từng nền tảng; hosting/runtime worker; provisioning principal worker giao/sinh và đường đọc credential riêng; benchmark hạ tầng thật.
- Quyết định Owner: OD-1..OD-4, DR-5 (sửa `pq_begin_send` để lưu lý do), O-1 (kiểm trước `fetch` + `pq_abort_before_call`). Phụ lục UX §19 được Owner duyệt hướng UX nhưng **không** giải quyết các quyết định này.
- Activation riêng: bật CP06 → bật CP07 → `send_enabled` CP08 → từng HUB/kênh; mỗi bước cần Owner GO; merge ≠ deploy ≠ activation.

## 18. Sổ đăng ký rủi ro

| Rủi ro | Giảm thiểu |
|---|---|
| Đổi `STABLE`→`VOLATILE` hoặc sửa `pq_begin_send` phá bất biến CP07 | migration mới + test catalog/regression CP07 toàn bộ + QC |
| Deadlock do thứ tự khoá mới | G3 + test hammer |
| Hai quota (CP08 + FN12 daily) lệch | OD-4: min, không đếm đôi; test tổng |
| Cửa sổ in-flight bị hiểu nhầm là "đã chặn" | §9 ghi rõ; test S-1 |
| Cấu hình Auto persistent vượt ý định thời hạn | OD-1 mặc định chặt |
| Nhầm lẫn nhãn "unmerged" cũ trong HANDOFF | §1.1 sửa mục hiện hành |

## 19. Phụ lục UX/IA — Channel Management, Content Profile, Channel Automation (Owner đã chốt hướng UX; chỉ thiết kế)

**Phạm vi phê duyệt:** Owner duyệt *hướng UX/IA* này. Việc đó **không** phải duyệt OD-1..OD-4, DR-5, O-1 (vẫn **[D] chưa quyết**, xem §2/§17), **không** phải duyệt implement, merge, activation hay bật gửi thật. CP06/CP07 Off; E/F = DENY; CP08 real send = DENY. Không quyền mới, không nới trần quota/mode. Mọi UI dưới đây là **[A] đề xuất**, chưa có code.

### 19.1 Hiện trạng điều hướng/route/quyền [V] (đọc từ source)

| Mục | Sự thật | Nguồn |
|---|---|---|
| Sidebar | Nhóm `Social Automation`: Newsroom (`/w/:ws/news`), Auto Post (`/w/:ws/automation`, chỉ khi `automationAvailable`), Bài chờ duyệt (`/w/:ws/approvals`, kèm số chờ duyệt thật). Nhóm `Control Center`: "Quản lý kênh" (`/w/:ws/hubs/:hub/channels`) và "Thiết lập nội dung" (`/w/:ws/hubs/:hub/profiles`), mỗi HUB được phép một mục, thêm hint tên HUB khi >1 HUB; testId `nav-channels-<hub>`, `nav-profiles-<hub>`. | `src/app/w/_components/workspace-nav.tsx` |
| Quyền Control Center | `channelHubs` quyết định ở server bằng `hub_access_role` (Owner = mọi HUB; Admin/Member chỉ HUB được cấp). Không quyền ⇒ **không có mục** (không "sắp có"); trang trả 404. `canManage/canEdit = role==='manager'`; viewer chỉ đọc. | `workspace-nav.tsx`; `hubs/[hubId]/channels/page.tsx`, `.../profiles/page.tsx` |
| Auto Post hiện có | `/w/:ws/automation`: chọn mode Off/Semi/Auto, `daily_quota` 1..120, scoring, route giao, `emergencyStop`; `canManage` = owner/admin ở cấp workspace; đọc danh sách kênh chỉ khi `owner`. | `automation/page.tsx`, `automation/actions.ts` |
| Nhãn bị test khoá | `workspace-nav.test.tsx` kiểm nhãn "Quản lý kênh", "Thiết lập nội dung" và thứ tự nhóm; `rollback.test.tsx` kiểm đường lui `CONTROL_CENTER_ENTRY=off`. | các file test này |
| Kế thừa | HUB → Platform → Brand → Channel (CP04/CP05) đã có; không đổi. | CP04/CP05 |

### 19.2 IA đề xuất [A]

**Control Center** (giữ vị trí, quyền, route; chỉ đổi *nhãn + mô tả* hiển thị):

| Nhãn mới | Mô tả (nguyên văn Owner) | Route | Ghi chú |
|---|---|---|---|
| **Channel Management** (cũ: Quản lý kênh) | Quản lý, kết nối và phân nhóm các kênh theo brand, nền tảng mạng xã hội. | giữ `/hubs/:hub/channels` | chỉ đổi nhãn/tiêu đề/mô tả; testId giữ nguyên |
| **Content Profile** (cũ: Thiết lập nội dung) | Cài đặt nội dung theo từng profile, tùy biến văn phong, giọng điệu, độ dài, emoji, hashtag, CTA... | giữ `/hubs/:hub/profiles` | chỉ đổi nhãn/tiêu đề/mô tả; chức năng/quyền CP05 giữ nguyên |

Không đổi route ⇒ không redirect, không gãy bookmark/link. Test nav/trang chỉ cập nhật chuỗi nhãn (không làm yếu assertion về quyền/thứ tự).

**Social Automation** — 4 mục **cùng cấp**, thứ tự: Newsroom / **Channel Automation** (mới) / Auto Post / Bài chờ duyệt. Route đề xuất cho mục mới: `/w/:ws/channel-automation` [A] (cấp workspace như `/automation`, lọc HUB bằng `?hub=`); tên route là đề xuất, QC có thể đổi trước implement. Mục chỉ hiện cho người có ít nhất một HUB được phép (cùng nguồn `hub_access_role`), không có "sắp có".

### 19.3 Ranh giới sở hữu (một nguồn dữ liệu, không CRUD trùng)

| Khu vực | Sở hữu duy nhất | Không được làm |
|---|---|---|
| **Channel Management** | vòng đời kênh (tạo/archive/enable), kết nối, credential, nhóm kênh | — |
| **Channel Automation** | *cấu hình theo kênh*: tham gia automation, mode cấu hình (Off/Semi/Auto), lịch/tần suất, quota theo kênh — **chỉ trong khuôn khổ hợp đồng mode/quota đã duyệt** (§4, §8; OD-1, OD-4 còn mở) | tạo/sửa/xoá kênh, đổi credential, đổi nhóm, tự đặt trần mới |
| **Auto Post** | điều phối tổng thể, hàng đợi/trạng thái, **Emergency Stop HUB** (§9), mode/quota project hiện có | sửa cấu hình từng kênh; quản lý kênh |
| **Bài chờ duyệt** | duyệt Semi theo `(variant_revision, destination)` (§5.2) | — |

Channel Automation **tham chiếu cùng `social_channels.id`** (không bảng kênh thứ hai, không sao chép tên/nền tảng/trạng thái). Nơi lưu cấu hình theo kênh là quyết định schema của phase implement (**chưa thiết kế DDL ở đây**). Channel Automation hiển thị tên/nền tảng/nhóm/health **chỉ đọc** + link "Mở trong Channel Management"; Channel Management hiển thị tóm tắt automation **chỉ đọc** + link sang Channel Automation; Auto Post hiển thị tóm tắt chỉ đọc + link tới Channel Automation.

### 19.4 Phân biệt bắt buộc: cấu hình ≠ mode hiệu lực ≠ stop cấp trên

Mỗi dòng kênh hiển thị **ba lớp tách rời, không gộp thành một nhãn**:

1. **Cấu hình theo kênh** (chỉnh được): tham gia?, mode cấu hình, lịch, quota.
2. **Mode hiệu lực** (chỉ đọc, tính bằng hàm hiện có/hợp đồng §4): kết quả sau khi áp mode project/HUB, cửa sổ Auto (OD-1), quota min (OD-4). Có thể **thấp hơn** cấu hình (vd. cấu hình Auto nhưng hiệu lực Off).
3. **Chặn do cấp trên** (chỉ đọc): Emergency Stop HUB/nhóm/kênh (§9), HUB/nhóm archived, kênh disabled/credential không hợp lệ (H1). Hiển thị *lý do* thật; không đọc được ⇒ "Không xác định", **không** đoán.

Cấu hình **không** ghi đè stop, mode project, trần 8 giờ hay quota; UI không có điều khiển nâng trần/vượt cấp. Lưu cấu hình không tạo quyền mới: quyền ghi theo quyền hiện có (HUB `manager`; bật Auto vẫn Owner theo §10), **không thêm role/permission**. Copy UI không được nói "đang chạy Auto" khi chỉ là cấu hình.

### 19.5 Trạng thái UX (desktop + mobile; Light/Dark/System; Premium Sports SaaS, Design System V1.0)

- **Loading** (skeleton, không số giả); **Empty** ("Chưa có kênh" + link Channel Management, không CTA tạo kênh ở Channel Automation); **Error** (thông báo chung, không lộ lỗi DB, giữ bộ lọc); **Forbidden/404** (không quyền ⇒ không mục menu, trang 404 như hiện nay); **Read-only** (viewer thấy cấu hình + hiệu lực, không điều khiển); **Stopped** (banner stop cấp trên + lý do + ai/khi nào nếu đọc được); **Conflict** (theo `version`: báo tải lại, không ghi đè); **Blocked-by-parent** (cấu hình vẫn sửa được nhưng chip "Bị chặn bởi …").
- **Không counter giả:** chỉ hiện số đến từ truy vấn thật (vd. số bài chờ duyệt hiện có); chưa đọc được ⇒ "—". Cấm mock KPI/tiến độ.
- Mobile: bảng → danh sách thẻ; hành động hàng loạt trong sheet; vùng chạm ≥44px; focus/aria như drawer hiện có.

### 19.6 Phân trang, lọc, hàng loạt

- **Phân trang** `?page=` với hằng số kích thước cố định (≤100/trang, kiểu `PROFILE_PAGE_SIZE`), thứ tự ổn định (`name, id`); tổng số chỉ khi có truy vấn count thật. Lọc: HUB, nhóm, nền tảng, trạng thái cấu hình, "bị chặn bởi cấp trên"; tìm tên đã sanitize.
- **Bulk:** chọn nhiều kênh **trong trang hiện tại** (không "chọn tất cả mọi trang"); thao tác: bật/tắt tham gia, đặt mode cấu hình, lịch/tần suất, quota. Mọi thao tác qua **một RPC có kiểm quyền từng kênh**, tối đa N kênh/lượt (N ≤ kích thước trang), idempotent, có audit; kênh không đủ quyền bị loại và báo rõ. Chọn "tất cả-hoặc-không" hay báo từng kênh là chi tiết chốt ở implement. Không bulk vượt trần; không bulk tạo/xoá kênh, credential, nhóm (thuộc Channel Management).

### 19.7 Tiêu chí nghiệm thu UX (đề xuất; chưa có test nào được viết)

| ID | Yêu cầu | Loại |
|---|---|---|
| UX-01 | Nhãn/mô tả Channel Management & Content Profile đúng nguyên văn Owner; route/testId cũ giữ nguyên | unit/render |
| UX-02 | Quyền mục Control Center không đổi (Owner / Admin-granted / Member-viewer / no-grant ⇒ không mục + 404) | unit + e2e |
| UX-03 | Social Automation có 4 mục cùng cấp đúng thứ tự; legacy (`CONTROL_CENTER_ENTRY=off`) giữ nhãn/nhóm cũ | unit (rollback.test) |
| UX-04 | Không CRUD kênh/credential/nhóm trong Channel Automation; không route ghi trùng Channel Management | review + test route |
| UX-05 | Channel Automation dùng cùng `social_channels.id`; không bảng/cột sao chép tên/nền tảng/trạng thái | DB schema test |
| UX-06 | Ba lớp hiển thị tách; cấu hình Auto + stop ⇒ hiệu lực "Bị chặn", không nhãn "đang chạy" | render |
| UX-07 | Lưu cấu hình không vượt trần mode/quota/8h/stop (server từ chối; UI không đưa lựa chọn) | DB + unit |
| UX-08 | Viewer chỉ đọc; thiếu quyền ghi ⇒ RPC từ chối; không role/permission mới | DB/RLS |
| UX-09 | Phân trang ổn định; bulk giới hạn N, kiểm quyền từng kênh, audit, không vượt trang | unit + DB |
| UX-10 | Trạng thái loading/empty/error/forbidden/stopped/conflict + Light/Dark/System + mobile | render + e2e smoke |
| UX-11 | Không số giả: counter đến từ truy vấn; thiếu dữ liệu ⇒ "—" | render |
| UX-12 | Regression: CP04, CP05 (kế thừa HUB→Platform→Brand→Channel), Content Studio cũ, Auto Post FN08–FN12, approvals, test CP06/CP07 không đổi | CI đầy đủ |
| UX-13 | `send_enabled`/CP06/CP07 vẫn Off; không đường gửi thật mới | catalog/DB test |

### 19.8 Ngoài phạm vi phụ lục

Không đụng module không liên quan; không workflow/config/Vercel/Supabase; không migration/schema/runtime trong PR này; không gọi mạng/live/RSS/social; không secret. Quyết định còn mở không đổi: OD-1, OD-2, OD-3, OD-4, DR-5, O-1.

## 20. Xác minh tài liệu này

Chỉ docs. Phụ lục §19 (UX/IA): đã đọc `workspace-nav.tsx`, `workspace-nav.test.tsx`, `automation/page.tsx`, `hubs/[hubId]/channels|profiles/page.tsx` để ghi route/quyền hiện có. Đã đọc: HANDOFF, PRODUCT_ROADMAP/REQUIREMENTS, SYSTEM_ARCHITECTURE §8, CP06/CP07 design + acceptance, migrations CP04.1/CP07/FN08, `adapter.ts`, và xác minh `gh` (#124 merged, CI 49633763286, #118/#119/#123). Chưa chạy `npm run check`/DB test cục bộ (chỉ đổi markdown; CI PR là bằng chứng). Không gọi mạng ngoài GitHub API chỉ-đọc; không secret.
