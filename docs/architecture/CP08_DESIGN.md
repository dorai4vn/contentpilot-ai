# CP08 — Multi-Channel Auto Post (DESIGN ONLY)

Trạng thái: **bản thiết kế để coordinator QC độc lập (rev. 4: sửa 6 điểm QC độc lập trên head `21db798` — atomicity authorization/subtransaction, cap FN12 gộp theo project/ngày, fence G1, bù quota/late success sau abort, thứ tự phase, §16 gồm Channel Automation + tích hợp mock; không thêm quyết định chính sách Owner mới; vẫn chỉ thiết kế).** Không implement, không migration, không thay đổi runtime/config/workflow.
Baseline: `main` `d21b0c1dd5752afd302bbe829b5081b45696a6c5` (PR #124 merged 2026-12-15T19:58:31Z; CI push 49633763286, 2/2 PASS, đã xác minh bằng `gh`).
Issue: #139. Roadmap: `docs/product/PRODUCT_ROADMAP.md` mục CP08. Yêu cầu: CR04, CR09, CR10 trong `docs/product/PRODUCT_REQUIREMENTS.md`.

Nhãn: **[V]** đã xác minh trong source/migration/doc tại baseline; **[A]** đề xuất (chưa tồn tại); **[U]** chưa xác minh, coi như *không có* cho tới khi có bằng chứng; **[D]** quyết định Owner (rev. 3: OD-1..OD-4, DR-5, O-1 đã chốt hướng thiết kế, xem §2; nhãn [D] hiện không còn mục mở).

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

## 2. Quyết định Owner đã chốt (rev. 3) — chốt hướng thiết kế, KHÔNG phải GO implement

Owner đã chốt sáu quyết định kỹ thuật (bảng khuyến nghị, ChatGPT "chốt"). Chỉ chốt **hướng thiết kế**; implement, merge, activation, gửi thật vẫn cần Owner GO riêng. Không quyết định nào cấp role/permission mới hay nới trần.

| ID | Quyết định đã chốt | Áp dụng |
|---|---|---|
| **OD-1** | Auto **bền vững (persistent) được phép**, với **opt-in tường minh** bởi người có quyền hiện có (ghi ai/khi nào), và luôn chịu lịch/tần suất/quota đã cấu hình, mode cấp trên và mọi Emergency Stop. **Cửa sổ có thời hạn FN12 (≤ 8 giờ, ràng buộc `persistent or ends_at <= starts_at + 8h` trong `20261128090000_sports_automation_modes.sql`) giữ nguyên, không đổi lặng lẽ.** Hai loại phải phân biệt ở audit, DB và UI. | §4, §6.2(3), §19.4 |
| **OD-2** | manager/Owner **được tự duyệt** revision/đích do chính mình chỉnh tay, trong quyền hiện có; **audit bắt buộc**; cổng **QC độc lập (H1 `qc_pass`) không đổi**; sửa tay ⇒ revision mới ⇒ approval cũ mất hiệu lực. | §5.2, §7 |
| **OD-3** | **Owner** gỡ stop HUB/nhóm; **manager được uỷ quyền** chỉ gỡ stop **kênh trong phạm vi của mình**; **không bao giờ** override stop cấp trên. | §5.3, §9, §10 |
| **OD-4** | Hiệu lực quota = **min(trần CP08, `daily_quota` FN12)**; đặt chỗ + quyết toán nguyên tử; định nghĩa tường minh source/variant/delivery; không đếm đôi. | §8 |
| **DR-5** | Duyệt **thiết kế** sửa hẹp `pq_begin_send` (migration mới) lưu lý do từ chối đã làm sạch + audit, **không rollback** denial phục hồi được; không attempt/không gọi provider/không lộ thông tin nhạy cảm; lỗi uỷ quyền cứng giữ nguyên. | §6.4 G1 |
| **O-1** | Duyệt **thiết kế** kiểm lại stop ngay trước khi gọi provider + `pq_abort_before_call`: chỉ chứng minh abort *trước* lời gọi bởi worker có fence hợp lệ; không chắc chắn giả; không blind retry; crash/mơ hồ ⇒ bảo thủ; thừa nhận race tới socket; mock-only. | §9, §6.4 G4 |

Còn **chưa** quyết/chưa đạt (xem §17): mọi cổng kích hoạt (#118, E/F, rate chính thức, hosting worker, provisioning principal, benchmark hạ tầng thật), tên route UX, DDL nơi lưu cấu hình theo kênh.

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

Mode hiệu lực = `automation_mode(ws, project)` **đọc tại thời điểm `begin_send`**, không lưu ở lúc enqueue [A]. Mode hiệu lực luôn ≤ min(cấu hình kênh, mode project/HUB) và bị stop chặn; **persistent ≠ timed** (OD-1): audit ghi loại Auto đã dùng (`auto_timed|auto_persistent`); persistent không bao giờ miễn lịch, quota hay stop.

| Mode | Điều kiện gửi (mọi điều kiện đều phải đúng, cùng tx) |
|---|---|
| Off | Từ chối; delivery giữ `held` (`held_reason='mode_off'`). Thiếu cấu hình = Off. |
| Semi | Có approval `approved` đúng `(variant_id, revision, channel_id/destination, snapshot_id)`, chưa consumed, chưa revoked. |
| Auto | Revision `qc_pass` (H1) + **một trong hai** nguồn Auto (OD-1): (a) *Auto có thời hạn* — cửa sổ FN12 `persistent=false`, `ends_at > now()`, ≤ 8 giờ (legacy, giữ nguyên); (b) *Auto bền vững* — cửa sổ `persistent=true, ends_at='infinity'` (hàm `automation_mode` hiện có đã biểu diễn) do opt-in tường minh — **và** kênh được cấu hình tham gia + lịch/tần suất cho phép + quota + không stop. Không cần approval. |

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
`consumed`, `rejected`, `revoked` là cuối (trigger chặn cạnh khác); approval của revision cũ không bao giờ chuyển sang revision mới. **OD-2:** `approve` cho phép người duyệt = người vừa chỉnh tay revision đó (manager/Owner, trong quyền hiện có, không role mới); hàng approval lưu `approver_id`, `revision_author_id`, `self_approved` (suy ra phía server, không do client gửi) + audit append-only bắt buộc. Tự duyệt **không thay QC**: `approve` chỉ nhận revision đã `qc_pass` (H1), chưa QC ⇒ `qc_required`. Sửa tay tạo revision mới ⇒ approval cũ `revoked` cùng tx (stale approval không dùng được).

### 5.3 Stop [A]
`inactive ──set_stop(manager+)──► active ──clear_stop(theo OD-3)──► inactive`; mỗi chuyển ghi audit append-only và tăng `version`. **OD-3:** stop HUB/nhóm chỉ Owner gỡ; stop kênh do manager được uỷ quyền *trong phạm vi quyền hiện có của họ trên kênh đó* gỡ. `clear_stop` chỉ đổi hàng stop **của đúng scope** được gọi; không có tham số/đường nào gỡ hoặc vượt stop tổ tiên; stop hiệu lực = OR của HUB → nhóm → kênh, nên gỡ stop kênh khi HUB/nhóm còn stop ⇒ vẫn `deny:stopped_hub|group`. Không role/permission mới.

## 6. Hợp đồng `pq_send_authorization` thật [A]

### 6.1 Chữ ký và tính chất
Giữ `(p_delivery_id uuid) returns text`; trả `'allow'` hoặc mã `deny:<code>`. Phải đổi `STABLE`→`VOLATILE` (vì ghi approval/quota) — thay đổi tính chất hàm là điểm rủi ro, cần test catalog. **Mặc định đóng:** thân hàm bắt đầu bằng kiểm `cp08_hub_settings.send_enabled`; hàng thiếu = deny. Bản implement **không** bật; công tắc `send_enabled` chỉ do migration/activation riêng sau gate §17.

### 6.2 Thứ tự kiểm (tất cả trong tx của `pq_begin_send`, khoá đã giữ theo V3)
1. Gate CP08 (`send_enabled` HUB) — thiếu ⇒ `deny:cp08_off`.
2. Stop: HUB, nhóm chứa kênh (qua `channel_group_members`), kênh — khoá SHARE theo thứ tự id; bất kỳ active ⇒ `deny:stopped_<scope>`.
3. Mode + nguồn Auto (OD-1): Off ⇒ deny; Auto có thời hạn hết hạn ⇒ deny; Auto bền vững cần opt-in còn hiệu lực + kênh tham gia + trong lịch/tần suất. Persistent **không** miễn bước 1, 2, 9.
4. Eligibility lại: `hubs.status`, `channel_groups.status`, kênh enabled/active/credential/target (đã có phần trong H1; CP08 bổ sung HUB/nhóm).
5. Hồ sơ/giới hạn hệ thống: độ dài/định dạng theo snapshot profile (CP05 system rules) tính lại trên revision đang gửi.
6. Image gate: tái khẳng định H1 `no_valid_image`/`asset_rights` (CP08 không nới).
7. Semi: **chỉ khoá và đọc** (`FOR UPDATE`, không ghi) approval khớp đúng bộ khoá `(variant, revision, channel/destination, snapshot)`, chưa consumed/revoked; không có ⇒ `deny:approval_required`. **Chưa** đánh dấu consumed.
8. Dedup từng kênh (chỉ đọc): không tồn tại delivery thành công/`sending`/`outcome_unknown` khác cho `(hub, story, channel, epoch)` (khoá idempotency CP07 đã UNIQUE ⇒ kiểm lại phòng thủ) ⇒ nếu có, `deny:duplicate`.
9. **Khối ghi duy nhất, chỉ chạy khi 1–8 đều cho phép, bọc trong *subtransaction tường minh*** (khối `begin … exception when others then …` của plpgsql, tức savepoint): (a) đặt chỗ quota nguyên tử cho **toàn bộ** scope liên quan (§8: kênh, nền tảng, HUB, cap FN12 gộp project/ngày) theo thứ tự scope id tăng; (b) nếu là Semi: đánh dấu approval `consumed_by_delivery`. **Mọi** thất bại trong khối — một scope quota hết chỗ (kể cả khi các scope trước đã `UPDATE` xong), tranh chấp approval, ràng buộc, lỗi bất kỳ — làm *subtransaction rollback toàn bộ* (không quota, không approval, không ledger nào đổi) rồi trả mã deny tương ứng (`quota_exhausted` / `approval_required` / `internal`). Chỉ khi khối thành công mới `return 'allow'`.

**Bất biến atomicity (rev. 4):** (i) bước 1–8 *không ghi gì*; (ii) mọi ghi quota + consume approval nằm trong *một* subtransaction ⇒ hoặc cả hai xảy ra cùng `allow`, hoặc không gì xảy ra; (iii) vì vậy một `deny` phục hồi được (DR-5) luôn để approval **nguyên trạng `approved`** và mọi counter/ledger **nguyên trạng**, rồi tx ngoài của `pq_begin_send` commit `held` + audit mà không kéo theo ghi dở nào; (iv) deny *cứng* vẫn rollback cả tx ngoài. Nếu `pq_begin_send` thất bại **sau** `allow` (ví dụ chèn attempt lỗi) tx ngoài rollback ⇒ đặt chỗ + consume cũng rollback.

### 6.3 Fail-closed
Bất kỳ lỗi, NULL, hàng thiếu, hoặc ngoại lệ trong thân hàm ⇒ không `'allow'` (bọc `exception when others → deny:internal`; tx vẫn rollback ở V3 nên không để lại trạng thái nửa vời). Hàm chỉ có **một** return `'allow'` ở cuối.

### 6.4 Hệ quả và khoảng trống cần thiết kế
- **G1 (V3) — DR-5, thiết kế đã duyệt, chưa implement:** hiện `pq_begin_send` `raise 'send_denied'` (CP714) ⇒ rollback ⇒ không lưu lý do. Sửa **hẹp** bằng migration mới (`CREATE OR REPLACE public.pq_begin_send`; không sửa migration CP07 đã ở `main`; chữ ký/grant/`search_path` không đổi; cần QC coordinator vì đụng mã đã nghiệm thu):
  - **Phục hồi được** (allowlist tường minh trong thân hàm; mọi giá trị khác = cứng): `deny:mode_off`, `deny:approval_required`, `deny:auto_window_expired`, `deny:not_scheduled`, `deny:quota_exhausted`, `deny:stopped_hub|group|channel`, `deny:channel_ineligible`. Hành vi: `state='held'`, `held_reason` = mã bỏ tiền tố `deny:` (khớp regex sẵn có `^[a-z][a-z0-9_]{0,39}$`), `pq_drop_lease` (**fence của lease** `pq_leases.fence` tăng +1, như nhánh `h1_stale`), 1 dòng `pq_audit_log` `pq_send_denied {delivery_id, code}`, trả `{result:'held', reason}`, **commit**.
  - **Cứng — vẫn `raise` + rollback, không ghi gì:** `deny:cp08_off`, `deny:cp08_not_installed` (stub hiện tại ⇒ test CP07 không đổi), `deny:internal`, NULL/giá trị lạ, lỗi quyền 42501, `stale_lease` (CP710), `pq_assert_enabled` (CP701), mọi lỗi SQL.
  - **Phân biệt chính xác hai "fence":** (a) **không** tạo hàng mới trong `pq_attempt_fences` (bảng này chỉ ghi ở `begin_send` thành công, source `…queue_rpcs.sql` ~283); (b) `pq_leases.fence` **có** tăng +1 do `pq_drop_lease` (~75) — đây chính là việc vô hiệu hoá token/fence cũ của worker. Cũng **không** tạo attempt, **không** đổi `attempt_count`, không gọi adapter. Lý do lưu là mã enum cố định (không văn bản tự do, tên người dùng, nội dung, credential — canary N-13). Cùng một tx nên không trạng thái nửa vời; lease bị drop nên worker giữ fence cũ không làm gì được.
  - **Quota + approval:** mọi deny (kể cả `quota_exhausted` khi chỉ một phần scope đã cập nhật, hoặc dedup) được rollback bởi **subtransaction của bước 9 §6.2**, nên khi tx ngoài commit `held` + audit thì approval vẫn `approved` và mọi counter/ledger không đổi; không có đường "ghi dở rồi commit". Test AT-1..AT-5 (§15).
  - **Vận hành:** `held` chỉ thoát bằng `pq_release` (G2) ⇒ không vòng claim→deny, một audit mỗi lần chuyển.
  - **Rollback:** down khôi phục *chính xác* thân hàm CP07 hiện tại (so catalog fingerprint), chạy trước down CP07; hàng `held` với lý do mới vẫn hợp lệ với CP07 cũ (cùng regex).
  - **Regression bắt buộc:** 99u/99v/99w, concurrency CP07, `99za`, rollback cp04–07 giữ nguyên và xanh; test mới DR-1..DR-5 (§15).
- **G2 (V2):** cần RPC `pq_release` (Owner/manager): `held→queued` chỉ khi `pq_release_authorization='allow'` (kiểm mode/stop/approval tồn tại), không bỏ qua `begin_send`.
- **G3:** thứ tự khoá hợp nhất (mở rộng N-H1 của CP07): `pq_hub_settings` → `cv_variants` → `pq_deliveries` → `pq_leases` → `cp08_stops` (theo id tăng) → mode row → `cp08_approvals` → `cp08_quota_*` (theo scope id tăng). Mọi RPC ghi CP08 (`set_stop`, `approve`, `revoke`, `set_mode` hiện có) phải theo cùng thứ tự; test deadlock 5 session như CP07.
  - **Hàng stop vắng (source: `FOR SHARE` trên hàng không tồn tại không khoá gì, insert đồng thời không bị chặn):** hàng stop cho mỗi HUB/nhóm/kênh được **tạo cùng lúc với đối tượng** (trigger insert + backfill trong migration schema) với `active=false, version=1`; `begin_send` coi hàng stop **vắng = `deny:stop_state_missing`** (đóng, phục hồi được), không bao giờ coi vắng = không stop.
  - **Thành viên nhóm đổi đồng thời** (`channel_group_members` do Channel Management ghi, không sửa code đó): `begin_send` đọc tập nhóm của kênh → khoá SHARE hàng stop các nhóm theo id tăng → **đọc lại** tập nhóm; nếu khác ⇒ `deny:membership_changed` (phục hồi được, fail-closed). Thành viên commit sau lần đọc lại tương đương "thứ tự: gửi trước, đổi nhóm sau"; stop mới trên nhóm đó áp dụng từ lần `begin_send` kế.
  - **Writer của mode/window** (`set_mode` FN08, cửa sổ Auto, opt-in persistent): `begin_send` khoá SHARE hàng `sports_automation_modes` + hàng window Auto đang dùng; writer đã khoá hàng khi UPDATE nên đua có thứ tự xác định. Hàng mode vắng = Off (V6) ⇒ deny; insert đầu tiên đồng thời tương đương "gửi trước".
  - Không dùng `NOWAIT`/`SKIP LOCKED` ở đường allow; chờ khoá có `lock_timeout` hữu hạn; hết hạn/`40P01`/`55P03` ⇒ không `allow` (lỗi cứng ⇒ rollback, worker thử lại theo CP07). Thứ tự khoá G3 là bất biến; test C-7..C-11 (§15).
- **G4 (O-1, thiết kế đã duyệt, mock-only, chưa implement) — kiểm lại trước provider + `pq_abort_before_call`.** Hiện CP07 không có đường an toàn nói "chưa gọi provider" sau khi `sending` commit: `pq_finish_delivery` chỉ nhận `sent|rejected|credential_invalid|connect_failed|rate_limited|unknown`, và hàm cạnh trạng thái **không có** `sending→held` (chỉ `sending→queued|sent|dead|outcome_unknown|reconciled_sent`) [V, `…cp07_queue_schema.sql` ~148–158].
  1. `cp08_precall_check(delivery, lease_token, fence)` (worker giao, chỉ đọc): xác nhận chính worker này là người gửi (`pq_attempt_fences.worker_id = auth.uid()`, fence hiện tại, lease còn hạn, state=`sending`, attempt hiện tại chưa có outcome) rồi chạy lại bước 1–3 của §6.2 (gate, stop, mode) **không ghi** quota/approval; trả `allow` hoặc mã deny. Worker gọi ngay trước `adapter.publish`.
  2. Nếu deny ⇒ worker **chưa** gọi provider và gọi `pq_abort_before_call(delivery, lease_token, fence, code)`. Chỉ thành công khi cùng các điều kiện (người gửi gốc, fence hiện tại, lease còn hạn, `sending`, attempt mở, chưa outcome), khoá theo G3. Hiệu ứng: (i) **attempt**: đóng với outcome `transient_prelive` + `error_code='aborted_precall'` (giá trị đã có trong CHECK; không đổi schema cột); attempt **vẫn đếm** — `attempt_count` không giảm, `pq_attempt_fences` giữ, hàng đã đóng bị trigger đóng băng; (ii) **trạng thái**: `sending→held` (cần **thêm cạnh `('sending','held')`** trong migration **O-1 riêng** — không nằm trong migration DR-5 phase 0, xem §16 — có down) — **không** dùng `sending→queued` để tránh retry mù; (iii) **lease**: drop, `pq_leases.fence` +1 (hàng `pq_attempt_fences` của attempt **được giữ nguyên**, không xoá — nó là bằng chứng để nhận late report, xem mục 7); (iv) **quota (bù chính xác một lần)**: hoàn đúng các đơn vị đã đặt chỗ cho *attempt này* theo **sổ sự kiện bất biến** `cp08_quota_events` khoá `(delivery_id, attempt_no, scope_kind, scope_id, dubai_day)` (UNIQUE) — `reserved` ghi ở `begin_send`; abort chèn sự kiện `released_precall` cùng khoá (UNIQUE ⇒ gọi lại/đua không bù lần hai) rồi `used = used - 1` **trên đúng `dubai_day` và scope gốc của sự kiện `reserved`** (không dùng "hôm nay", không dùng cấu hình hiện tại; xuyên nửa đêm Dubai vẫn bù đúng ngày cũ; không có sự kiện `reserved` ⇒ không bù); `CHECK (used >= 0)` + điều kiện `WHERE used >= 1`, vi phạm ⇒ abort raise và rollback (không underflow, không bù âm); toàn bộ trong khối subtransaction của abort. Approval Semi đã `consumed` **không** quay lại `approved` ⇒ gỡ stop xong phải duyệt lại (bảo thủ có chủ đích); (v) **audit**: `pq_aborted_precall {delivery_id, attempt_no, code}`; không external id, không `outcome_unknown`, không retry tự động (quay lại hàng đợi chỉ qua `pq_release` + `begin_send` đầy đủ).
  3. **DB không chứng minh được "chưa gọi"** — đó là *quan sát của worker được uỷ quyền*, cùng ranh giới tin cậy với `connect_failed` (HANDOFF Phase 3b): khai sai chỉ có thể gây trùng, và đường quay lại vẫn qua uỷ quyền đầy đủ. UI/tài liệu không dùng chữ "đã chặn"/"chắc chắn không gửi"; chỉ "đã huỷ trước lời gọi theo báo cáo worker".
  4. **Bảo thủ:** worker sai/fence cũ/lease hết hạn ⇒ `stale_lease`, không ghi gì; attempt đã có outcome ⇒ từ chối; worker crash hoặc mất kết nối sau `precall_check` ⇒ không ai gọi abort ⇒ sweeper CP07 settle `sending→outcome_unknown` (giữ nguyên, không đoán "chưa gửi"); mọi kết quả mơ hồ ⇒ `outcome_unknown`.
  5. **Race không tránh được:** giữa `precall_check`=allow và byte ra socket vẫn có thể có stop; O-1 chỉ thu hẹp cửa sổ. Không có test nào tuyên bố "0 gửi sau stop theo đồng hồ".
  6. **Hết attempt sau abort:** attempt bị abort *vẫn đếm* vào `attempt_count`. `pq_release` (G2) từ chối với `attempts_exhausted` khi `attempt_count >= max_attempts` (claim CP07 đã chặn ở `…queue_rpcs.sql` ~142/169 nhưng `begin_send` không tự kiểm ⇒ `pq_release` + `pq_begin_send` mới phải cùng kiểm, `begin_send` bổ sung `deny:attempts_exhausted` cứng). Delivery ở `held` chỉ thoát bằng cạnh sẵn có `held→cancelled`; không đường nào release/begin lại.
  7. **Late success sau abort (không bao giờ nuốt im lặng, không cho resend không an toàn).** Source hiện tại: `pq_finish_delivery` với attempt đã đóng (`a.ended_at is not null`) ⇒ `stale_lease`, tức bằng chứng bị loại và (vì `held→reconciled_sent` không phải cạnh hợp lệ, `…cp07_queue_schema.sql` ~157) không ghi nhận. Thiết kế (trong migration O-1, ràng buộc hẹp): (a) cạnh mới `('held','reconciled_sent')` chỉ dùng được bởi nhánh dưới; (b) trong `pq_finish_delivery`, thêm nhánh: `p_outcome='sent'` + khớp `pq_attempt_fences` (fence + băm lease token + `worker_id = auth.uid()` — cùng ranh giới tin cậy late_report CP07, chỉ **worker gửi gốc**) + attempt có `error_code='aborted_precall'` ⇒ chèn bằng chứng bất biến vào bảng private `cp08_abort_late_evidence` (delivery, attempt, external id, thời điểm), audit `pq_late_success_after_abort`, delivery → `reconciled_sent` (hủy mọi resend đang chờ, như late_report CP07), và **tái ghi nhận quota**: sự kiện `reinstated_late_success` (UNIQUE cùng khoá) cộng lại đúng đơn vị đã bù, trên đúng ngày/scope gốc, **được phép vượt trần 1 đơn vị** vì lời gọi thực sự đã xảy ra (đếm thiếu là bất an toàn hơn đếm thừa); (c) late *failure* sau abort ⇒ không ghi (như CP07: thất bại muộn không chứng minh gì). Worker khác/băm sai ⇒ `stale_lease`, 0 ghi. Nếu delivery đã chuyển sang `sending` ở attempt mới thì nhánh late_report CP07 hiện có áp dụng (trạng thái hợp lệ), cộng thêm phần bằng chứng/quota ở trên. Báo cáo sai của worker chỉ có thể gây *đếm thừa/đánh dấu đã gửi* (thiên về an toàn), không thể gây gửi thêm.
  8. Test mock-only AO-1..AO-12 + AB-1..AB-6 (§15). Down: bỏ hai hàm mới, bảng `cp08_abort_late_evidence`, hai cạnh `sending→held` và `held→reconciled_sent`, nhánh late trong `pq_finish_delivery` (khôi phục đúng thân hàm cũ; refuse nếu còn dữ liệu bằng chứng).

## 7. Snapshot và race theo revision [A]

| Race | Cơ chế | Kết quả bắt buộc |
|---|---|---|
| Duyệt vs `pq_supersede_revision` | approve khoá `cv_variants` SHARE rồi kiểm `active_revision = approval.revision`; supersede dùng khoá của CP07 | Thắng-trước: approve thấy revision cũ ⇒ `revision_not_active`; hoặc approve commit trước ⇒ supersede revoke approval (cùng tx) |
| Duyệt vs `begin_send` | approval `FOR UPDATE` trong authorization | Đúng một: gửi (consumed) hoặc approval bị thu hồi ⇒ held |
| Hai worker cùng consume một approval | `consumed_by_delivery` unique + FOR UPDATE | Một thắng, một `held('approval_required')` |
| Sửa tay (revision mới) sau khi duyệt | H2: revision mới phải QC lại; approval cũ `revoked` cùng tx. OD-2: người sửa có thể tự duyệt revision **mới sau khi QC**, có audit `self_approved` | Không bao giờ gửi bản chưa duyệt/chưa QC qua approval cũ |
| Đổi snapshot/profile giữa enqueue và send | `snapshot_id` bất biến trên delivery; H1 `snapshot_mismatch` | held `h1_stale` |
| Đổi mode/stop sau claim | Đọc tại `begin_send` (không cache) | deny |

Approval gắn băm nội dung revision + `destination` (kênh) + `snapshot_id`; đích đổi (retarget) ⇒ approval vô hiệu.

## 8. Quyền sở hữu quota [A]

Ba quota **độc lập** (SYSTEM_ARCHITECTURE §8), vòng đời reserve → consume | release, đặt chỗ nguyên tử bằng `UPDATE … SET reserved=reserved+1 WHERE reserved+used < cap RETURNING` (không đọc-rồi-ghi):

| Quota | Chủ sở hữu | Đơn vị | Reserve / consume / release |
|---|---|---|---|
| source | CP06 selection (không đổi) | story duy nhất/ngày | khi chọn story; CP08 **không** ghi |
| variant | CP06 budget/ledger (H3, không đổi) | variant sinh | trước lời gọi LLM; CP08 **không** ghi |
| delivery | **CP08** (`cp08_quota_ledger`, private) | mỗi lần *gọi gửi* (một attempt tại `begin_send`), kể cả retry | reserve ở bước 9 của authorization; consume khi commit `sending` (cùng tx ⇒ reserve+consume là một bước nguyên tử); release khi tx rollback (hard deny) hoặc khi `pq_abort_before_call` (ledger `released_precall`); `outcome_unknown` giữ consumed |

- Retry cùng delivery tốn thêm quota delivery, **không** tốn source/variant. `outcome_unknown` giữ `consumed` (bảo thủ) tới khi đối soát xác định; không tự release. Attempt bị abort trước lời gọi (G4) *vẫn* tính vào `attempt_count`/`max_attempts` nhưng không tốn quota delivery.
- **OD-4 (đã chốt):** trần hiệu lực = **min** của (a) trần CP08 theo HUB/nền tảng/kênh (cấu hình, hạ được, không vượt trần cứng tương tự `pq_config_cap`) và (b) `daily_quota` FN12 (1..120, `sports_automation_modes`) của project. Cả hai phải thoả; thiếu một cấu hình ⇒ deny (fail closed). Một delivery-attempt chiếm **một** đơn vị, được so với **mọi** trần. Đặt chỗ nguyên tử theo từng scope, khoá scope theo id tăng (G3), không đọc-rồi-ghi, trong **subtransaction của bước 9 §6.2** (một scope hết chỗ ⇒ rollback cả các scope đã cập nhật; không ghi dở).
- **Đơn vị và quyền sở hữu route FN12 (đọc từ source) [V]:** (1) `sports_delivery_routes` có khoá `(workspace_id, project_id)` ⇒ **mỗi project đúng một route** `legacy|dynamic` tại một thời điểm (`20261209090000_cp04_1_roles_and_delivery_route.sql` ~121); route `dynamic` sở hữu một `channel_id/destination_id`, đích legacy cũ trả `legacy_destination_inactive` (`route_send_state`, `…cp04_1_worker_route_credential.sql` ~46–60) — không dual delivery. (2) `daily_quota` FN12 đếm **hàng `sports_auto_publish_deliveries`** (mỗi hàng chèn lúc claim, kể cả sau này thất bại) theo `(workspace, project, destination)` và **ngày Asia/Dubai của `started_at`, mọi window** (`20261129140000_auto_scan_cap_persistent_only.sql` ~81–84); tức đơn vị legacy = *một lần claim*, phạm vi = **destination/ngày**, không phải project/ngày. Vì route chỉ có một destination nên trong *một* kỳ route thì destination/ngày = project/ngày, nhưng **đổi route/destination trong cùng ngày** làm bộ đếm legacy của destination mới bắt đầu từ 0 ⇒ nguy cơ reset lặng lẽ.
- **Cap FN12 toàn project [A]:** CP08 duy trì **một bộ đếm tổng hợp** `cp08_quota_ledger(scope_kind='fn12_project_day', workspace_id, project_id, dubai_day)` gộp **mọi kênh/HUB/nền tảng** của project (không chỉ min theo từng scope): mỗi attempt `allow` cộng 1 ở scope này **cùng** các scope kênh/nền tảng/HUB (cùng subtransaction). Đơn vị tương đương: *1 CP08 attempt = 1 hàng claim FN12*. Số đã dùng hiệu lực trong ngày khi đặt chỗ = `cp08_used(project, day)` + `legacy_rows(project, day)` với `legacy_rows` = đếm hàng `sports_auto_publish_deliveries` của **mọi** destination của project trong ngày Dubai đó (đọc trong cùng tx; khoá hàng mode theo G3). Hai nguồn **không ghi chéo** (không đếm đôi): dynamic chỉ ghi ledger CP08, legacy chỉ ghi bảng FN12; tổng chỉ được cộng *lúc đọc*.
- **Đổi route trong cùng ngày — an toàn không reset/không đếm đôi (không sửa hàm FN12 claim):** (a) **legacy→dynamic:** đường dynamic cộng `legacy_rows(project, ngày)` (mọi destination) vào số đã dùng ⇒ không reset; (b) **dynamic→legacy:** đường legacy chỉ thấy hàng FN12 của chính nó và *không* biết `cp08_used`; để không vượt cap tổng hợp mà không sửa claim FN12, thêm **guard phụ trong migration CP08 trên setter route** (`BEFORE UPDATE` trên `sports_delivery_routes`, additive, không đổi hàm FN12): chuyển `dynamic→legacy` bị **từ chối** (`route_switch_quota_in_use`) nếu `cp08_used(project, hôm nay Dubai) > 0` — tức đợi sang ngày Dubai kế (fail-closed, không là quyết định chính sách mới: giữ nguyên cap, chỉ hoãn thao tác). Guard lấy khoá route theo đúng thứ tự/khoá serialization sẵn có (`20261209210000_cp04_1_claim_route_serialization.sql`: setter serialize với claim) nên claim đang bay cùng setter có thứ tự xác định. (c) Counter `used` không bao giờ bị ghi đè khi đổi route; ngày mới ⇒ hàng ledger mới (không reset giữa ngày).
- Ngày Asia/Dubai (đồng bộ FN12).
- Chỉ số "thành công" đếm riêng, không dùng làm cap. KPI hiển thị lấy từ dữ liệu thật; thiếu = "unknown", không bịa.
- Lock đặt chỗ theo thứ tự scope id tăng (G3) để hai kênh cùng HUB không deadlock.

## 9. Ngữ nghĩa Stop và ranh giới in-flight không tránh được

- Scope: HUB, nhóm, kênh, cộng mode Off hiện có (V7). Đặt stop lấy `FOR UPDATE` trên hàng stop; `begin_send` lấy SHARE (§6.2) ⇒ sau khi `set_stop` commit, **không** `begin_send` mới nào trả `allow`; `begin_send` đã commit trước đó thì đã `sending`.
- **Ranh giới không loại được:** giữa commit `sending` và byte ghi ra socket, Stop có thể bật; request đã rời đi không thu hồi được. Tài liệu **không hứa** "0 lời gọi sau thời điểm stop theo đồng hồ" và không coi timeout HTTP là bảo vệ. Cam kết kiểm thử được: *sau khi worker quan sát stop (hoặc `begin_send` bị từ chối) không có lần gửi mới nào bắt đầu*; lần gửi in-flight đã rời đi được đối soát (kết quả `unknown` ⇒ `outcome_unknown`).
- **O-1 (Owner đã duyệt thiết kế):** kiểm lại stop **ngay trước** lời gọi provider bằng `cp08_precall_check`, và nếu deny thì `pq_abort_before_call` (chi tiết, hiệu ứng attempts/quota/audit/lease: §6.4 G4). Giảm cửa sổ, **không xoá**; crash/mơ hồ ⇒ `outcome_unknown`. Chưa implement; mock-only khi implement.
- Stop không huỷ `sending`; stop kênh không đổi trạng thái kênh khác (cô lập lỗi CR10).

## 10. H1, QC, ảnh, profile, quyền

- H1/QC/ảnh/rights: dùng nguyên `pq_h1_reason` [V4]; CP08 không nới điều kiện nào và không có đường bỏ qua ảnh (AC04: 0 delivery thành công thiếu `image_evidence` hợp lệ).
- Profile CP05: tính lại giới hạn hệ thống theo snapshot trên revision đang gửi; rule `mandatory`/system không bị tầng thấp gỡ (CR06, không đổi).
- Quyền (theo CP03/CP04): `viewer` đọc; `manager` HUB: approve/reject/revoke (kể cả tự duyệt bản mình sửa, OD-2, có audit), set stop, gỡ stop **kênh** trong phạm vi được uỷ quyền (OD-3), cancel, release; `Owner`: bật Auto (kể cả opt-in persistent, OD-1), gỡ stop HUB/nhóm (OD-3), repost, reconcile. Không ai override stop cấp trên; không role/permission mới. Mọi RPC `security definer`, `search_path=''`, revoke `public/anon/service_role`, kiểm `hub_access_role` bên trong; Server Action/Route Handler gọi `requireUser()` trước.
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
| P-4 | Từ chối rồi duyệt lại / sửa tay ⇒ revision mới QC lại rồi duyệt lại; approval cũ `revoked` | DB |
| P-7 | OD-2: người sửa tay (manager/Owner) tự duyệt revision mới **sau `qc_pass`** ⇒ allow; audit có `revision_author_id`, `approver_id`, `self_approved=true`; tự duyệt khi chưa QC ⇒ `qc_required`; viewer/ngoài quyền ⇒ từ chối | DB |
| P-8 | OD-1: Auto persistent (opt-in tường minh) ⇒ allow trong lịch/quota; audit ghi `auto_persistent`; cửa sổ timed vẫn bị ràng buộc ≤ 8h và ghi `auto_timed`; thiếu opt-in ⇒ deny; persistent không vượt stop/quota/lịch | DB |
| P-5 | Một kênh: hành vi y hệt FN12 (hồi quy R-4) | DB+e2e |
| P-6 | Quota delivery reserve→consume; tx rollback ⇒ release | DB |
| N-1 | Mode Off/thiếu cấu hình ⇒ deny, mock count=0 | DB+mock |
| N-2 | Auto→Semi sau claim ⇒ held `approval_required` (không dùng snapshot mode cũ) | DB |
| N-3 | Approval revision cũ / destination khác / snapshot khác / đã revoked/consumed ⇒ deny | DB |
| N-4 | Stop HUB / nhóm / kênh (mỗi scope) ⇒ deny; kênh khác không bị đổi trạng thái | DB |
| N-5 | Kênh disabled/archived, HUB/nhóm archived, credential đổi ⇒ deny, không fallback kênh khác | DB |
| N-6 | Thiếu ảnh/rights ⇒ deny; 0 delivery thành công thiếu `image_evidence` | DB |
| N-7 | Vượt trần delivery (HUB/nền tảng/kênh/FN12 daily) ⇒ deny, không vượt dù song song; hiệu lực = min (OD-4); thiếu một cấu hình ⇒ deny | DB |
| N-16 | OD-4: một delivery-attempt chiếm đúng 1 đơn vị (không đếm đôi CP08 + FN12); đường dynamic không ghi `sports_auto_publish_deliveries`, legacy không ghi ledger; source/variant không bị CP08 ghi; retry tốn thêm delivery, không source/variant; `outcome_unknown` giữ consumed | DB |
| N-17 | OD-3: Owner gỡ stop HUB/nhóm; manager gỡ stop kênh trong phạm vi; manager gỡ stop HUB/nhóm ⇒ từ chối; gỡ stop kênh khi HUB/nhóm còn stop ⇒ hiệu lực vẫn deny; viewer/ngoài phạm vi ⇒ từ chối; audit mỗi chuyển | DB |
| DR-1 | Mỗi mã deny phục hồi được ⇒ `held(reason)` + audit `pq_send_denied` **được commit**; 0 attempt, **0 hàng `pq_attempt_fences` mới**, `pq_leases.fence` **+1 đúng một lần** (vô hiệu token cũ), `attempt_count` không đổi, mock count=0, quota/approval không đổi | DB+mock |
| AT-1 | Semi + quota hết chỗ ⇒ `held('quota_exhausted')` commit; approval vẫn `approved`, `consumed_by_delivery` NULL; mọi counter/ledger/event không đổi | DB |
| AT-2 | Semi + dedup deny ⇒ approval nguyên trạng, counter/ledger không đổi | DB |
| AT-3 | Đa scope: kênh còn chỗ, nền tảng/HUB/cap FN12 hết chỗ (và đảo thứ tự scope) ⇒ rollback subtransaction: counter kênh **không** tăng, không hàng event; không ghi dở | DB |
| AT-4 | Deny phục hồi: tx ngoài commit `held`+audit dù subtransaction rollback; lỗi bất kỳ trong khối bước 9 ⇒ không `allow`, không ghi dở | DB |
| AT-5 | `allow` rồi `pq_begin_send` lỗi sau đó ⇒ rollback ngoài thu hồi cả quota + consume (không rò) | DB |
| FQ-1 | Cap FN12 gộp: N kênh/HUB/nền tảng cùng project, song song nhiều session ⇒ tổng `allow` ≤ `daily_quota` − `legacy_rows`; không vượt dù đua | race |
| FQ-2 | Đổi route legacy→dynamic cùng ngày: số hiệu lực = CP08 + toàn bộ hàng FN12 trong ngày (mọi destination) ⇒ không reset, không đếm đôi | DB |
| FQ-3 | Đổi route dynamic→legacy cùng ngày khi `cp08_used>0` ⇒ guard từ chối; khi =0 ⇒ cho phép; sang ngày Dubai mới ⇒ cho phép; counter không bị ghi đè | DB |
| FQ-4 | Đơn vị: 1 CP08 attempt = 1 đơn vị so với cả trần CP08 lẫn FN12; legacy không ghi ledger, dynamic không ghi `sports_auto_publish_deliveries` (đã có N-16) | DB |
| FQ-5 | Claim legacy đang bay đua với setter route (đảo thứ tự, ≥200 vòng) ⇒ đúng một kết cục, không deadlock | race |
| DR-2 | Mỗi mã cứng (`cp08_off`, stub, `internal`, NULL/lạ, 42501, CP710, CP701) ⇒ rollback, 0 ghi | DB |
| DR-3 | Lý do/audit không chứa nội dung, credential, tên người dùng, văn bản tự do (canary) | DB |
| DR-4 | Hồi quy CP07 toàn bộ (99u/99v/99w, concurrency, `99za`, rollback cp04–07) không đổi và xanh; cancel vs begin_send vẫn đúng một người thắng | CI |
| DR-5 | Down của migration DR-5 khôi phục đúng thân `pq_begin_send` (fingerprint), apply/down/apply, dữ liệu nguyên vẹn | rollback |
| AO-1 | `precall_check`=deny ⇒ `pq_abort_before_call` ⇒ attempt đóng `transient_prelive/aborted_precall`, `attempt_count` giữ nguyên, state `held`, lease drop (`pq_leases.fence`+1, hàng `pq_attempt_fences` giữ nguyên), event `released_precall`, audit; mock count=0 | DB+mock |
| AB-1 | Bù quota đúng một lần: gọi abort lặp/đua ⇒ chỉ một event `released_precall`, `used` giảm đúng 1 | DB+race |
| AB-2 | Không underflow: thiếu event `reserved`/`used=0` ⇒ abort từ chối/rollback, không ghi âm; bù theo ngày/scope gốc kể cả qua nửa đêm Dubai và sau khi cấu hình/route đổi | DB |
| AB-3 | Hết attempt sau abort ⇒ `pq_release` `attempts_exhausted`, `begin_send` `deny:attempts_exhausted`; chỉ còn `held→cancelled` | DB |
| AB-4 | Late success sau abort (worker gốc, fence+băm đúng) ⇒ bằng chứng bất biến + audit + `reconciled_sent` + hủy resend + event `reinstated_late_success` (được vượt trần 1 đơn vị); không bị nuốt im lặng | DB |
| AB-5 | Late success từ worker khác/băm sai ⇒ `stale_lease`, 0 ghi; late failure sau abort ⇒ không ghi; không có đường gửi lại không an toàn sau late success | DB |
| AB-6 | Late success vs `pq_release`/`begin_send`/cancel đua (≥200 vòng) ⇒ đúng một kết cục; reinstated đúng một lần; không deadlock | race |
| AO-2 | Chỉ worker gửi gốc với fence hiện tại và lease còn hạn được abort; worker khác/fence cũ/lease hết hạn ⇒ từ chối, 0 ghi | DB |
| AO-3 | Attempt đã có outcome (kể cả `late_report`) hoặc state ≠ `sending` ⇒ abort bị từ chối | DB |
| AO-4 | Không tự requeue: sau abort delivery `held`, chỉ `pq_release`+`begin_send` đầy đủ mới đi tiếp; approval Semi đã consumed không tái dùng | DB |
| AO-5 | Crash/mất kết nối sau `precall_check` ⇒ sweeper settle `outcome_unknown`; không bao giờ tự đoán "chưa gửi" | DB+kill |
| AO-6 | abort vs `finish`/sweeper/cancel đua (đảo thứ tự, ≥200 vòng) ⇒ đúng một kết cục, không deadlock | race |
| AO-7 | Cạnh `sending→held` chỉ qua `pq_abort_before_call`; `sending→queued` hành vi retry CP07 không đổi | DB |
| AO-8 | Tài liệu/UI không dùng "đã chặn/chắc chắn không gửi"; race tới socket được ghi, không có test tuyên bố 0 tuyệt đối | review |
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
| C-8 | Hàng stop vắng: tạo kênh/nhóm/HUB tự sinh hàng stop; hàng vắng ⇒ `deny:stop_state_missing`; `set_stop` đồng thời với insert đối tượng không tạo cửa sổ allow | race |
| C-9 | Thành viên nhóm đổi đồng thời với `begin_send` + `set_stop` nhóm ⇒ `allow` chỉ khi tập nhóm ổn định; đổi ⇒ `deny:membership_changed`; không deadlock | race ≥200 |
| C-10 | Writer mode/window/opt-in persistent đồng thời với `begin_send` ⇒ thứ tự xác định; mode vắng = Off; không `allow` bằng mode đã đổi | race ≥200 |
| C-11 | `lock_timeout`/40P01/55P03 trong đường allow ⇒ không `allow`, không trạng thái nửa vời | DB |
| S-1 | In-flight: stop bật sau commit `sending` ⇒ tài liệu hoá, đối soát, không tuyên bố 0 tuyệt đối | DB+mock |
| R-1 | down→up: fingerprint catalog, dữ liệu CP06/07 nguyên vẹn, hook về DENY | rollback |
| R-2 | CP04–07 rollback scripts không bị nới | rollback |
| R-3 | legacy FN12 suites + `99za` xanh | CI |
| R-4 | down refuse khi còn dữ liệu approval/quota (restrict) | rollback |
| UI-1 | Màn duyệt Semi & điều khiển Stop: Light/Dark/System, desktop+mobile, bàn phím, không KPI bịa | e2e/UI |

Thiết kế yêu cầu test ở PG17 CI trên đúng head PR; test local PG khác phiên bản chỉ là phụ.

## 16. Chia giai đoạn implement (chỉ sau QC độc lập + Owner GO implement riêng)

Thứ tự dưới đây tuân thủ phụ thuộc (không bước nào cần thứ chưa tồn tại). Mỗi phase = một migration/PR/checkpoint riêng, CI đúng head, QC độc lập; hook luôn DENY cho tới phase 4; không entrypoint/cron/worker thật.

0. **DR-5 cô lập** (chỉ `CREATE OR REPLACE public.pq_begin_send` lưu denial phục hồi được; **không** abort, **không** precall, **không** cạnh trạng thái mới). Hook vẫn là stub `deny:cp08_not_installed` (mã **cứng**) ⇒ hành vi quan sát được = CP07 hiện tại; DENY không đổi; test DR-1..DR-5 dùng hook thay thế *chỉ trong DB disposable*. Không phụ thuộc bảng CP08 nào.
1. **Schema + RLS + down** (`send_enabled` đóng): bảng stop (kèm trigger tạo hàng stop theo đối tượng + backfill), cấu hình theo kênh của Channel Automation (tham chiếu `social_channels.id`, `version`), `cp08_quota_ledger` (+ scope `fn12_project_day`), `cp08_quota_events` (bất biến), approvals, audit; guard route (§8). Hook vẫn DENY.
2. **Approval Semi** (RPC, state trigger, race với supersede) + `pq_release` (kèm `attempts_exhausted`).
3. **Stop** HUB/nhóm/kênh (OD-3) + **Channel Automation RPC** (cấu hình theo kênh, bulk có kiểm quyền từng kênh, `version`/conflict, audit) + helper đặt chỗ quota đa scope + cap FN12 gộp.
4. **`pq_send_authorization` thật** (§6.2, subtransaction bước 9), *chỉ chạy khi `send_enabled`*, mặc định đóng; mock + race ≥200 (C-1..C-11, AT, FQ) + rollback; `CP08_ACCEPTANCE.md`.
5. **O-1** (cần 1–4: abort dùng `cp08_quota_events`, approval consumed, bảng stop/mode): migration riêng thêm `cp08_precall_check`, `pq_abort_before_call`, cạnh `sending→held` và `held→reconciled_sent`, nhánh late-success, bảng bằng chứng, down; toàn bộ AO/AB + hồi quy CP07. Trước phase này các hàm đó **không tồn tại** (không có stub "tạm cho phép"); worker/orchestrator mock ở phase 6 chỉ gọi khi đã có.
6. **Tích hợp orchestrator/worker *mock-only*** (fake `PublisherAdapter`, DB disposable, 0 mạng/LLM): snapshot kênh đủ điều kiện (`cv_selection_channels`/`content_profile_snapshots`, không tự chọn lại kênh) → `pq_enqueue_delivery` → **lịch/tần suất + mode hiệu lực = min(cấu hình kênh Channel Automation, mode project/HUB)** và nguồn Auto (timed/persistent) → `pq_release` → claim → `begin_send` → precall → fake publish → finish; kiểm cô lập lỗi theo kênh (N-9), stop/mode/quota/cấu hình đổi giữa chừng, cấu hình kênh ≠ mode hiệu lực ≠ stop cấp trên (§19.4). Đây là test tích hợp runtime, **không** chỉ UI.
7. **UI/IA** (Design System V1.0; skill thiết kế riêng, không phá Content Studio), nối **RPC thật** của phase 2–3 (không dữ liệu giả): đổi nhãn/mô tả Channel Management + Content Profile (UX-01..03), trang Channel Automation + tóm tắt chỉ đọc ở Channel Management/Auto Post (UX-04..07, UX-14), Semi approval queue, Stop, hiển thị mode, phân trang/bulk/trạng thái (UX-08..11), hồi quy (UX-12), `send_enabled`/CP06/07 Off (UX-13). Phase 7 không đổi nội dung quyền/hợp đồng đã chốt ở phase 1–6.

**Phủ UX AC theo phase:** UX-01..03 ⇒ 7 (unit/render, chỉ chuỗi nhãn; route/testId giữ); UX-04/05 ⇒ 1 (schema test) + 7; UX-06/07/14 ⇒ 3 (server) + 6 (hiệu lực) + 7 (render); UX-08/09 ⇒ 3 (RPC/RLS/bulk) + 7; UX-10/11 ⇒ 7; UX-12 ⇒ mọi phase (CI); UX-13 ⇒ 1, 4, 7.

## 17. Blocker và cổng kích hoạt hoãn (không bước nào được coi là đạt)

- #118 (CP06 activation) còn OPEN: D-8, D-13, quyền tái dùng nguồn, Humanizer bound, đánh giá người, TLS peer, PG partial call-cap.
- E/F provider evidence; giới hạn rate chính thức của từng nền tảng; hosting/runtime worker; provisioning principal worker giao/sinh và đường đọc credential riêng; benchmark hạ tầng thật.
- Quyết định kỹ thuật OD-1..OD-4, DR-5, O-1: **Owner đã chốt hướng thiết kế (§2)**; không còn là blocker thiết kế. Còn lại thật sự: QC thiết kế độc lập (coordinator); Owner GO implement riêng; đặt tên route UX và DDL cấu hình theo kênh (chốt ở implement); các mục [U] cần bằng chứng khi implement (giá trị rate/quota khởi điểm, thời hạn tối đa/opt-in persistent hiển thị thế nào).
- Các thiết kế DR-5/O-1 sửa mã CP07 đã nghiệm thu ⇒ cần QC độc lập riêng và regression đầy đủ trước khi merge implement. Rev. 4 tách DR-5 (phase 0, độc lập) khỏi O-1 (phase 5, sau schema/ledger/stop/mode).
- Điểm QC cần soi thêm (đề xuất kỹ thuật rev. 4, **không** phải quyết định chính sách mới): guard route `dynamic→legacy` (§8) là hành vi fail-closed bổ sung trên setter CP04.1; hai cạnh trạng thái mới + nhánh late-success trong `pq_finish_delivery` (§6.4 G4.7); `lock_timeout` cụ thể và tên mã deny là chi tiết implement.
- Activation riêng: bật CP06 → bật CP07 → `send_enabled` CP08 → từng HUB/kênh; mỗi bước cần Owner GO; merge ≠ deploy ≠ activation.

## 18. Sổ đăng ký rủi ro

| Rủi ro | Giảm thiểu |
|---|---|
| Đổi `STABLE`→`VOLATILE` hoặc sửa `pq_begin_send` phá bất biến CP07 | migration mới + test catalog/regression CP07 toàn bộ + QC |
| Deadlock do thứ tự khoá mới | G3 + test hammer |
| Hai quota (CP08 + FN12 daily) lệch, hoặc reset/đếm đôi khi đổi route trong ngày | OD-4: min + bộ đếm gộp project/ngày + cộng `legacy_rows` lúc đọc + guard route; N-7/N-16, FQ-1..5 |
| Ghi dở (approval consumed/quota một phần) rồi commit `held` | Subtransaction bước 9; AT-1..AT-5 |
| Late success sau abort bị nuốt ⇒ gửi lại không an toàn | G4.7: bằng chứng bất biến + `reconciled_sent` + reinstate quota; AB-4..AB-6 |
| Hàng stop vắng / thành viên nhóm đổi đồng thời | Hàng stop sinh cùng đối tượng, vắng = deny; kiểm lại tập nhóm; C-8..C-11 |
| Cửa sổ in-flight bị hiểu nhầm là "đã chặn" | §9/G4 ghi rõ; S-1, AO-5, AO-8 |
| Auto persistent chạy vô hạn ngoài ý muốn | OD-1: opt-in tường minh + audit; vẫn bị lịch/quota/stop; timed ≤ 8h giữ nguyên; UI tách "Auto liên tục" vs "Auto có thời hạn"; P-8 |
| Tự duyệt (OD-2) bị dùng để lách QC | `approve` chỉ nhận revision `qc_pass`; audit `self_approved`; P-7 |
| `pq_abort_before_call` bị dùng để che một lần gửi đã xảy ra | quan sát worker, không phải bằng chứng; attempt vẫn đếm, không hoàn approval, chỉ về `held`, không retry mù (G4, AO-2..AO-5) |
| Lưu denial (DR-5) gây bão audit/held | held chỉ thoát qua `pq_release`; 1 audit/lần chuyển |
| Nhầm lẫn nhãn "unmerged" cũ trong HANDOFF | §1.1 sửa mục hiện hành |

## 19. Phụ lục UX/IA — Channel Management, Content Profile, Channel Automation (Owner đã chốt hướng UX; chỉ thiết kế)

**Phạm vi phê duyệt:** Owner duyệt *hướng UX/IA* này. Việc duyệt UX tách biệt với sáu quyết định kỹ thuật OD-1..OD-4, DR-5, O-1 (Owner chốt riêng ở rev. 3, §2; các quyết định đó được tích hợp vào phụ lục này); **không** phải duyệt implement, merge, activation hay bật gửi thật. CP06/CP07 Off; E/F = DENY; CP08 real send = DENY. Không quyền mới, không nới trần quota/mode. Mọi UI dưới đây là **[A] đề xuất**, chưa có code.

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
| **Channel Automation** | *cấu hình theo kênh*: tham gia automation, mode cấu hình (Off/Semi/Auto), lịch/tần suất, quota theo kênh — **chỉ trong khuôn khổ hợp đồng mode/quota đã chốt** (§4, §8; OD-1: Auto liên tục cần opt-in tường minh, Auto có thời hạn ≤ 8h giữ nguyên; OD-4: min với `daily_quota`) | tạo/sửa/xoá kênh, đổi credential, đổi nhóm, tự đặt trần mới |
| **Auto Post** | điều phối tổng thể, hàng đợi/trạng thái, **Emergency Stop HUB** (§9), mode/quota project hiện có | sửa cấu hình từng kênh; quản lý kênh |
| **Bài chờ duyệt** | duyệt Semi theo `(variant_revision, destination)` (§5.2) | — |

Channel Automation **tham chiếu cùng `social_channels.id`** (không bảng kênh thứ hai, không sao chép tên/nền tảng/trạng thái). Nơi lưu cấu hình theo kênh là quyết định schema của phase implement (**chưa thiết kế DDL ở đây**). Channel Automation hiển thị tên/nền tảng/nhóm/health **chỉ đọc** + link "Mở trong Channel Management"; Channel Management hiển thị tóm tắt automation **chỉ đọc** + link sang Channel Automation; Auto Post hiển thị tóm tắt chỉ đọc + link tới Channel Automation.

### 19.4 Phân biệt bắt buộc: cấu hình ≠ mode hiệu lực ≠ stop cấp trên

Mỗi dòng kênh hiển thị **ba lớp tách rời, không gộp thành một nhãn**:

1. **Cấu hình theo kênh** (chỉnh được): tham gia?, mode cấu hình, lịch, quota.
2. **Mode hiệu lực** (chỉ đọc, tính bằng hàm hiện có/hợp đồng §4): kết quả sau khi áp mode project/HUB, nguồn Auto (OD-1), quota min (OD-4). Hiển thị tách **"Auto liên tục"** (persistent, có opt-in) và **"Auto có thời hạn"** (cửa sổ ≤ 8h, còn bao lâu) — không gộp một nhãn Auto. Có thể **thấp hơn** cấu hình (vd. cấu hình Auto nhưng hiệu lực Off).
3. **Chặn do cấp trên** (chỉ đọc): Emergency Stop HUB/nhóm/kênh (§9), HUB/nhóm archived, kênh disabled/credential không hợp lệ (H1). Hiển thị *lý do* thật; không đọc được ⇒ "Không xác định", **không** đoán.

Cấu hình **không** ghi đè stop, mode project, trần 8 giờ của cửa sổ có thời hạn (legacy FN12, giữ nguyên) hay quota; Auto liên tục chỉ có khi opt-in tường minh còn hiệu lực và vẫn chịu stop/lịch/quota; UI không có điều khiển nâng trần/vượt cấp. Lưu cấu hình không tạo quyền mới: quyền ghi theo quyền hiện có (HUB `manager`; bật Auto vẫn Owner theo §10), **không thêm role/permission**. Copy UI không được nói "đang chạy Auto" khi chỉ là cấu hình.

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
| UX-07 | Lưu cấu hình không vượt trần mode/quota/stop; cửa sổ có thời hạn vẫn ≤ 8h (legacy); Auto liên tục chỉ khi opt-in tường minh (server từ chối; UI không đưa lựa chọn vượt cấp) | DB + unit |
| UX-14 | UI phân biệt "Auto liên tục" và "Auto có thời hạn"; gỡ stop: nút chỉ hiện đúng scope được phép (HUB/nhóm: Owner; kênh: manager được uỷ quyền), stop cấp trên hiển thị là chặn không gỡ được từ dòng kênh (OD-3) | render |
| UX-08 | Viewer chỉ đọc; thiếu quyền ghi ⇒ RPC từ chối; không role/permission mới | DB/RLS |
| UX-09 | Phân trang ổn định; bulk giới hạn N, kiểm quyền từng kênh, audit, không vượt trang | unit + DB |
| UX-10 | Trạng thái loading/empty/error/forbidden/stopped/conflict + Light/Dark/System + mobile | render + e2e smoke |
| UX-11 | Không số giả: counter đến từ truy vấn; thiếu dữ liệu ⇒ "—" | render |
| UX-12 | Regression: CP04, CP05 (kế thừa HUB→Platform→Brand→Channel), Content Studio cũ, Auto Post FN08–FN12, approvals, test CP06/CP07 không đổi | CI đầy đủ |
| UX-13 | `send_enabled`/CP06/CP07 vẫn Off; không đường gửi thật mới | catalog/DB test |

### 19.8 Ngoài phạm vi phụ lục

Không đụng module không liên quan; không workflow/config/Vercel/Supabase; không migration/schema/runtime trong PR này; không gọi mạng/live/RSS/social; không secret. OD-1..OD-4, DR-5, O-1 đã được Owner chốt hướng thiết kế (§2); điều đó không phải GO implement/merge/activation.

## 20. Xác minh tài liệu này

Chỉ docs. Rev. 4: đối chiếu thêm `pq_begin_send`/`pq_finish_delivery`/`pq_drop_lease` (`20261213100000_cp07_queue_rpcs.sql` ~73–75, 260–365; late_report cần attempt chưa đóng, ~353), `pq_delivery_edge_ok` (không có `held→reconciled_sent`, `…cp07_queue_schema.sql` ~148–158), claim CP07 kiểm `attempt_count<max_attempts` (~142/169), `claim_sports_auto_publish` (`20261129140000_auto_scan_cap_persistent_only.sql` ~66–93: `daily_quota` đếm hàng theo destination/ngày Dubai), `sports_delivery_routes` PK `(workspace, project)` + `route_send_state` + serialization claim/setter (`20261209*cp04_1*`). Rev. 3: đối chiếu trực tiếp `pq_begin_send` (`20261213100000_cp07_queue_rpcs.sql` ~260–290), hàm cạnh trạng thái + CHECK `outcome`/`held_reason` (`20261213090000_cp07_queue_schema.sql`), ràng buộc cửa sổ 8h/persistent + `daily_quota` (`20261128090000_sports_automation_modes.sql`); chưa có bước nào chạy DB/test (chỉ markdown, không migration). Phụ lục §19 (UX/IA): đã đọc `workspace-nav.tsx`, `workspace-nav.test.tsx`, `automation/page.tsx`, `hubs/[hubId]/channels|profiles/page.tsx` để ghi route/quyền hiện có. Đã đọc: HANDOFF, PRODUCT_ROADMAP/REQUIREMENTS, SYSTEM_ARCHITECTURE §8, CP06/CP07 design + acceptance, migrations CP04.1/CP07/FN08, `adapter.ts`, và xác minh `gh` (#124 merged, CI 49633763286, #118/#119/#123). Chưa chạy `npm run check`/DB test cục bộ (chỉ đổi markdown; CI PR là bằng chứng). Không gọi mạng ngoài GitHub API chỉ-đọc; không secret.
