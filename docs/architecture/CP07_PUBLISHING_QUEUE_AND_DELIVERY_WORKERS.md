# CP07 — Publishing Queue & Delivery Workers (DESIGN ONLY)

> **Trạng thái:** thiết kế, chưa triển khai. Issue #119. Baseline `main` = `30d1b718ce75da8cdae019d1d4c569e4340234fd` (merge CP06 #117, CI 49082205081 xanh).
> **Không có** runtime code, migration, workflow, entrypoint, worker, cron, lời gọi mạng/model/publisher hay truy cập Production trong PR này. CP06 **giữ Off** (kích hoạt hoãn: #118). CP08 sở hữu approval, eligibility/stop/quota cuối và uỷ quyền gửi ngoài; CP07 không triển khai phần đó.
> Nhãn: **[V]** đã xác minh trong code/migration tại baseline · **[A]** quyết định thiết kế · **[U]** chưa xác minh, là cổng trước khi kích hoạt.

## 0. Phạm vi và nguyên tắc

CP07 = hạ tầng hàng đợi bền vững cho hai loại job **tách biệt** (sinh nội dung / giao), lease + fencing, lập lịch công bằng, rate limit, retry/backoff+jitter, `outcome_unknown` + đối soát, dedup logic ổn định, DLQ, benchmark mock. Không thêm: UI, dịch vụ, dependency, tính năng ngoài roadmap CP07, quyết định approval/quota (CP08).

Nguyên tắc: **fail-closed** (thiếu dữ liệu/quyền/fence/hook CP08 ⇒ từ chối, không gửi) · **Off mặc định** (absence = Off) · **không blind resend** · **ledger độc lập** (H3) · **additive**: không sửa object CP04/05/06 và không sửa FN12 legacy.

### 0.1 Hợp đồng thực tế đã đọc [V]

| Nguồn | Điều rút ra |
|---|---|
| CP06 §3.5 H1 | Job chỉ tham chiếu `variant_revision_id` là `active_revision` **và** outcome mới nhất = `qc_pass`; payload `variant_revision_id, snapshot_id, channel_id, asset_id+spec_key, credential_version`; FK tương lai tới `cv_variant_revisions` phải `on delete restrict`; CP06 không sở hữu lease/retry. |
| CP06 H2 | Approval gắn `(variant_revision_id, destination)`; sửa tay = revision mới + QC lại; CP08 re-check eligibility/stop/quota **trước mỗi cuộc gọi ngoài**. |
| CP06 H3 | Ledger token CP06 tách khỏi lease CP07 và quota CP08; không chung counter/bảng. |
| CP06 §3.4 | Off theo HUB (`cp06_hub_settings`, absence = Off), phân lớp RPC N/S/C/X; `qc_pass` ≠ quyền publish. `no_valid_image` ⇒ không handoff. Import-boundary test: worker/FN12 không import `src/lib/variants/**`. |
| CP06 `cv_variants` | `unique (workspace_id, hub_id, story_id, channel_id)` = khoá logic variant; `cv_variants.active_revision` FK `(variant_id, active_revision)`. |
| FN12 legacy `publish_deliveries` | `unique(request_id)`, `unique(idempotency_key)`; trạng thái `queued/sending/succeeded/failed/cancelled`; `claim_social_deliveries` dùng `FOR UPDATE SKIP LOCKED`, limit 6, `attempt_count < 4`, **không** lease token; `sending` quá 5 phút ⇒ `failed/delivery_unconfirmed` + `next_attempt_at=NULL` (không auto-reclaim); backoff `5min·2^(n-1)` chỉ cho `rate_limited`, **không jitter**; `guard_delivery_claim` re-check stop/route dưới advisory lock (`CP409`). |
| CP04/04.1 | `social_channels` (unique `(workspace_id, hub_id, id, platform)`), `channel_credentials` + `credential_version`, `route_send_state(...)`, `hub_access_role/assert_hub_access`, worker identity qua `contentpilot_private.can_run_news(ws)`; mọi function nhạy cảm `security definer set search_path=''` + `revoke all from public, anon, authenticated, service_role`. |
| CP05 | `content_profile_snapshots` immutable, gắn `channel_id, platform`. |

**Hệ quả [A]:** không tái dùng `publish_deliveries` làm queue CP07 (khoá `unique(request_id)` và FK `content_publish_requests` gắn mô hình 1-post-1-destination; không có hub/story/channel/fence). CP07 thêm bảng `pq_*` mới, song song. FN12 giữ nguyên tới khi CP08 chuyển route có kiểm soát (§9).

## 1. Mô hình dữ liệu (đặc tả, không migration)

Tiền tố `pq_`. Bảng nghiệp vụ ở `public` (RLS bật, `revoke all` từ `anon`, `authenticated` chỉ `select` qua policy HUB-scoped; **không** DML trực tiếp). Cấu hình/bucket/audit ở `contentpilot_private` (revoke toàn bộ). Mọi khoá ngoại composite `(workspace_id, hub_id, …)` như CP06 để chặn chéo HUB/workspace.

### 1.1 `pq_hub_settings` (private) — công tắc Off [A]
`(workspace_id, hub_id, enabled boolean not null default false, set_by, set_at)`; absence = Off. Đổi chỉ qua RPC Owner-only `set_pq_hub_enabled` (cả hai chiều, ghi `pq_audit_log`). Độc lập với `cp06_hub_settings`; **delivery cần cả hai bật**? Không: CP06 Off chặn *sinh mới*, không chặn giao variant đã `qc_pass` (an toàn, tránh kẹt). CP07 Off chặn mọi việc mới của CP07 (lớp N §5).

### 1.2 `pq_generation_jobs` — job sinh nội dung (bao quanh CP06 batch) [A]
`id, workspace_id, hub_id, selection_id, batch_id (FK composite (workspace_id, hub_id, batch_id) → cv_generation_batches, restrict), state, attempt_count, max_attempts, next_attempt_at, last_error_code, created_at, updated_at, completed_at`; `unique (workspace_id, hub_id, batch_id)`. Lease của job sinh (`lease_token, fence, worker_id, lease_expires_at`) cũng ở bảng private `pq_leases` (khoá `(kind, job_id)`), cùng quy tắc N-LS.
State: `queued → leased → running → succeeded | failed_retryable(→queued) | dead | outcome_unknown | cancelled`.
Ranh giới: job chỉ là **phong bì lập lịch**. Token budget, reservation, claim gửi LLM, settlement, retry-planner (regenerate batch 2/variant 3) vẫn do RPC CP06 (`claim_batch_for_send`, `record_generation_result`…) — CP07 chỉ gọi chúng. `attempt_count` ở đây đếm lỗi hạ tầng (worker chết, lease hết), **không** đếm vòng regenerate QC của CP06. Lease hết khi `running` (đã có reservation CP06 ambiguous) ⇒ `outcome_unknown`; xử lý bằng RPC settle/reconcile của CP06 (lớp S), **không** gọi lại LLM mù.

### 1.3 `pq_deliveries` — job giao, một dòng cho mỗi khoá logic [A]
```
id, workspace_id, hub_id, story_id, channel_id, platform, variant_id,
repost_epoch int not null default 0,                    -- chỉ CP08 tăng (§4.3)
revision int not null -- "variant_revision_id" (H1) = cặp (variant_id, revision); cv_variant_revisions KHÔNG có cột id đơn [V: PK (variant_id, revision), unique scope_key (workspace_id, hub_id, variant_id, revision)]
                      -- FK (workspace_id,hub_id,variant_id,revision) -> cv_variant_revisions scope_key ON DELETE RESTRICT  (H1)
snapshot_id          -- FK content_profile_snapshots (restrict)
asset_id, spec_key   -- FK (asset_id,spec_key) -> cv_image_derivatives (restrict)
credential_version int,                                  -- FK/ghi nhận để CP08 phát hiện drift
state text, attempt_count, max_attempts, next_attempt_at,
-- lease_token/fence/worker_id/lease_expires_at: KHÔNG ở bảng public này, nằm ở contentpilot_private.pq_leases (§3.3 N-LS)
external_post_id text null, idempotency_key text not null, last_error_code text null,
held_reason text null, created_at, updated_at, completed_at
UNIQUE (workspace_id, hub_id, story_id, channel_id, repost_epoch)   -- AC10 logic dedup
-- Ràng buộc variant↔story↔channel: thêm FK (workspace_id,hub_id,variant_id,story_id,channel_id) -> cv_variants nếu unique tương ứng tồn tại [U: kiểm khi implement]; nếu không, trigger BEFORE INSERT/UPDATE bắt buộc variant_id thuộc đúng (story_id, channel_id). Tương tự cho attempts (variant_id = delivery.variant_id lúc ghi). Trigger bất biến định danh KHÔNG khoá revision/snapshot_id/asset_id/spec_key (supersede đổi chúng).
UNIQUE (workspace_id, hub_id, id)                  -- đích FK composite của pq_delivery_attempts / pq_dead_letters
UNIQUE (idempotency_key)  -- = sha256 hex của (workspace_id|hub_id|story_id|channel_id|repost_epoch); KHÔNG chứa revision
```
Ràng buộc: FK composite `(workspace_id, hub_id, story_id, channel_id)` → `cv_variants` (khoá logic variant, [V] có unique); CHECK `external_post_id is null or state in ('sent','reconciled_sent')`; CHECK `completed_at` ⇔ trạng thái terminal; trigger chặn `fence`/`attempt_count` giảm và chặn sửa cột định danh (kiểu `guard_destination_channel`). `idempotency_key` ổn định qua revision ⇒ cùng khoá gửi tới provider nếu provider hỗ trợ idempotency [U].

### 1.4 `pq_delivery_attempts` — nhật ký append-only [A]
`(workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision, started_at, ended_at, outcome ∈ {sent, rejected, rate_limited, transient_prelive, unknown, late_report}, error_code, external_post_id)`; `unique (delivery_id, attempt_no)`; **FK composite** `(workspace_id, hub_id, delivery_id) → pq_deliveries (workspace_id, hub_id, id)` (cần `unique (workspace_id, hub_id, id)` trên `pq_deliveries`) **ON DELETE RESTRICT** và `(workspace_id, hub_id, variant_id, revision) → cv_variant_revisions` scope_key **RESTRICT** (revision của attempt không bị mất; supersede chỉ đổi `pq_deliveries.revision`, attempt cũ giữ revision cũ). `fence` thật không lưu ở bảng đọc được (N-LS); `late_report` đối chiếu qua `pq_leases`/cột private `attempt_fence` ở `contentpilot_private.pq_attempt_fences (delivery_id, attempt_no, fence)`; chỉ INSERT/UPDATE-once qua RPC. Chỉ lưu mã lỗi nội bộ `^[a-z][a-z0-9_]{0,39}$` (như `publish_deliveries.last_error_code`); không lưu body/token/message provider.

### 1.5 `pq_rate_buckets` (private) và `pq_fair_state` (private) [A]
- `pq_rate_buckets (scope_kind ∈ {platform, bot, channel}, scope_key, workspace_id, tokens numeric, capacity, refill_per_sec, updated_at)`; `bot` khoá = `(workspace, hub, channel_credential)` (nhận diện bằng id nội bộ, không bao giờ bằng giá trị token).
- `pq_fair_state (workspace_id, hub_id, last_served_at, served_count)`.

### 1.6 `pq_dead_letters` [A]
`(workspace_id, hub_id, delivery_id xor generation_job_id [CHECK XOR + FK composite tới `pq_deliveries`/`pq_generation_jobs`, cả hai có unique (workspace_id,hub_id,id)], reason_code, final_state snapshot jsonb ≤ 2KB, dead_at, resolved_by, resolution ∈ {requeued, abandoned})`. `dead` là trạng thái; bảng DLQ là bản ghi vận hành có retention (§6.4). FK composite `(workspace_id, hub_id, delivery_id) → pq_deliveries` **RESTRICT** (job `dead` còn dòng DLQ không bị dọn trước retention DLQ). Requeue từ DLQ chỉ qua RPC có vai trò + chứng cứ N-ZB(c) nếu từng `sending` (§4.4).

### 1.7 `pq_audit_log` (private), `pq_config` (private)
Audit mọi đổi Off/On, requeue/resolve, đổi cấu hình. `pq_config` giữ tham số §6 với **trần cứng nằm trong code SQL** (cấu hình chỉ hạ, không nâng quá trần).

## 2. Máy trạng thái giao (delivery) [A]

```
            enqueue                 CP08 release (hook, §5.3)
 (none) ───────────► held ───────────────────────────► queued ◄────────────────────────────┐
                      ▲  ▲ supersede revision (§4.2)      │ claim (fence+1, token, rate token)│ retry (backoff+jitter)
                      │  └───────────────────────────────┤                                    │
                      │                                   ▼                                    │
                      │                                 leased ── lease expired (CHƯA gửi) ──► queued (không tính attempt)
                      │                                   │ begin_send (commit TRƯỚC khi gọi ngoài; CP08 hook ALLOW)
                      │                                   ▼
                      │                                 sending ── finish ──► sent
                      │                                   │   │── finish(chỉ lỗi connect: chưa mở được kết nối; 429 chỉ khi có hợp đồng provider §4.5) ──► queued (backoff) | dead (hết attempt)
                      │                                   │   │── finish(4xx từ chối chắc chắn) ──► dead (rejected)
                      │                                   │   └── lease hết / timeout / 5xx / reset sau khi đã ghi request ──► outcome_unknown
                      │                                   ▼
                      │                          outcome_unknown ── reconcile: bằng chứng đã gửi ──► reconciled_sent
                      │                                   │         reconcile: N-ZB(c) = tra cứu provider kết luận chưa gửi VÀ (không còn sender HOẶC provider ép idempotency/fencing đã xác minh) ──► queued
                      │                                   └── không đủ điều kiện / quá hạn (chỉ để GHI NHẬN) ──► needs_manual (người dùng quyết) 
 cancelled: từ held|queued|leased (không từ sending/outcome_unknown)
 Terminal: sent, reconciled_sent, cancelled; `dead` là điểm dừng có thể requeue có audit (§2.1). `outcome_unknown`/`needs_manual` KHÔNG tự thoát bằng thời gian.
```
Bất biến: **không có cạnh nào từ `sending`/`outcome_unknown` về `queued` mà không có chứng cứ "chưa gửi" được ghi** (AC N-1, N-2). `leased` ≠ `sending`: chỉ `begin_send` (một commit riêng, trước cuộc gọi ngoài) tạo trạng thái có thể đã gửi; vì vậy lease hết ở `leased` an toàn để reclaim, ở `sending` phải là `outcome_unknown`. Thay thế `next_attempt_at = NULL` ngầm của FN12 bằng trạng thái tường minh (roadmap CP07 AC).

### 2.1 Bảng chuyển trạng thái giao — chuẩn tắc (cạnh ngoài bảng bị trigger từ chối)
| Từ | Sang | Chỉ qua | Điều kiện / ghi chú |
|---|---|---|---|
| (none) | `held` | `pq_enqueue_delivery` | H1 OK, chưa có tombstone |
| `held` | `queued` | `pq_release` (CP08, stub deny) | approval đúng revision |
| `queued` | `leased` | `pq_claim_deliveries` | fence+1, token, bucket, in-flight |
| `leased` | `queued` | `pq_expire_leases` | chưa `begin_send` ⇒ không tính attempt |
| `leased`/`queued` | `held` | claim/`pq_supersede_revision`/H1 stale | fence+1 |
| `leased` | `sending` | `pq_begin_send` | hook ALLOW, H1 OK, lease khớp |
| `sending` | `sent` | `pq_finish_delivery` | fence khớp, `external_id` |
| `sending` | `queued` | `pq_finish_delivery` | chỉ **hai** ca: (1) lỗi DNS/TCP **connect** (chưa mở được kết nối ⇒ chưa có byte nào); (2) HTTP 429 **chỉ khi** `pq_config.provider_429_rejects` đã bật theo từng nền tảng sau khi hợp đồng provider được xác minh (429 = từ chối không tác dụng phụ; mặc định **tắt** ⇒ 429 là `unknown`). **TLS (kể cả trước khi ghi)**, reset, timeout, mọi lỗi khác ⇒ `unknown`. Classifier là hàm thuần có test (N-17); attempt `transient_prelive`/`rate_limited`, backoff+jitter |
| `sending` | `outcome_unknown` | (đã nêu) | mọi lỗi còn lại |
| `sending` | `dead` | `pq_finish_delivery` | 4xx từ chối / 401 / hết `max_attempts` |
| `sending` | `outcome_unknown` | `pq_finish_delivery` hoặc `pq_expire_leases` | timeout/5xx/reset/lease hết |
| `outcome_unknown` | `reconciled_sent` | `pq_reconcile_delivery` / `late_report` | bằng chứng đã gửi |
| `outcome_unknown` | `queued` | `pq_reconcile_delivery` | **chỉ** theo N-ZB(c): `E AND (S OR F)` (E = tra cứu provider kết luận chưa gửi; S = không còn sender; F = provider ép idempotency/fencing đã xác minh); xác nhận manager **không đủ một mình**; audit; Owner nếu từng `sending` |
| `outcome_unknown` | `needs_manual` | `pq_reconcile_delivery` / sweeper | chỉ để ghi nhận quá `reconcile_deadline`; **không** về `queued` |
| `needs_manual` | `reconciled_sent` / `queued` / `cancelled` | `pq_reconcile_delivery` / `pq_cancel` | `queued` theo N-ZB(c) đủ `E AND (S OR F)`; `cancelled` bởi manager+ kèm lý do (đóng job, **không** gửi lại; không phải chứng cứ để requeue) |
| `held`/`queued`/`leased` | `cancelled` | `pq_cancel` | khoá `pq_deliveries FOR UPDATE`; thua `begin_send` ⇒ `cancel` trả `too_late`, thắng ⇒ `begin_send` trả `stale_lease`; **không** từ `sending` |
| `dead` | `queued` | `pq_requeue_dead` | manager+, audit; nếu từng `sending` cần đủ N-ZB(c) `E AND (S OR F)`; cùng epoch/khoá logic, không qua xoá tombstone |
| `dead` | `needs_manual` | `pq_requeue_dead` | từng `sending` mà thiếu chứng cứ; **không** terminal, `completed_at` NULL khi rời `dead` |
| mọi non-terminal trừ `held` | `reconciled_sent` | `late_report` (§3.2) | khớp `(delivery_id, fence)` của attempt; huỷ re-send đang chờ |
Không có cạnh nào từ `sent`/`reconciled_sent` (kể cả sau retention, nhờ tombstone) về `queued`: gửi lại sau `sent` chỉ bằng repost = **epoch mới** (§4.3). Terminal thật: `sent`, `reconciled_sent`, `cancelled`. `dead` có thể requeue có audit. `failed_retryable` chỉ tồn tại ở job sinh (§1.2), không ở giao.

Máy trạng thái job sinh nội dung: §1.2 (tương tự, `running` ≙ `sending`).

## 3. Lease, fencing, ranh giới giao dịch [A]

Mọi RPC là `security definer set search_path=''`, `revoke all from public, anon, authenticated, service_role`, grant chỉ cho định danh worker; tất cả đầu vào validate (uuid/enum/độ dài), lỗi trả mã chung (không rò lỗi DB).

| RPC | Lớp | Giao dịch (1 tx trừ khi nêu) | Hành vi |
|---|---|---|---|
| `pq_enqueue_delivery(variant_revision_id)` | N | 1 tx | Khoá `cv_variants` dòng; xác minh H1 (active_revision, outcome mới nhất `qc_pass`, asset binding, snapshot, kênh `active/enabled`, credential_version hiện hành, HUB hoạt động); `INSERT … ON CONFLICT (logic key) DO NOTHING` ⇒ idempotent; tạo `held`. Không có asset hợp lệ (`no_valid_image`) ⇒ từ chối `no_handoff`. |
| `pq_supersede_revision(variant_id)` | N | 1 tx | Revision active đổi (human_edit/regenerate) khi job `held/queued/leased` ⇒ cập nhật `variant_revision_id`, **đưa về `held`**, vô hiệu approval (CP08). Job `sending/outcome_unknown/sent/*` ⇒ từ chối, giữ nguyên (không gửi lần 2). |
| `pq_claim_deliveries(worker_id, limit)` | N | 1 tx: expire-sweep → chọn → rate token → cập nhật | Xem §6.2; `FOR UPDATE SKIP LOCKED`, `fence = fence+1`, `lease_token = gen_random_uuid()`, `lease_expires_at = clock_timestamp()+lease_leased`, state `leased`. Trả **tham chiếu** (không trả body/credential). |
| `pq_begin_send(id, lease_token, fence)` | N | **1 tx riêng, commit trước cuộc gọi ngoài** | So khớp `(lease_token, fence)` và lease chưa hết; HUB On; lock chia sẻ như `guard_delivery_claim`; gọi `contentpilot_private.pq_send_authorization(delivery)` (hook CP08, mặc định **DENY**); `attempt_count+1`; insert attempt `unknown`; state `sending`; `lease_expires_at = now()+lease_sending`. |
| (cuộc gọi ngoài) | — | **ngoài mọi giao dịch DB** | Không giữ khoá DB khi gọi mạng. Timeout cứng < `lease_sending`. |
| `pq_finish_delivery(id, lease_token, fence, outcome, external_id, error_code)` | S | 1 tx | Fence khớp (hoặc `late_report`, §3.2). Một kết quả duy nhất (`external_id` xor `error_code`, như `finish_social_delivery`). Lớp S: chạy được khi Off. |
| `pq_heartbeat(id, lease_token, fence)` | S | 1 tx | Gia hạn lease tối đa `max_total_lease`; chỉ ở `leased`/`running` (sinh) — **không** gia hạn `sending` (thời gian gửi bị chặn bởi timeout). |
| `pq_expire_leases()` | S | 1 tx, gọi trong claim + sweeper | `leased` hết hạn ⇒ `queued` (không tính attempt, `fence+1` để token cũ vô hiệu); `sending` hết hạn ⇒ `outcome_unknown` (**giữ**, không bao giờ `queued` — N-ZB); `running` (sinh) hết hạn ⇒ `outcome_unknown`. Dùng `clock_timestamp()` của DB, không dùng đồng hồ worker. Hết hạn cục bộ chỉ chứng minh "DB không còn thấy lease", không chứng minh provider chưa nhận. |
| `pq_reconcile_delivery(id, evidence_kind, external_id?)` | O/S | 1 tx | Xem §4.4. |
| `pq_requeue_dead`, `pq_cancel`, `set_pq_hub_enabled` | O | 1 tx + audit | Vai trò ≥ `manager` (HUB) cho requeue/cancel có điều kiện; Owner cho công tắc. |

### 3.0 Principal, vai trò, phạm vi workspace theo RPC (chuẩn tắc)
| RPC | Principal | Vai trò/ cổng | Workspace lấy từ |
|---|---|---|---|
| `pq_enqueue_delivery`, `pq_supersede_revision` | worker giao (`can_run_delivery_worker`) hoặc thành viên HUB `editor`+ qua RPC bọc của CP08 | cổng trong thân | dòng `cv_variants` |
| `pq_claim_deliveries(ws,…)` | worker giao | `can_run_delivery_worker(ws)` | tham số `ws` được kiểm với registry |
| `pq_begin_send/finish/heartbeat` | worker giao | cổng + `(lease_token, fence)` | dòng delivery |
| `pq_expire_leases(ws)` | worker giao (per-workspace; **không** sweep toàn cục, **không** grant chung cho `authenticated` không cổng) | `can_run_delivery_worker(ws)` | tham số `ws` kiểm registry |
| `pq_reconcile_delivery`, `pq_cancel`, `pq_requeue_dead` | thành viên HUB `manager`+ (Owner cho requeue từ `sending`), hoặc worker giao chỉ với bằng chứng `sent`/`late_report` | `hub_access_role` | dòng delivery |
| `set_pq_hub_enabled` | Owner | owner check | tham số, kiểm |
| RPC job sinh | worker sinh (`can_run_generation_worker`) | cổng trong thân | dòng job |
N-13 phải test sai principal cho **từng** RPC trong bảng này (kể cả `expire`, `enqueue`, `supersede`).

### 3.1 Fencing fail-closed
Mọi RPC ghi trạng thái so khớp `(lease_token, fence)`; thiếu/lệch ⇒ `stale_lease` (SQLSTATE riêng, không sửa gì). `fence` tăng đơn điệu mỗi lần claim/reclaim, không bao giờ giảm (trigger). Worker "zombie" sau khi lease hết không thể ghi `sent`/`failed`. Kiểm tra lease **trong cùng câu lệnh UPDATE** (`WHERE … lease_token=$1 AND fence=$2 AND lease_expires_at > clock_timestamp()`), không đọc-rồi-ghi.

### 3.2 `late_report` an toàn
Worker hoàn tất cuộc gọi sau khi job rời `sending` (`outcome_unknown`, `needs_manual`, hoặc đã requeue `queued/leased`): `pq_finish_delivery` với `(delivery_id, fence)` trùng một attempt `sending` đã ghi (đối chiếu `pq_attempt_fences`) **và `lease_token` khớp hash đã lưu trong `pq_attempt_fences (delivery_id, attempt_no, fence, lease_token_hash)`** (fence là số nhỏ dễ đoán, không đủ để xác thực) được ghi là `late_report`: **gửi thành công + external_id** ⇒ `reconciled_sent` từ bất kỳ trạng thái non-terminal nào trừ `held` và **huỷ mọi re-send đang chờ** (job requeue/leased được chuyển thẳng `reconciled_sent`; worker đang giữ lease mới sẽ nhận `stale_lease`); thất bại ⇒ giữ nguyên trạng thái, **không** coi là bằng chứng "chưa gửi" (có thể của cuộc gọi khác, và một báo cáo thất bại không chứng minh không có sender khác). Fence không khớp attempt nào ⇒ `stale_lease`. Test P-6, N-12.

### 3.3 Quy tắc chuẩn tắc (đã hợp nhất từ EGM review; không còn mục "để sau")
- **N-H1 Tái kiểm H1 trong tx.** CP06 không có trigger sang CP07 ⇒ `pq_claim_deliveries` và `pq_begin_send` phải, cùng tx, khoá theo **thứ tự cố định** `pq_hub_settings (FOR SHARE)` → `cv_variants (FOR SHARE)` → `pq_rate_buckets` (theo `scope_kind, scope_key` tăng dần) → `pq_deliveries (FOR UPDATE)` và xác minh lại: `active_revision = revision`, outcome mới nhất `qc_pass`, derivative chưa invalid, snapshot khớp kênh, `credential_version` hiện hành, kênh `active/enabled`. Lệch ⇒ `held` (`held_reason='h1_stale'`), `fence+1`, không gửi. Áp dụng cả khi CP06 Off. **Thứ tự khoá toàn cục cho MỌI RPC ghi** (enqueue, supersede, claim, expire, begin_send, finish, heartbeat, reconcile, late_report, cancel, requeue_dead, dọn retention, set_pq_hub_enabled): `pq_hub_settings` → `cv_variants` → `pq_rate_buckets` → `pq_deliveries` → `pq_leases`/`pq_attempt_fences`; nhiều dòng cùng bảng luôn khoá theo `id` tăng dần. `pq_expire_leases` **không** UPDATE trước: nó chọn ứng viên (đọc không khoá), rồi khoá theo thứ tự trên và kiểm lại điều kiện hết hạn dưới khoá. **Claim:** (1) chọn ứng viên bằng đọc **không khoá** (chỉ là gợi ý để suy ra tập settings/variants/bucket cần khoá); (2) khoá settings → variants → buckets theo thứ tự trên; (3) **cuối cùng** `pq_deliveries WHERE id = ANY(ứng viên) AND state='queued' ORDER BY id FOR UPDATE SKIP LOCKED`, kiểm lại điều kiện dưới khoá; (4) chỉ trừ token/đếm in-flight cho dòng **thực sự** khoá được (bucket đã giữ từ bước 2). `SKIP LOCKED` chỉ ở bước cuối nên không chờ ⇒ không vòng chờ; ứng viên bị bỏ qua không tốn token. Không RPC nào khoá bucket sau khi đã khoá một dòng `pq_deliveries`. `set_pq_hub_enabled` khoá `pq_hub_settings FOR UPDATE` đầu tiên (test C-1, C-8 phủ tất cả RPC trên).
- **N-ID Định danh và ranh giới grant (D-3 ĐÃ ĐÓNG, Owner duyệt).** Worker giao có **định danh riêng**: bảng private `contentpilot_private.pq_delivery_workers (workspace_id pk, user_id unique)` (không grant, cùng mô hình `sports_news_workers`), hàm `contentpilot_private.can_run_delivery_worker(ws)` kiểm `auth.uid()` trên bảng đó, **principal auth khác** với worker tin (FN12/`can_run_news`) và worker sinh (`pq_generation_workers`/`can_run_generation_worker`). Mỗi tập RPC chỉ gọi được bởi principal của mình: RPC giao kiểm `can_run_delivery_worker`, RPC sinh kiểm `can_run_generation_worker`, worker tin không gọi được `pq_*`; không principal nào được cả hai. RPC theo id suy `workspace_id` từ dòng, không từ tham số; `pq_claim_deliveries` per-workspace. Không service-role, không bypass RLS; CP07 **không cấp phát/tạo credential hay user thật** (chỉ spec; provisioning là cổng kích hoạt, §10). CP04.1 `read_route_channel_credential` kiểm `can_run_news` nên worker giao **không** dùng được nguyên trạng: CP07 không sửa CP04.1; đường đọc credential của worker giao là cổng CP08/implement (RPC riêng đọc credential theo `channel_id`, kiểm `can_run_delivery_worker` + route, trả giá trị chỉ trong bộ nhớ worker), nếu chưa có ⇒ `begin_send` không thể chạy (fail-closed).
- **N-LS Bí mật lease.** `lease_token`, `fence`, `worker_id`, `lease_expires_at` nằm ở **bảng private `contentpilot_private.pq_leases (delivery_id pk, lease_token, fence, worker_id, lease_expires_at)`** (không grant); `pq_deliveries` public chỉ có cột an toàn (`state, attempt_count, next_attempt_at, external_post_id, last_error_code, held_reason…`) và `authenticated` chỉ có **column-level select** các cột đó. `pq_dead_letters.final_state`, attempts đọc được và audit không chứa token/fence/worker_id; test chuỗi nhạy cảm N-8 + test `select lease_token` bị từ chối.
- **N-ZB Zombie/hết hạn cục bộ KHÔNG chứng minh "chưa gửi".** Hết `lease_sending`, hết `http_timeout`, hay bất kỳ thời gian trôi qua nào **không** chứng minh provider chưa nhận request, và **không** fence được worker bị tạm dừng (GC/SIGSTOP/VM freeze) rồi gửi muộn tại provider. Quy tắc: (a) mặc định `outcome_unknown` ⇒ **giữ** (held); (b) **không** chuyển về `queued` chỉ vì timeout/elapsed/lease hết/chứng cứ không kiểm chứng được; (c) về `queued` chỉ khi **`E AND (S OR F)`**: **E** = tra cứu provider chỉ-đọc, có thẩm quyền (hợp đồng đã xác minh), kết luận không có post khớp `idempotency_key` — xác nhận có cấu trúc của manager **không phải E và không đủ một mình**; **S** = không còn sender chưa kết thúc (attempt cuối đã `finish`/`late_report`, hoặc worker được xác nhận chết/cô lập); **F** = provider **ép buộc idempotency/fencing** theo `idempotency_key` (đã xác minh tài liệu chính thức). Hiện E và F đều [U] ⇒ coi như **không có** ⇒ chưa có đường requeue; (d) còn lại ⇒ `needs_manual`. Worker vẫn tự hủy trước hạn và không phát request nếu quá deadline đơn điệu, nhưng đó chỉ là giảm rủi ro, **không** là cơ sở an toàn. CP08 nhận hợp đồng này: không có đường tự retry từ `outcome_unknown`/`needs_manual`.
- **N-RL Rate và in-flight nguyên tử.** Trong `pq_claim_deliveries`, sau khoá `pq_hub_settings` và `cv_variants`, khoá các dòng `pq_rate_buckets` (kênh, bot, nền tảng) theo thứ tự tăng dần của `(scope_kind, scope_key)` rồi **mới** đếm in-flight (`leased+sending`) và trừ token; vì mọi claim cùng kênh tuần tự trên dòng bucket ⇒ trần in-flight/rate không bị vượt khi đồng thời (C-6, C-9).
- **N-TB Dedup tombstone qua retention.** Dọn terminal (90 ngày) **không xoá khoá logic**: trước khi xoá job `sent/reconciled_sent`, RPC dọn ghi `contentpilot_private.pq_dedup_tombstones (workspace_id, hub_id, story_id, channel_id, repost_epoch, idempotency_key, external_post_id_hash, sent_at)` unique trên khoá logic; RPC dọn khoá `cv_variants FOR UPDATE` (cùng thứ tự N-H1) khi ghi tombstone + xoá; `pq_enqueue_delivery` kiểm tombstone **sau** khi đã giữ khoá `cv_variants` ⇒ không có cửa sổ tombstone-chưa-ghi/job-đã-xoá (test C-10 cleanup vs enqueue). `pq_enqueue_delivery` kiểm tombstone ⇒ `already_sent` (không tạo lần gửi 2). Tombstone **không bao giờ bị xoá để cho phép gửi lại cùng epoch** (kể cả bởi Owner, RPC dọn hay requeue): repost = **epoch mới** (khoá logic mới, §4.3); tombstone và audit của epoch cũ được giữ. Không lưu body/token.
- **N-TX Chuyển trạng thái chuẩn tắc.** Xem bảng §2.1; mọi cạnh không có trong bảng bị trigger từ chối. `pq_enqueue_delivery` trả `(state, revision)` hiện có khi conflict.

## 4. Dedup logic, revision, repost, đối soát

### 4.1 Khoá logic ổn định [A]
`(workspace_id, hub_id, story_id, channel_id, repost_epoch)` — "canonical story" = `cv_stories.id`. Không chứa revision/snapshot/asset ⇒ variant revision mới **không** tạo job thứ hai; sau khi job tới `sending` trở đi, revision mới không có đường gửi (AC10 PRODUCT_REQUIREMENTS).

### 4.2 Revision đổi trước khi gửi
`pq_supersede_revision` (§3): chỉ `held/queued/leased`; sau supersede job về `held` và cần CP08 release lại với approval đúng revision mới (H2). `leased` bị supersede ⇒ fence+1 để token cũ không `begin_send`.

### 4.3 Repost [A]
Đăng lại là thao tác **riêng, được uỷ quyền** của CP08: tăng `repost_epoch` tạo khoá logic mới. Tombstone/audit của epoch cũ giữ nguyên, không bị xoá/sửa để gửi lại cùng epoch. CP07 chỉ cung cấp cột và unique; **không** có RPC repost (CP08 sở hữu). Hook không tồn tại ⇒ không có cách repost ngoài SQL thủ công của Owner (ghi audit).

### 4.4 Reconcile — không blind resend [A]
`outcome_unknown` thoát chỉ bằng một trong:
1. **Bằng chứng đã gửi** (platform tra cứu chỉ-đọc trả post id, hoặc `late_report`, hoặc người có quyền xác nhận kèm `external_id`) ⇒ `reconciled_sent`.
2. **Về `queued` (gửi lại) chỉ khi hội đủ N-ZB(c):** công thức `E AND (S OR F)`: **E** = tra cứu provider chỉ-đọc có thẩm quyền xác nhận không có post khớp `idempotency_key` (xác nhận có cấu trúc của `manager`+ chỉ bổ sung, **không phải E**); **S** = không còn sender chưa kết thúc (attempt cuối đã `finish`/`late_report`, hoặc worker được xác nhận chết/cô lập); **F** = provider ép idempotency/fencing theo `idempotency_key` (đã xác minh tài liệu). E, F hiện [U] ⇒ coi như không có. **Owner** bắt buộc nếu job từng `sending` (quyền, không thay cho chứng cứ). Ghi `pq_audit_log` + `attempt_count` giữ nguyên; vẫn qua hook CP08 ở `begin_send`.
3. **Thời gian trôi qua KHÔNG phải bằng chứng.** Không có bằng chứng (kể cả quá `lease_sending`, `http_timeout`, 24h) ⇒ giữ `outcome_unknown`; quá `reconcile_deadline` (24h) chỉ chuyển `needs_manual` để báo người vận hành (không tự gửi, không tự huỷ, không tự `queued`). Bằng chứng không kiểm chứng được (log tự khai của worker, "không thấy lỗi", xác nhận manager đơn thuần) bị từ chối làm E.
**[U]** Telegram/Discord/Facebook có cung cấp tra cứu theo idempotency/nội dung hay ép idempotency/fencing hay không chưa xác minh bằng tài liệu chính thức ⇒ mặc định đối soát **thủ công**, và đường (ii)-provider coi như **không tồn tại** cho tới khi xác minh (cổng kích hoạt, §10). CP07 chỉ định nghĩa giao diện `reconcile` (đầu vào bằng chứng), không gọi mạng. **CP08 handoff:** CP08 không được thêm retry/auto-requeue từ `outcome_unknown`/`needs_manual` dựa trên timeout; mọi requeue đi qua `pq_reconcile_delivery` với điều kiện trên.

### 4.5 Phân loại lỗi gửi [A] (mock định nghĩa mã; nhà cung cấp thật [U])
| Quan sát | Kết quả |
|---|---|
| Lỗi DNS/TCP **connect** (chưa mở được kết nối) | `transient_prelive` ⇒ retry |
| HTTP 429 (kèm retry-after) | `rate_limited` ⇒ retry **chỉ khi** hợp đồng provider đã xác minh 429 = từ chối không tác dụng phụ (`provider_429_rejects`, mặc định tắt, [U]); nếu không ⇒ `unknown` |
| **TLS** (kể cả handshake/alert trước khi ghi), reset, EOF | `unknown` ⇒ `outcome_unknown` (không phân biệt được chưa/đã ghi byte) |
| 400/403/404 từ chối chắc chắn | `rejected` ⇒ `dead` (không retry) |
| 401 / credential không hợp lệ | `dead` + `credential_invalid`; **không** retry cùng credential; CP04 `record_channel_health` do CP04 sở hữu |
| Timeout sau khi ghi request, 5xx, reset kết nối, lease hết | `unknown` ⇒ `outcome_unknown` (có thể đã gửi) |

## 5. Off, quyền, RLS, hook CP08

### 5.1 Lớp RPC khi Off
**N** (việc mới; chặn khi Off, kể cả gọi trực tiếp, `feature_disabled`): `pq_enqueue_delivery, pq_supersede_revision, pq_claim_deliveries, pq_begin_send, pq_enqueue_generation, pq_claim_generation`. **S** (an toàn/thanh toán, luôn chạy): `pq_finish_*, pq_heartbeat, pq_expire_leases, pq_reconcile_*`. **O** (Owner/manager): `set_pq_hub_enabled, pq_requeue_dead, pq_cancel`. Race: RPC lớp N đọc `pq_hub_settings` `FOR SHARE`, `set_pq_hub_enabled` `FOR UPDATE` (như CP06 §3.4) ⇒ disable thắng hoặc claim đã commit trước đó; claim đã commit rồi `begin_send` sau Off bị chặn ⇒ không có cuộc gọi mới sau khi Off quan sát được (không hứa 0 tuyệt đối cho cuộc gọi đã rời đi — TOCTOU, đúng ngôn ngữ roadmap CP08).

### 5.2 Quyền, RLS, least privilege
- Worker identity — **D-3 ĐÃ ĐÓNG (Owner duyệt):** định danh giao riêng, registry private riêng, principal auth riêng, grant tối thiểu, không service-role, không provisioning credential thật trong CP07. Chi tiết chuẩn tắc ở §3.3 N-ID. **[V]** `can_run_news` không phải grant mà là kiểm danh tính trên bảng private `sports_news_workers` (PK `workspace_id`; `security invoker`, `search_path=''`) ⇒ tách chỉ có nghĩa khi **bảng riêng + user auth khác** (cùng user = hình thức). Ba principal tách biệt: worker tin (FN12) / worker sinh / worker giao. RPC `pq_*`: `security definer`, `search_path=''`, revoke `public, anon, authenticated, service_role` rồi grant `authenticated` kèm cổng `can_run_delivery_worker`/`can_run_generation_worker` trong thân (như `claim_social_deliveries`); không grant chéo (test N-8, N-13).
- RLS: `pq_*` public: `select` cho thành viên HUB (`hub_access_role` ≥ viewer, đúng mô hình CP03/CP04), **không** policy ghi; ghi chỉ qua RPC. Bảng private: không grant.
- Payload job chỉ chứa id tham chiếu; worker lấy body/asset/credential qua RPC đọc có kiểm quyền (credential qua cơ chế CP04 `read_*_credential`, không bao giờ nằm trong job/log/DLQ).
- Không giá trị bí mật trong `pq_dead_letters.final_state`, attempts, audit; mã lỗi nội bộ.

### 5.3 Hook CP08 (đặc tả, mặc định từ chối) [A]
`contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text` — CP07 ship bản **stub trả `'deny:cp08_not_installed'`**; CP08 thay thế bằng: approval đúng `(variant_revision_id, destination)`, eligibility lại, Emergency Stop HUB/nhóm/kênh, quota (đặt chỗ nguyên tử), image gate, route. `pq_release` (held→queued) cũng do CP08 sở hữu (stub deny). Hệ quả: dù CP07 được merge, không đường nào gửi được cho tới khi CP08 được Owner duyệt; test dùng hook giả chỉ trong DB disposable.

## 6. Mặc định có giới hạn và lý do [A] (đều là *giá trị khởi điểm*, không là claim hiệu năng; hạ được qua `pq_config`, không nâng quá trần cứng)

| Tham số | Mặc định | Trần | Lý do |
|---|---|---|---|
| Worker đồng thời (toàn cục) | 4 | 16 | Giữ số kết nối DB/RPC nhỏ trên Postgres/Vercel hiện có; chưa có số đo [U] |
| Claim batch | 6 | 10 | Khớp FN12 `limit 6` đã vận hành |
| Lease `leased` | 30 s | 120 s | Chỉ chuẩn bị tới `begin_send`; ngắn để reclaim nhanh khi worker chết, an toàn vì chưa gửi |
| Lease `sending` | 90 s | 300 s | ≥ 3× timeout HTTP (20 s) + dự phòng lệch giờ; hết hạn ⇒ `outcome_unknown` (bảo thủ) |
| Timeout HTTP gửi | 20 s | 30 s | Giảm rủi ro: timeout < lease_sending để worker tự huỷ sớm. **Không** chứng minh chưa gửi và không fence zombie tạm dừng (§3.3 N-ZB) |
| Lease sinh (`running`) / heartbeat | 180 s / 60 s, tổng ≤ 10 phút | 20 phút | Một batch LLM; tổng bị chặn để không treo ngân sách CP06 |
| Retry tối đa (giao / sinh hạ tầng) | 5 / 3 | 8 / 5 | Hơn FN12 (4) vì có jitter+DLQ; sinh ít hơn vì tốn token |
| Backoff | `min(cap, base·2^(n-1))`, **full jitter** uniform `[floor, d]`; `base=30s, cap=15min, floor=5s`; tôn trọng `retry-after` (lấy max) | cap 1 h | Jitter tránh đồng loạt thử lại (FN12 không có jitter [V]) |
| Fairness | round-robin theo HUB rồi kênh theo `last_served_at`; **aging**: job chờ > 10 phút được ưu tiên | — | Tránh HUB lớn bỏ đói HUB nhỏ |
| In-flight | per-channel 1; per-HUB 2; per-platform 4 | 4/8/16 | Per-channel 1 giữ thứ tự và tôn trọng giới hạn theo chat |
| Rate (token bucket) | channel: 1 msg/3 s burst 2; bot(credential): 5 msg/s; platform: tổng thấp hơn tổng bot | trần theo chính sách nền tảng **[U]** | **Mọi số rate là giá trị thận trọng, chưa xác minh với tài liệu chính thức** ⇒ cổng kích hoạt §10; thiếu bucket ⇒ từ chối claim (fail-closed) |
| Giới hạn hàng đợi | 200 job pending/kênh, 2 000/HUB | — | Enqueue vượt trần ⇒ `queue_full` (back-pressure, không rớt âm thầm) |
| Retention | terminal 90 ngày, DLQ 180 ngày, attempts theo job | — | Có giới hạn, job dọn bằng RPC lớp S (thiết kế, chưa lịch) |

### 6.2 Thuật toán claim (tóm tắt) [A]
1 tx: `pq_expire_leases` → chọn ứng viên **không khoá** `state='queued' and next_attempt_at<=now()` kèm HUB On, kênh `active/enabled`, `attempt_count<max` → sắp theo `(hub.last_served_at, aging, next_attempt_at, id)` → khoá settings → variants → `pq_rate_buckets` theo thứ tự cố định (N-H1/N-RL, §3.3) → `pq_deliveries ORDER BY id FOR UPDATE SKIP LOCKED` + kiểm lại dưới khoá → áp trần in-flight (đếm `leased+sending`) và trừ token channel/bot/platform **chỉ cho dòng đã khoá** (thiếu token ⇒ dời `next_attempt_at` = thời điểm bucket đủ, **không** tính attempt) → `leased`. Mọi thứ nguyên tử trong 1 tx; hai worker không thể nhận cùng job (AC C-1).

### 6.3 Job sinh nội dung và job giao tách biệt
Hai bảng, hai tập RPC, hai pool in-flight riêng (sinh không làm đói giao và ngược lại), lease/retry/DLQ độc lập; liên kết duy nhất: giao chỉ enqueue khi variant đạt H1. Không bảng/counter chung với ledger token CP06 hay quota CP08 (H3).

### 6.4 DLQ
`dead` sau khi hết `max_attempts` hoặc lỗi `rejected`/`credential_invalid`; ghi `pq_dead_letters` cùng mã lý do. Requeue từ DLQ: manager+, nếu từng ở `sending` bắt buộc đủ N-ZB(c) `E AND (S OR F)` (nếu không ⇒ `needs_manual`).

## 7. Mock benchmark (đặc tả; chạy ở giai đoạn implement, disposable PG + publisher mock trong process) [A]
Không mạng, không model, không publisher thật, không Production. Ghi môi trường (CPU, PG version, số kết nối); **không hứa số**; số chưa đo ghi "chưa đo".
- Kịch bản: 1 / 10 / 90 kênh (250/500 để CP10), 1–8 worker, hàng đợi N job, publisher mock có độ trễ cố định + phân phối lỗi cấu hình (429, 5xx, timeout, crash worker giữa `sending`).
- Chỉ số: job/giây claim→finish (đo), p50/p95/p99 độ trễ claim, chỉ số công bằng (Jain) giữa HUB/kênh, số claim trùng (**phải 0**), số lần gọi mock vượt bucket (**phải 0**), số `outcome_unknown` so với số crash chèn vào (phải bằng), số resend sau `outcome_unknown` (**phải 0**), thời gian phục hồi sau kill worker, kích thước bảng/index.
- Tiêu chí đạt: **các bất biến**, không phải ngưỡng thông lượng. Báo cáo ở `docs/benchmarks/cp07/` khi implement.

## 8. Ma trận nghiệm thu (AC) — mọi test dùng publisher/LLM giả, DB disposable, 0 lời gọi thật

**Dương (P)**
- P-1 Enqueue variant `qc_pass` active ⇒ 1 dòng `held`; gọi lại cùng tham số ⇒ vẫn 1 dòng (idempotent).
- P-2 Hook CP08 giả cho phép ⇒ `queued→leased→sending→sent` với `fence` tăng, 1 attempt, `external_post_id` chỉ khi `sent`.
- P-3 Job sinh và job giao tồn tại/đi độc lập (cùng HUB), pool riêng; giao không bị chặn khi hàng đợi sinh đầy.
- P-4 Retry (mock bật `provider_429_rejects`; mặc định tắt ⇒ 429 là `unknown`, có test riêng): 429 ⇒ `next_attempt_at` thuộc `[floor, min(cap, base·2^(n-1))]` (kiểm phân phối trên ≥1000 mẫu, có jitter, tôn trọng retry-after); hết `max_attempts` ⇒ `dead` + dòng DLQ.
- P-5 Lease `leased` hết ⇒ `queued`, không tăng attempt; worker khác claim được.
- P-6 `late_report` thành công trên `outcome_unknown` ⇒ `reconciled_sent`, 0 cuộc gọi thêm.
- P-7 Fairness: 2 HUB (1 HUB 1000 job, 1 HUB 10 job) ⇒ HUB nhỏ được phục vụ trong ≤ K lượt claim (K ghi theo cấu hình); aging hoạt động.
- P-8 Rate: bucket hết token ⇒ claim dời lịch, không tính attempt, mock đếm 0 lời gọi vượt bucket.

**Âm (N)**
- N-1 Lease `sending` hết ⇒ `outcome_unknown`; **mock đếm 0 lần gửi tiếp**; không có đường tự về `queued` — kể cả sau `lease_sending + http_timeout + 24h` giả lập (đồng hồ DB tua): vẫn `outcome_unknown`/`needs_manual`, 0 requeue.
- N-2 Reconcile "chưa gửi" bị từ chối khi: thiếu E (tra cứu provider), hoặc chỉ có xác nhận manager (không E), hoặc có E nhưng còn sender chưa kết thúc và provider không ép idempotency/fencing (`E AND (S OR F)` sai); chỉ `E∧S` hoặc `E∧F` mới qua (test từng tổ hợp, gồm E không S/F); `member` không reconcile được; `needs_manual` không tự thoát theo thời gian.
- N-3 Variant revision mới sau `sending/sent/outcome_unknown` ⇒ `pq_supersede_revision` từ chối; 0 job thứ hai; unique `(ws,hub,story,channel,epoch)` vi phạm khi chèn tay.
- N-4 Variant không active / outcome ≠ `qc_pass` / `no_valid_image` / revision của story khác / asset story khác / snapshot kênh khác / credential_version cũ ⇒ enqueue từ chối (từng ca một test).
- N-5 Stale `(lease_token, fence)` (worker zombie) ⇒ `stale_lease`, không đổi trạng thái; token đúng nhưng fence cũ ⇒ từ chối.
- N-6 Hook CP08 stub (mặc định) ⇒ `begin_send` từ chối; **không đường gửi nào tồn tại** khi chưa cài CP08.
- N-7 Off (absence/`false`) ⇒ lớp N trả `feature_disabled` kể cả gọi trực tiếp; lớp S vẫn settle; CP06 Off không làm mất job giao đã `qc_pass`.
- N-8 Phân quyền: `anon`/`authenticated` không gọi được RPC worker, không DML bảng `pq_*`; chéo workspace/HUB bị RLS/FK chặn; `viewer` không `select` HUB khác; credential/body không xuất hiện trong job/attempts/DLQ/log (test chuỗi).
- N-9 Lỗi 401 ⇒ `dead(credential_invalid)`, không retry; lỗi 4xx từ chối ⇒ không retry; 1 kênh 5xx/401 không đổi trạng thái kênh khác (chaos, AC10).
- N-10 Queue đầy ⇒ `queue_full`; tham số vượt trần cứng ⇒ từ chối.
- N-17 Classifier + late_report auth: lỗi TLS (kể cả trước khi ghi)/reset/timeout ⇒ `unknown` (không requeue); chỉ connect-fail ⇒ retry, 429 ⇒ retry chỉ khi `provider_429_rejects` bật (mặc định tắt ⇒ `unknown`); `late_report` với fence đoán đúng nhưng sai `lease_token` ⇒ `stale_lease`, không đổi trạng thái/không tạo tombstone.
- N-18 Job sinh: lease `running` hết ⇒ `outcome_unknown`, thoát chỉ qua RPC settle/reconcile CP06 (không gọi lại LLM mù, 0 lời gọi model thêm theo mock); `dead_letters` XOR (delivery|generation) bằng CHECK + FK composite tới bảng tương ứng; thứ tự retention: attempts/DLQ không bị dọn trước delivery tham chiếu (RESTRICT), tombstone giữ lâu hơn tất cả.
- N-12 Zombie: worker bị tạm dừng qua lease hết rồi gửi muộn (mock) ⇒ `late_report` thành công ⇒ `reconciled_sent`, 0 re-send; chuỗi requeue-rồi-late-success: job đã `queued/leased` được chuyển `reconciled_sent`, worker mới nhận `stale_lease`, mock đếm đúng 1 lần gửi nếu worker mới chưa phát; thất bại muộn không mở đường requeue.
- N-13 Ranh giới identity/grant: principal worker giao không gọi được RPC sinh và ngược lại; worker tin (`can_run_news`) không gọi được `pq_*`; không principal nào gọi được cả hai; `select lease_token/fence/worker_id` bởi `authenticated` bị từ chối (column grant); `pq_leases`, `pq_delivery_workers`, `pq_dedup_tombstones` không grant; không service-role trong thân RPC.
- N-14 Khoá ngoại: xoá/đổi `cv_variant_revisions` còn attempt/delivery tham chiếu ⇒ bị `RESTRICT`; `pq_delivery_attempts`/`pq_dead_letters` không chèn được với `(workspace_id, hub_id)` lệch delivery; supersede giữ revision cũ trên attempt cũ.
- N-15 Dedup qua retention: dọn terminal rồi `pq_enqueue_delivery` cùng khoá logic ⇒ `already_sent` (tombstone), 0 job mới; repost (epoch mới) mới tạo được; không RPC nào (kể cả Owner/requeue/dọn) xoá tombstone để gửi lại cùng epoch; audit epoch cũ còn nguyên.
- N-16 Cancel vs begin_send (đủ hai thứ tự): đúng một thắng; `cancel` thắng ⇒ 0 cuộc gọi; `begin_send` thắng ⇒ `cancel` trả `too_late`.
- N-11 Boundary tĩnh: `pq_*`/worker CP07 không import `src/lib/variants/**` ngoài RPC đã đặc tả; FN12 (`worker.ts`, `delivery-worker.ts`, `dispatch.ts`, `auto-delivery.ts`) không bị sửa và không tham chiếu `pq_*`; không import SDK model/search/publisher mới; `package.json` không đổi.

**Đồng thời (C)** (DB disposable, N phiên song song, lặp ≥ 200 vòng/ca)
- C-1 2..16 worker claim cùng tập job ⇒ 0 claim trùng; tổng claimed ≤ số job; không deadlock.
- C-2 `begin_send` vs `set_pq_hub_enabled(false)` ⇒ hoặc commit trước (cuộc gọi tiếp tục, settle bình thường) hoặc `feature_disabled`; không trạng thái nửa vời.
- C-3 `pq_supersede_revision` vs `begin_send`: đúng một thắng; không gửi bản cũ sau supersede.
- C-4 Enqueue song song cùng variant / cùng khoá logic ⇒ đúng 1 dòng.
- C-5 `pq_expire_leases` vs `finish` ngay mép lease: kết quả xác định (finish thắng ⇒ sent; expire thắng ⇒ `outcome_unknown` rồi `late_report`), không mất/ghi đè.
- C-6 Token bucket dưới tải song song ⇒ không vượt capacity (đếm bằng mock).
- C-3b `activate_variant_revision` (CP06) đua với `begin_send`/`claim`: không gửi revision cũ; lệch ⇒ `held(h1_stale)`.
- C-8 Thứ tự khoá: `set_pq_hub_enabled`, claim (đường `SKIP LOCKED` ở bước deliveries cuối), begin_send, supersede, cancel chạy đồng thời ≥ 200 vòng ⇒ 0 deadlock (thứ tự N-H1; kiểm không RPC khoá bucket sau khi đã khoá delivery).
- C-10 Dọn retention (ghi tombstone + xoá) đua `pq_enqueue_delivery` cùng khoá logic ⇒ luôn đúng 1 trong {`already_sent`, dòng cũ}; không bao giờ tạo dòng `held` mới cho khoá đã gửi.
- C-9 Trần in-flight (per-channel 1/HUB 2/platform 4) dưới 16 worker ⇒ không bao giờ vượt (đo bằng mock + truy vấn).
- C-7 Kill worker (pg_terminate_backend) ở mỗi bước (`leased`, sau `begin_send`, trước `finish`) ⇒ trạng thái nhất quán, `outcome_unknown` đúng ca.

**Rollback (R)**
- R-1 `_down.sql` CP07 xoá sạch `pq_*`, hook, trigger, policy, grant; CP04/05/06 + FN12 `tests/db` vẫn xanh; reapply xanh.
- R-2 Thứ tự: CP07 phải down **trước** CP06 (FK restrict tới `cv_variant_revisions`); thử down CP06 khi còn `pq_deliveries` ⇒ bị chặn (test).
- R-3 Rollback mất dữ liệu job/attempts/DLQ: chỉ cho DB disposable hoặc sau xuất backup do Owner duyệt; tài liệu hoá (như CP06 §5.8).
- R-4 FN12 hành vi legacy không đổi: toàn bộ `worker-*.test.ts`, `tests/db/9x` xanh trước/sau; `claim_social_deliveries`/`finish_social_delivery` chữ ký/hành vi nguyên vẹn.

Mỗi AC phải có test tự động nêu tên trong `CP07_ACCEPTANCE.md` khi implement; số liệu CI thật, không suy đoán.

## 9. Tương thích FN12 legacy và rollback
- `publish_deliveries`, `claim_social_deliveries`, `finish_social_delivery`, `guard_delivery_claim` **không đổi**; CP07 không ghi vào chúng. Hai hệ thống chạy song song, mặc định CP07 Off, không entrypoint ⇒ hành vi 1 kênh hiện hữu nguyên vẹn.
- Khác biệt ngữ nghĩa cần nêu rõ cho CP08: FN12 biến `sending` hết hạn thành `failed/delivery_unconfirmed` (kết thúc, không retry), CP07 thành `outcome_unknown` (chờ đối soát). Cầu nối FN12→CP07 (route/cutover/idempotency tương đương) là việc của CP08 với Owner GO riêng.
- Rollback: migration CP07 có `_down.sql` + test (R-1…R-4); không đụng object CP04/05/06 ngoài FK `restrict` tới `cv_variant_revisions`/`cv_variants`/snapshot/derivative; không trigger lên bảng CP06.

## 10. Cổng kích hoạt chưa giải quyết (#118 — chỉ ghi nhận, không triển khai)
Từ `CP06_ACCEPTANCE.md`: **D-8** (budget + selection_cap), **D-13** (engine runtime identity), chính sách reuse-rights theo nguồn, Humanizer token bound (chưa kiểm), đánh giá người (≥20 mẫu), TLS peer test, PG test cho partial call-cap. CP06 **giữ Off**.
Bổ sung do CP07 (cũng là cổng, **[U]**): giới hạn rate chính thức từng nền tảng; khả năng tra cứu/idempotency để đối soát tự động; hosting/runtime thật của worker (cron/Vercel có giới hạn thời gian — chưa đo); provisioning thật principal worker giao/sinh + đường đọc credential riêng của worker giao (D-3 đã chốt thiết kế, chưa cấp phát); số đo benchmark trên hạ tầng thật (CP10); CP08 hook thật. Không cổng nào được coi là đã đạt.

## 11. Sổ đăng ký quyết định & rủi ro

| ID | Quyết định / rủi ro | Lựa chọn | Phương án loại | Ghi chú |
|---|---|---|---|---|
| D-1 | Queue CP07 = bảng `pq_*` mới | song song FN12 | mở rộng `publish_deliveries` | tránh phá `unique(request_id)`/FK FN12; additive |
| D-2 | Khoá dedup không chứa revision | `(ws,hub,story,channel,epoch)` | khoá theo variant_revision | revision mới không tạo lần gửi 2 (AC10) |
| D-3 | Định danh worker giao | `can_run_delivery_worker` + registry private riêng + principal auth riêng (khác worker tin và worker sinh); least-privilege; không service-role; không provision credential thật | mở rộng `can_run_news` / dùng chung user | **ĐÓNG — Owner duyệt (PR #120)** |
| D-4 | `leased` vs `sending` tách bằng commit riêng | có | một trạng thái `claimed` | lease hết có nghĩa an toàn/không an toàn rõ ràng |
| D-5 | Hết lease `sending` | `outcome_unknown`, giữ; requeue chỉ theo N-ZB(c) | `failed` (FN12) / retry theo timeout | thời gian cục bộ không chứng minh chưa gửi, không fence zombie |
| D-6 | Reconcile mặc định thủ công | có | tự động | tra cứu nền tảng [U] |
| D-7 | Approval/quota/stop/send authorization | CP08 qua hook, stub DENY | CP07 tự quyết | CP07 không gửi được tới CP08 |
| D-8' | CP07 Off riêng, độc lập CP06 | có | dùng chung `cp06_hub_settings` | CP06 Off không kẹt job `qc_pass` |
| D-9 | Retry full jitter | có | không jitter (FN12) | tránh thundering herd |
| D-10 | Fairness HUB→kênh + aging | có | FIFO | chống bỏ đói |
| D-11 | Không dependency/service/UI mới | — | queue ngoài (Redis/SQS) | tối giản; có thể xét ở CP10 nếu đo cần |
| R-1 | Mặc định rate/lease sai thực tế | trần cứng + cấu hình hạ + [U] | — | xác minh trước kích hoạt |
| R-2 | TOCTOU Off vs cuộc gọi đã rời | chấp nhận + đối soát | — | không hứa 0 tuyệt đối |
| R-3 | Worker crash hàng loạt ⇒ nhiều `outcome_unknown` | needs_manual có hạn + metric | — | tải vận hành thủ công |
| R-4 | Rollback phá dữ liệu | thứ tự down + backup | — | R-2/R-3 AC |
| R-5 | Postgres làm queue có giới hạn thông lượng | benchmark đo, không claim | — | CP10 quyết định mở rộng |
| R-6 | Hook CP08 bị bỏ sót khi merge | stub DENY + N-6 | — | fail-closed |
| R-7 | Số liệu benchmark bị hiểu thành cam kết | ghi "chưa đo", chỉ bất biến | — | §7 |

## 12. Đề xuất chia nhỏ implement (khi Owner GO riêng)
(1) schema + RLS + Off + hook stub + `_down` + test DB; (2) claim/lease/fence/expire/finish + concurrency tests; (3) rate bucket + retry/jitter + DLQ + reconcile RPC; (4) mock publisher + benchmark + `CP07_ACCEPTANCE.md`. Mỗi bước vẫn không entrypoint/worker/cron.

## 13. Xác minh tài liệu này
PR chỉ đổi `docs/**`. Kiểm tra: `git diff --name-only` ⊂ `docs/**`; liên kết/đường dẫn nhắc tới tồn tại; không có chuỗi bí mật; `npm run lint` không bị ảnh hưởng (markdown không nằm trong ESLint). Không có test runtime (không code đổi).
