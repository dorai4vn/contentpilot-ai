# Multi-channel đa nền tảng per HUB — khảo sát và thiết kế (Issue #203, rev. 4)
**Trạng thái: DESIGN ONLY.** Không migration, không code, không test, không workflow, không activation, không live send, không API trả phí. Mọi kết quả kiểm thử là **kế hoạch, UNRUN**. Locks không đổi: CP06/CP07 OFF, CP08 live send DENY, FQ-7 (#182) là pre-live blocker, live = NO-GO (`docs/agents/HANDOFF.md:16`). CP10 Stage D (PR #201) HOLD.
Base: `main` `616fdde`. Quy ước: `M/` = `supabase/migrations/`, `T/` = `tests/db/`, `S/` = `src/lib/`. Số dòng đọc trực tiếp trên base này; mục chưa đọc/chưa chạy ghi **UNVERIFIED**.

**Yêu cầu Owner (2026-12-26, thay thế bản Telegram-only):** một HUB bóng đá đăng đồng thời lên **nhiều kênh Telegram + Discord + Facebook**, kể cả trên đường worker Football News. Bản trước khuyến nghị giữ worker legacy một kênh và giữ CHECK Telegram-only: **đã bỏ**. Các cổng an toàn giữ nguyên (§3).

**Quyết định Owner đã chốt (2026-12-26), áp dụng ở rev. 4 — xem §8:** D1 quota **theo từng kênh** (cơ chế CP08 sẵn có, rev. 4); D2 trần kênh bật/HUB mọi nền tảng là **giá trị cấu hình, mặc định 50** (giá trị hiện tại, không phải giới hạn vĩnh viễn; tăng không cần đổi code, §3.5); D3 kênh lỗi tự khóa + báo Owner, kênh khác vẫn gửi; D4 Discord đã có Send Messages, Facebook chưa có developer account nên chỉ là điều kiện live (không cắt phạm vi thiết kế/code).

## 0. Tóm tắt
- Hạn chế gồm **hai lớp**: (1) khóa Telegram-only ở 10 điểm trong DB và ~6 điểm trong TS/UI (§2); (2) khóa **một-đích-mỗi-project** trên đường worker legacy: `sports_automation_modes` PK `(workspace, project)` chỉ có MỘT `destination_id` (`M/20261128090000_sports_automation_modes.sql:35-47`), claim chỉ nhận đích trùng đích của mode (`M/20261128220000_rss_image_evidence_binding.sql:150-151`), route chỉ trả MỘT credential (`M/20261209120000_cp04_1_worker_route_credential.sql:93-107`). Chỉ gỡ Telegram-only là **chưa đủ** để worker gửi nhiều kênh.
- Adapter đã đa nền tảng: `S/publishing/adapters/social.ts:82-126`; đường duyệt tay `sendApproved` đã chọn adapter theo `delivery.kind` và token theo `destination_id` (`S/sports-news/delivery-worker.ts:74,102`), nên phần gửi gần như sẵn sàng; phần chặn là route/mode/claim/credential.
- **Thiết kế: Option B-mở-rộng "route = cổng + primary; fan-out = tập kênh `enabled` của HUB".** Giữ route 1 dòng/project (cổng + kênh primary, kênh primary có thể là bất kỳ nền tảng). Tập fan-out = các kênh `enabled` của HUB được Owner bật. Không bảng mới cho tập kênh; thêm 1 RPC bật/tắt kênh, 1 RPC tạo destination cho kênh, 1 RPC đọc credential nhiều kênh, và thay các điều kiện "đúng một đích" bằng helper "đích thuộc fan-out của project". Option A (bảng con có version/audit) và C (bỏ cổng `enabled`) loại; lý do §1.2.
- Rev. 4: quota theo từng kênh, không chia quota HUB (§4.5); RPC đóng băng để P1 và P3 làm song song (§3.6). Rev. 3: trần kênh bật/HUB là giá trị cấu hình, mặc định 50, Owner-only, có audit, có cận trên cứng (§3.5), kênh lỗi tự khóa + thông báo Owner (§4.3), **bỏ** điều kiện "chỉ bật kênh khi mode Off" của rev. 2 (bật giữa ngày được, cửa sổ kênh mới không bao giờ dài hơn cửa sổ primary, §3.4).
- Phương án phải chia **4 PR** (§6) vì sửa ≥10 hàm đã nghiệm thu CP04.1/legacy.

## 1. Hiện trạng và phương án
### 1.1 Hiện trạng (đã xác minh)
| # | Hành vi | Nguồn |
|---|---|---|
| C1 | Route 1 dòng/`(workspace, project)`; `route='dynamic'` ⇔ có `channel_id` + `destination_id` | `M/20261209090000_cp04_1_roles_and_delivery_route.sql:121-135` |
| C2 | Một HUB = một project (UNIQUE) — nguồn gốc `M/20261206090000_hub_registry.sql` **UNVERIFIED** (chỉ đọc qua `docs/architecture/CP10_DESIGN.md:40`) | — |
| C3 | Destination được tạo cho kênh **chỉ** trong `set_sports_delivery_route`, hard-code `kind='telegram'`; kênh Discord/Facebook không có đường tạo destination | `roles_and_delivery_route.sql:211-216` (`:214`); destination 1-1 kênh `:108-109` |
| C4 | `enabled`: CHECK Telegram-only + guard chỉ cho kênh của route; đổi route tắt kênh cũ | `M/20261209120000…worker_route_credential.sql:13,15-28,31-43` |
| C5 | Worker legacy đọc đúng 1 credential, 1 binding, 1 token | `S/sports-news/route-resolution.ts:24-49`; `resolveDeliveryTokens` `delivery-worker.ts:127-143` |
| C6 | Duyệt tay đã đa đích: `claim_social_deliveries(p_destinations uuid[])`, nhưng chỉ nhận đích = đích của mode, **`limit 6` cho cả lô** | `M/20261128220000…binding.sql:110-166` (`:150-151`, `:153`) |
| C7 | `record_sports_news` đã tạo request cho mọi destination ≠ internal, active, **tối đa 12** | `M/20261126133056_sports_news_automation.sql:76,93-98` |
| C8 | Auto-publish: cửa sổ theo `(workspace, project, destination)`; worker chỉ lấy **một** `autoTarget` | `delivery-worker.ts:190-195`; `worker.ts:121-126,413`; `S/sports-news/auto-delivery.ts:45-77` |
| C9 | 429 legacy: retry mũ 5 phút×2^(n-1) tới 4 lần; CP07: 429 = `unknown` trừ khi cờ `provider_429_rejects_<platform>` | `M/20261126133056…:164-165`; `M/20261213100000_cp07_queue_rpcs.sql:297-321` |
| C10 | Adapter chỉ trả `rate_limited` (không có `Retry-After`), 401/403 → `unauthorized` | `social.ts:115-116` |
| C11 | Quota CP08 theo kênh (`participates`, `daily_quota`), cap hiệu lực = min(kênh, FN12), cap HUB/platform; stop theo kênh/nhóm/HUB | `M/20261217090000_cp08_phase1_schema.sql:123-144,60-80`; `M/20261219090000_cp08_phase3_stop_config_quota.sql:209-228` |
| C12 | CP08 không so kênh route với kênh delivery | `M/20261220090000_cp08_phase4_send_authorization.sql:79-82`; `T/99zf…:182-183` |
| C13 | CP07 có inflight theo kênh 4 / HUB 8 / platform 16 và hàng fair-state | `M/20261213090000_cp07_queue_schema.sql:40`; `M/20261213130000_cp07_channel_fair_state.sql:37` |
| C14 | Health chỉ đọc (GET), theo nền tảng; Telegram kiểm quyền đăng, Discord/Facebook không chứng minh được quyền đăng | `S/channels/health.ts:87-129` |
| C15 | Chặn đổi route dynamic→legacy khi có bằng chứng CP08 | `M/20261217090000…phase1_schema.sql:410-429` |

Phạm vi CP07: **UNVERIFIED** CP07 hiện có entrypoint worker thật hay không (`HANDOFF.md:40` ghi "No entrypoint"; chưa kiểm sau CP08 Phase 6). Thiết kế này nhắm đường **worker Football News legacy** theo yêu cầu Owner; đường CP07/CP08 hưởng lợi từ cùng cờ `enabled` (§3).

### 1.2 Phương án
- **A — bảng con `route_channels(route, channel_id)`**: thêm bảng+RLS+trigger+version; trùng vai trò `participates` của CP08 (hai nguồn sự thật); down phức tạp. Loại.
- **B-mở-rộng (chọn)**: `enabled` theo kênh do Owner bật qua RPC; fan-out = kênh `enabled` thuộc HUB của project có route dynamic; mode row giữ `destination_id` = primary. Thay đổi nhỏ nhất, tái dùng quota/stop/mode CP08, không đụng cổng CP08.
- **C — bỏ cổng `enabled`, chỉ dùng `participates`**: làm yếu bất biến "bật là quyết định Owner". Loại.
- Hiệu lực một kênh gửi được = `enabled AND credential active AND destination active AND participates AND quota>0 AND không bị stop AND health không bị circuit-breaker` (§4).

## 2. Danh sách đầy đủ các check Telegram-only và thay thế
Chỉ liệt kê **định nghĩa hiệu lực** (bản mới nhất của mỗi hàm). Bản cũ đã bị `create or replace` thay thế được liệt kê ở cuối (không sửa — forward-only).

### 2.1 DB (hiệu lực)
| # | Vị trí | Check hiện tại | Thay thế |
|---|---|---|---|
| T1 | `M/20261209120000…worker_route_credential.sql:13` | CHECK `social_channels_enabled_telegram_only` | `drop constraint`; không thay CHECK (guard T2 là nơi quyết định) |
| T2 | `…worker_route_credential.sql:19` `guard_channel_enabled` | `platform <> 'telegram'` | bỏ điều kiện nền tảng; giữ `status='active'`, `credential_status='active'`; đổi "kênh của route" (`:20-21`) thành "HUB của kênh thuộc project có route dynamic" |
| T3 | `…worker_route_credential.sql:68,70` `route_send_state` | `d.kind <> 'telegram'`, `c.platform <> 'telegram'` | `d.kind = c.platform` và đích thuộc fan-out (helper §3.2); bỏ `m.destination_id = p_destination_id` (`:67`) |
| T4 | `…worker_route_credential.sql:106` `read_route_channel_credential` | `c.platform = 'telegram'` | bỏ điều kiện; **giữ** hàm (trả primary); thêm RPC mới `read_fanout_channel_credentials` (§3.3) |
| T5 | `M/20261209090000…roles_and_delivery_route.sql:207` `set_sports_delivery_route` | `v_ch.platform <> 'telegram'` | bỏ; cho primary là mọi nền tảng |
| T6 | `roles_and_delivery_route.sql:214` | `insert … 'telegram'` | `v_ch.platform` (dùng chung hàm `ensure_channel_destination`) |
| T7 | `M/20261209150000_cp04_1_dynamic_activation.sql:21-22` `guard_mode_route` | `d.kind <> 'telegram'`, `c.platform <> 'telegram'` | `d.kind = c.platform` |
| T8 | `M/20261220090000…phase4_send_authorization.sql:201-202` `set_sports_automation_mode` | `d.kind='telegram'` → "Active Telegram destination required" | bỏ điều kiện kind (destination phải `active`, thuộc project/HUB); thông điệp trung tính; thêm tạo/đóng cửa sổ cho mọi đích fan-out trong cùng giao dịch (§3.4) |
| T9 | `M/20261128090000_sports_automation_modes.sql:160-161` `set_sports_auto_publish_control` | `d.kind='telegram'` | như T8 |
| T10 | `…sports_automation_modes.sql:222` `get_sports_auto_publish_window` | `d.kind = 'telegram'` | `d.kind <> 'internal'` + đích thuộc fan-out |
| T11 | `M/20261129140000_auto_scan_cap_persistent_only.sql:47` `claim_sports_auto_publish` | `dest.kind='telegram'` | `dest.kind <> 'internal'` + đích thuộc fan-out; trả thêm `kind` cho worker |

Cùng các điểm **không phải Telegram-only nhưng là khóa một-đích** (bắt buộc đổi, nếu không worker vẫn một kênh):
| # | Vị trí | Khóa | Thay thế |
|---|---|---|---|
| S1 | `sports_automation_modes.sql:35-47` PK project, 1 `destination_id` | giữ làm **primary**; không đổi schema |
| S2 | `M/20261128220000…binding.sql:150-151` (`claim_social_deliveries`) | `m.destination_id = q.destination_id` | `destination_in_fanout(ws, project, q.destination_id)` + mode ∈ (semi, auto) |
| S3 | `…binding.sql:153` | `limit 6` toàn lô | claim công bằng theo đích (mẫu `M/20261213130000_cp07_channel_fair_state.sql`), tối đa K/đích; tổng giới hạn cấu hình được |
| S4 | `M/20261126133056…:76` | `cardinality(p_destinations) > 12` | trần = cấu hình `fanout_channels_per_hub`, mặc định 50 (D2, §3.5; thay số 12) qua `contentpilot_private.fanout_cap(ws)` (đọc cấu hình, không phải hằng); đồng bộ với `record_sports_news_assessment` (`M/20261126190356_sports_news_scoring_rubric.sql:9-19` gọi lại hàm này) |
| S5 | `M/20261209210000_cp04_1_claim_route_serialization.sql:24,44` | khóa/serialization theo `m.destination_id` | mở rộng cùng helper S2; **UNVERIFIED** chưa đọc toàn thân |
| S6 | `M/20261209090000…:162-175` `destination_has_outstanding` | route-switch chỉ kiểm đích primary | kiểm mọi đích fan-out |
| S7 | CP08 `phase4:74-82`, `phase5:43-49`, `read_effective_state:44` | `route.destination = mode.destination` | **giữ** (đây là primary); kênh phụ không so (C12) |

Bản cũ đã bị thay thế (không đụng): `M/20261126205310:61,100`, `20261126210830:35`, `20261127070529:42-43,97`, `20261127120000:291`, `20261128090000:109-110,267`, `20261128120000:45-46,169`, `20261128150000:90-91,230`, `20261128210000:166`, `20261128090000_…:222`(đã tính T10). **UNVERIFIED**: chưa chạy `pg_get_functiondef` trên DB thật để xác nhận mỗi hàm chỉ còn bản mới nhất.
Không phải Telegram-only (đã đa nền tảng, giữ): `social_channels.sql:24,41,63,151-153,206`; `phase4:118` (giới hạn ký tự theo nền tảng); CP06 spec_key; CP09 analytics.

### 2.2 TS / UI
| # | Vị trí | Hiện tại | Thay thế |
|---|---|---|---|
| W1 | `S/sports-news/delivery-worker.ts:136-139` | `.eq("kind","telegram")` (đích legacy ENV) | **giữ** cho nhánh legacy ENV (không có route); nhánh dynamic không dùng |
| W2 | `route-resolution.ts:9,51-54` `telegramTargetId` | một đích | `resolveFanout()` trả `Map<destinationId, {binding, token, kind}>`; `telegramTargetId` chỉ còn cho legacy |
| W3 | `auto-delivery.ts:55,64` | `kind:"telegram"`, `getPublisher("telegram")` | dùng `kind` của đích (từ binding/lease) |
| W4 | `S/sports-news/temporary-auto-publish.ts:34` | `candidate.kind === "telegram"` | `kind ∈ {telegram, discord, facebook}` |
| W5 | `worker.ts:117-126,413`; `delivery-worker.ts:189-195` | một `autoTarget` | vòng lặp (draft × đích fan-out) §4.2 |
| W6 | `S/sports-news/control-target.ts:13-34` | một đích ENV / route | trả danh sách đích fan-out; **UNVERIFIED** nơi gọi |
| U1 | `src/app/w/[workspaceId]/automation/page.tsx:30` | `.eq("platform","telegram")` chọn kênh | bỏ lọc; thêm UI bật/tắt từng kênh (Owner), cảnh báo nền tảng |
| U2 | `S/channel-automation/queries.ts:17` | kiểu 3 nền tảng | không đổi |
| R1 | `review-notices.ts`, `telegram-setup.ts` | bot Telegram nội bộ cho thông báo review | **giữ** (kênh vận hành nội bộ, không phải đích đăng); **UNVERIFIED** chưa đọc đầy đủ |

## 3. Thiết kế dữ liệu và bảo đảm an toàn
### 3.1 Bất biến giữ nguyên và nơi áp dụng sau thay đổi
| Bảo đảm | Hiện tại | Sau thay đổi |
|---|---|---|
| Chỉ Owner bật | `set_sports_delivery_route` Owner-only `roles_and_delivery_route.sql:188`; `enabled` không API-writable `T/99f_cp04_1_worker_route.sql:158` | RPC `set_route_channel_enabled` Owner-only, SECURITY DEFINER; guard T2 là lớp hai |
| Credential active | guard `:19`; `route_send_state :75-78`; `phase4:108` | không đổi, kiểm lại **mỗi lần gửi** theo từng kênh |
| HUB active, dynamic route | `roles_and_delivery_route.sql:208`; guard `:20-21` | RPC + guard kiểm project có route dynamic |
| Stop/kill switch | `cp08_authorize` bước 2 `phase4:58-71`; mode Off `:73-78` | không đổi; tắt `enabled` luôn được |
| Quota theo kênh | `cp08_quota_reserve` `phase3:214-228` | không đổi; mỗi kênh một bộ đếm |
| Pre-call check | `revalidate_route_send` `…worker_route_credential.sql:84`; `phase5:48-49,73-75` | gọi **theo từng kênh** (map binding, §4.1) |
| Không cross-tenant | điều kiện `workspace_id` mọi truy vấn | RPC mới tra `(workspace_id, hub_id, id)`; test âm |
| Không fallback legacy | `route_send_state :54-59` | không đổi; không bao giờ rơi về token ENV/review-bot khi dynamic |
| Tên "Telegram-only" | CHECK + guard | **bỏ có chủ đích** theo yêu cầu Owner; thay bằng kiểm theo nền tảng ở §4 |

### 3.2 Helper và RPC mới (một PR DB)
- `contentpilot_private.destination_in_fanout(ws, project, destination)`: đúng nếu đích = `m.destination_id` **hoặc** đích có `channel_id` → kênh `enabled`, `status='active'`, `credential_status='active'`, HUB của project, đích `active`. Dùng ở T3, T8–T11, S2, S5, S6.
- `public.ensure_channel_destination(ws, channel)` (Owner): tạo/kích hoạt destination `kind = channel.platform` (thay `roles_and_delivery_route.sql:211-216`); destination bất biến theo kênh (`:108-118`).
- `public.set_route_channel_enabled(ws, channel, enabled)`: Owner-only, `search_path=''`. Bật cần: kênh `active`, credential `active`, HUB `active`, project có route dynamic, và HUB chưa đủ `fanout_cap(ws)` kênh bật (mặc định 50, §3.5); **không yêu cầu mode Off**; trong cùng giao dịch, dưới advisory lock `automation:`+ws+project (mẫu `phase4:189`), tạo cửa sổ cho kênh mới (§3.4). Tắt luôn được. Không đụng quota (§4.5). Audit qua `contentpilot_private.audit_hub(ws, hub, action, target, detail)` (`M/20261207090000_hub_access_control.sql`, bảng `hub_audit_events` `:39`; mẫu gọi `M/20261209090000…roles_and_delivery_route.sql:74,88`), action `channel_enabled` / `channel_disabled`. **Bật lại kênh bị tự khóa chỉ Owner** (Owner-only `roles_and_delivery_route.sql:188`) và chỉ khi `health_status <> 'failing'` (§4.3). Revoke public/anon/service_role.
- `sync_route_channel_enabled`: chọn route ⇒ bật kênh được chọn nhưng **không** tắt kênh cũ; route → legacy ⇒ tắt mọi kênh HUB.

### 3.3 `read_fanout_channel_credentials(ws, project, after_id, limit)` — phân trang, không giả định ≤50
Trả ciphertext + `credential_version`, `hub_id`, `channel_id`, `destination_id`, `target_ref`, `platform`, `route_version` cho kênh fan-out theo **keyset `id`**: `where id > after_id order by id limit least(p_limit, page_max)`; `page_max` là hằng kích thước trang (đề xuất 100, không phải trần kênh). Worker lặp tới khi trang trả ít hơn `limit`; không có số kênh nhúng cứng ở bất kỳ đâu. Mỗi trang là một index range scan trên `social_channels (workspace_id, hub_id, id) where enabled` (index một phần; hiện hữu **UNVERIFIED** — chưa đọc phần index của `social_channels.sql`, thêm ở P1 nếu thiếu). Chỉ cho `can_run_news` (như `read_route_channel_credential`). Giải mã ở app như hiện tại (`route-resolution.ts:35-37`; AAD workspace/hub/channel/version), mỗi kênh một lần, **theo từng trang**: không giữ N token cùng lúc, chỉ token của batch đang gửi. Số kênh đọc mỗi lượt ≤ `fanout_cap(ws)` vì tập `enabled` đã bị chặn lúc bật (§3.5).

### 3.4 Cửa sổ auto-publish theo đích
Giữ bảng `sports_auto_publish_windows` theo `(workspace, project, destination)`. `set_sports_automation_mode` (T8) tạo/đóng cửa sổ cho **mọi** đích fan-out trong cùng giao dịch dưới advisory lock có sẵn (`phase4:189`). Rev. 3: bật/tắt kênh giữa ngày cũng chạy trong lock này: kênh mới nhận cửa sổ `starts_at = now()`, `ends_at` **bằng** của cửa sổ primary (không bao giờ dài hơn; giữ Auto Publish có thời hạn); tắt kênh đóng cửa sổ của đích đó. `max_per_day` mỗi cửa sổ = `daily_quota` của kênh (§4.5) (hiện `phase4:208,221` đặt = `p_daily_quota`). **UNVERIFIED**: ngữ nghĩa `'infinity'` ở `phase4:221` và opt-in auto persistent — đọc trước khi viết migration. Cập nhật cửa sổ khi bật/tắt/chia lại là một câu lệnh theo tập (không vòng lặp từng kênh) để đúng với mọi N (§3.5).

### 3.5 Trần kênh bật/HUB = giá trị cấu hình (D2, Owner làm rõ 2026-12-26)
Owner: 50 là giá trị hiện tại, không phải giới hạn vĩnh viễn. Bản rev. 3 đầu đặt `fanout_cap()` là hằng IMMUTABLE đổi bằng migration — **đã bỏ**.
- **Cơ chế tái dùng, không bảng mới:** `contentpilot_private.pq_config(workspace_id, key, value, set_by, set_at)` (`M/20261213090000_cp07_queue_schema.sql:44-51`) + trigger `pq_config_guard` (`:52-63`: từ chối key lạ và giá trị ngoài [min, cap], errcode `CP706`) + cap cứng ở `pq_config_cap(key)` (`:34-43`). Thêm key `fanout_channels_per_hub` (min 1). `cp08_hub_settings` (`M/20261217090000_cp08_phase1_schema.sql:34-42`) loại: chỉ là công tắc `send_enabled` theo HUB, thêm cột số sẽ trộn hai mục đích. Hệ quả: giá trị theo **workspace** (mọi HUB trong workspace chung cap); cap riêng từng HUB **không** thiết kế (làm khi Owner cần).
- **`contentpilot_private.fanout_cap(ws)`** (STABLE, không IMMUTABLE) = `coalesce(<value của (ws,'fanout_channels_per_hub')>, 50)`; **50 chỉ là mặc định khi chưa có dòng cấu hình**, cùng mẫu `least(coalesce(config, default), cap)` ở `M/20261213100000_cp07_queue_rpcs.sql:18-19`. Không có literal 50 trong SQL/TS ở nơi dùng; mọi nơi gọi hàm này hoặc nhận kết quả từ RPC.
- **Cận trên cứng, kiểm khi ghi:** thêm nhánh `when 'fanout_channels_per_hub' then 1000` vào `pq_config_cap` (một lần, trong migration P1; 1000 = trần tổng kênh đăng ký/HUB hiện có của sản phẩm — dòng nguồn **UNVERIFIED**). `pq_config_guard` làm giá trị > 1000 bị từ chối kể cả ghi trực tiếp. **Nâng 50 → 200 → 1000 chỉ là ghi cấu hình: không migration, không đổi code.** Vượt 1000 mới cần migration + mục "việc thật" bên dưới.
- **Ghi cấu hình Owner-only, có audit:** `pq_config` hiện **không có API ghi** (chỉ test/bench ghi trực tiếp, vd `tests/db/concurrency/cp07_queue.sh:594`; không thấy RPC ghi trong `supabase/migrations`). P1 thêm RPC hẹp `public.set_fanout_cap(ws, value)`: SECURITY DEFINER, `search_path=''`, Owner-only (như `roles_and_delivery_route.sql:188`), upsert `pq_config` (`set_by = auth.uid()`), audit `fanout_cap_changed` giá trị cũ→mới (`audit_hub`, §3.2), revoke public/anon/service_role. **Hạ cap xuống dưới số kênh đang bật:** không tự tắt kênh nào; chỉ chặn bật thêm tới khi số bật < cap; UI cảnh báo "đang vượt cap"; fan-out vẫn đọc đủ tập đang bật (không cắt im lặng giữa lượt).
- **Chặn khi bật:** `set_route_channel_enabled` đếm kênh `enabled` của HUB dưới advisory lock `(ws, hub)` (lấy sau lock project, cùng thứ tự `phase4:189`); `count >= fanout_cap(ws)` ⇒ `fanout_cap_reached` (mã cố định). Lớp hai: trigger `guard_channel_enabled` (T2) đếm lại khi `enabled false→true`.
- **Chặn khi fan-out:** `record_sports_news` từ chối `cardinality(p_destinations) > fanout_cap(ws)` (thay số 12, `…automation.sql:76`); worker gọi theo **batch** (§4.2), không đẩy N đích một lần. Mỗi batch phải tạo đúng request `(post, đích)` không trùng — **UNVERIFIED** (đọc thân `record_sports_news` trước P2). `destination_in_fanout` chỉ tính kênh bật. CP07/CP08 hưởng cùng cap vì cùng cờ `enabled` (C12; test N-5 `99zf` cho thấy kênh tắt bị `deny:channel_ineligible`).
- **Không phần nào giả định ≤50:** (1) credential RPC keyset (§3.3); (2) fan-out batch + đồng thời có giới hạn (§4.2); (3) chia quota đúng mọi N, ghi theo tập (§4.5); (4) UI phân trang keyset, không render N hàng (P4; mẫu `CP08_APPROVAL_PAGE_SIZE`, `PROFILE_PAGE_SIZE` trong `src/lib/**`); (5) index cho N lớn: `social_channels (workspace_id, hub_id, id) where enabled`, `cp08_channel_automation (workspace_id, hub_id)` (cập nhật hàng loạt), cửa sổ auto đã theo `(workspace, project, destination)`, chống trùng `(post, destination)` có sẵn (`20261129140000…:64`) — tồn tại hiện hữu **UNVERIFIED**, kiểm khi viết P1/P2; đếm cap là `count(*)` trên index một phần.
- **Việc thật, không chỉ cấu hình, ở N rất lớn (500/1000):** (a) **thông lượng/rate-limit nền tảng**: giới hạn bot Telegram, bucket Discord, giới hạn app/page Facebook (UNVERIFIED, §4.4) quyết định thời gian lượt; worker legacy chưa có bucket/pacing theo nền tảng (CP07 có `pq_rate_buckets`, `inflight_platform`), có thể cần nhiều lượt/worker song song hoặc chuyển sang đường queue CP07; (b) **thời gian chạy cron**: route `src/app/api/cron/sports-news/` có `maxDuration` (giá trị UNVERIFIED) ⇒ cần cursor `after_id` giữ giữa các lần cron — §4.2 chỉ chuẩn bị cursor trong một lượt; (c) **quota nhỏ so với N**: Q ≤ 120 (`sports_automation_modes.sql:40`), N=500 ⇒ ≥380 kênh có 0/ngày — Owner phải quyết nâng cận Q hay mô hình khác; (d) **giải mã mỗi lượt** N=1000 cần đo (UNMEASURED); không cache token (rủi ro bảo mật); (e) **UI/Notice** cần gộp "N kênh bị khóa" + tìm kiếm/lọc; (f) **tự khóa hàng loạt** do lỗi cấu hình chung cần ngưỡng dừng + báo (mở rộng R9) — chưa thiết kế; (g) **CP10** chi phí tuyến tính theo N (§6).


### 3.6 Hợp đồng RPC đóng băng (cho P1 ∥ P3)
P1 phải tạo đúng các chữ ký sau; P3 viết code TS theo chúng (mock trong unit test) trước khi P1 merge. Đổi chữ ký sau khi đóng băng = cập nhật mục này trước, rồi cả hai PR.
| RPC | Tham số | Trả về | Quyền | PR |
|---|---|---|---|---|
| `public.set_route_channel_enabled` | `p_workspace_id uuid, p_channel_id uuid, p_enabled boolean` | `jsonb {ok, code?}`; code ∈ `fanout_cap_reached`, `channel_ineligible`, `route_not_dynamic`, `channel_failing` | Owner | P1 |
| `public.set_fanout_cap` | `p_workspace_id uuid, p_cap integer` | `jsonb {ok, old, new}`; ngoài [1, 1000] ⇒ `CP706` | Owner | P1 |
| ~~`public.ensure_channel_destination`~~ | — | — | — | **Bỏ (P2a, ponytail ultra):** `set_route_channel_enabled` tự tạo/kích hoạt destination `kind = platform` khi bật kênh; không cần RPC riêng |
| `public.read_fanout_channel_credentials` | `p_workspace_id uuid, p_project_id uuid, p_after_id uuid default null, p_limit integer default 100` | `table (route_version integer, channel_id uuid, hub_id uuid, destination_id uuid, platform text, target_ref text, credential_version integer, key_id text, ciphertext text)` theo `channel_id` tăng dần — cùng cột với `read_route_channel_credential` (`M/20261209120000_cp04_1_worker_route_credential.sql:93-95`) thêm `platform` | `can_run_news` | P2 |
| `public.report_channel_failure` | `p_workspace_id uuid, p_channel_id uuid, p_class text, p_code text` | `jsonb {ok, disabled boolean, strikes integer}`; `p_class` ∈ `E1`…`E6` (§4.3) | chủ thể worker | P2 |

Thực thi P2a (2026-12-26): E3 khóa khi **5 strike trong 1 giờ** (strike cũ hơn 1 giờ tự về 1) thay cho "5 strike liên tiếp, reset khi gửi thành công" — hợp đồng không có tín hiệu thành công; `p_code` chỉ để log phía worker, DB dùng mã cố định theo lớp.
Kiểu cột đã đối chiếu với `read_route_channel_credential` (đã đọc). P3 chỉ phụ thuộc hai RPC của P2 nên **viết** song song với P1/P2 trên mock, **merge** sau P2.

## 4. Xử lý theo nền tảng
### 4.1 Credential
| Nền tảng | Định dạng / gửi | Nguồn |
|---|---|---|
| Telegram | bot token `^\d+:[\w-]+$` trong URL `bot<token>` | `social.ts:22,36`; `health.ts:88` |
| Discord | header `Authorization: Bot <token>` | `social.ts:52` |
| Facebook | Page token `Bearer`; Graph version env `FACEBOOK_GRAPH_VERSION` mặc định `v25.0` | `social.ts:58-65` |
Mỗi kênh ciphertext riêng, AAD `(workspace, hub, channel, version)`. **Cách ly lỗi theo kênh**: giải mã thất bại một kênh ⇒ bỏ kênh đó trong lượt này, ghi mã cố định `credential_undecryptable`, **không** ném lỗi cả lượt (khác `route-resolution.ts:41` hiện ném) và không bao giờ fallback. Primary lỗi ⇒ kênh primary bị bỏ/tự khóa, các kênh khác vẫn chạy (D3 đã chốt). `credential_undecryptable` thường do khóa mã hóa/cấu hình chung (không phải lỗi riêng kênh) nên **không** tự khóa: bỏ kênh trong lượt đó và hiện một thông báo cấp HUB (§4.3); nếu cả lượt đều lỗi này thì run `failed`, không gửi.
Binding một kênh → `Map<destinationId, binding>`; `sendApproved` và `sendTemporarySportsPost` gọi `revalidateRouteSend` với binding **của đích đó** (sửa `delivery-worker.ts:82,85`, `route-resolution.ts:64` hiện chỉ so một đích).

### 4.2 Fan-out trong worker (một item → mọi kênh bật)
1. `resolveDeliveryRoute` (primary, giữ) + `read_fanout_channel_credentials` **phân trang** (`after_id`/`limit`, §3.3) ⇒ worker xử lý **từng trang = một batch** (`batch_size` cấu hình, mặc định ≤ `page_max`); mỗi batch có `Map<destinationId, {kind, binding, token}>` riêng, token bị bỏ sau batch. Không giữ N token cùng lúc.
2. Với mỗi batch truyền `p_destinations = [...batch.keys()]` vào `record_sports_news` (đã fan-out request mỗi đích `…automation.sql:93-98`; kiểm `≤ fanout_cap(ws)`, §3.5).
3. **Duyệt tay/semi**: `claim_social_deliveries` (S2/S3) → `sendApproved` đã đa nền tảng; map binding theo đích.
4. **Auto**: với mỗi draft đủ điều kiện, với mỗi đích trong fan-out có cửa sổ hiệu lực: `claim_sports_auto_publish(ws, project, destination, post)` → `sendTemporarySportsPost` với `kind` của đích. Mỗi `(draft, đích)` là một lease/`idempotencyKey` riêng (`auto-delivery.ts:68` `rss-auto:${lease.id}`) ⇒ không trùng gửi. Đã có chống trùng theo `(post, destination)` trong claim (`M/20261129140000…:64`).
5. **Batch + đồng thời có giới hạn (bounded concurrency):** trong một batch gửi song song tối đa `worker_concurrency` (≤16, cap `pq_config_cap` `:37`) tác vụ; batch kế tiếp chỉ bắt đầu khi batch trước xong (bộ nhớ và số kết nối không tăng theo N). Theo nền tảng tối đa 16, theo kênh 4 (cùng số CP07 `…queue_schema.sql:40`, **cấu hình riêng cho worker legacy**, UNVERIFIED chưa có). Thất bại/429 một kênh không chặn kênh khác (`Promise.allSettled` như `delivery-worker.ts:70`).
6. Báo cáo: tổng + theo nền tảng (`obs.counters` hiện chỉ cộng gộp — **UNVERIFIED** schema số liệu theo nền tảng; thêm nếu chưa có). Run `partial` nếu có kênh lỗi.
7. Nội dung: `render` theo nền tảng (`social.ts:89-98`, giới hạn ký tự `:103`); ảnh dùng cùng bytes đã đối chiếu (`requireRssImage`); Telegram caption 1024 khi có ảnh.

### 4.3 Health, lỗi kênh và tự khóa (D3)
Giữ `checkChannelHealth` read-only (`health.ts`); ghi kết quả qua `record_channel_health` (`M/20261207100000_social_channels.sql:319`, yêu cầu quyền `manager`, cột `health_status/health_code/last_health_at` `:50-55`). Quyền đăng Discord/Facebook **không kiểm chứng được read-only** (`health.ts:119,129`) ⇒ chỉ lần gửi thật mới biết; thuộc điều kiện live (D4, FQ-7), không thuộc thiết kế này.

**Lớp lỗi (phân loại ở worker từ kết quả adapter, `social.ts:115-116`; mã chi tiết từng nền tảng UNVERIFIED — chưa tra tài liệu chính thức):**
| Lớp | Ví dụ | Hành động |
|---|---|---|
| E1 credential | adapter `unauthorized` (401/403) | **tự khóa ngay** kênh, mã `channel_unauthorized` |
| E2 đích vĩnh viễn | kênh/chat không còn, bot bị kick/mất quyền (Telegram 403/400 chat not found, Discord Missing Access/Permissions, Facebook token/permission hết hiệu lực — mã cụ thể UNVERIFIED) | **tự khóa ngay**, mã `channel_target_gone` |
| E3 429 lặp | `rate_limited` | đếm strike; **tự khóa khi 5 strike liên tiếp** không có lần gửi thành công xen giữa, mã `channel_rate_limited` |
| E4 tạm thời | 5xx, timeout, mạng, 429 dưới ngưỡng | không khóa; retry theo đường hiện có (§4.4) |
| E5 theo bài | nội dung bị từ chối (400 do payload), quá ký tự | `failed` bài đó, **không** khóa kênh |
| E6 hệ thống | `credential_undecryptable` | bỏ kênh lượt này, notice cấp HUB, không khóa (§4.1) |
Ngưỡng 5 strike là giá trị khởi điểm do thiết kế đề xuất (hằng số trong RPC, đổi bằng migration); mỗi 429 chỉ tính 1 strike **sau khi** đã tôn trọng `Retry-After` (§4.4), nên 5 strike luôn trải qua nhiều chu kỳ backoff; strike về 0 khi có một lần gửi thành công. Đường legacy đã dừng retry sau 4 lần (`…automation.sql:164-165`) nên 5 strike cần ≥2 delivery khác nhau (một bài kẹt không khóa kênh) — điều kiện này đặt trong RPC.

**Cơ chế:** RPC mới hẹp `public.report_channel_failure(ws, channel, class, code)` (SECURITY DEFINER, `search_path=''`, revoke public/anon/service_role, quyền gọi = chủ thể chạy worker; **UNVERIFIED** chủ thể nào, đối chiếu `can_run_news` ở `…worker_route_credential.sql`). Chỉ **làm an toàn hơn**, không bao giờ bật: trong một giao dịch dưới lock project/HUB: (1) cập nhật strike (bảng riêng tư mới `contentpilot_private.channel_error_strikes(workspace_id, channel_id, strikes, last_at)`, RLS bật, không grant); (2) khi đạt điều kiện khóa: `enabled=false` (trigger T2 cho phép tắt), `health_status='failing'`, `health_code=<mã cố định>`; (3) đóng cửa sổ auto của đích đó (§3.4); (4) chia lại quota cho kênh còn lại (§4.5); (5) `audit_hub(…, 'channel_auto_disabled', channel, <mã>)` — chỉ mã cố định, **không** ghi nội dung lỗi, token hay phản hồi nhà cung cấp. Các kênh khác tiếp tục gửi; nếu kênh primary bị khóa thì `route_send_state` (T3) dựa trên `destination_in_fanout`, không còn đòi đích primary, nên không dừng cả HUB. Nếu N về 0: không gửi gì, mode **không** bị đổi tự động, hiện thông báo "HUB không còn kênh bật".

**Thông báo Owner (không có bảng notification trong repo — đã tìm trong `supabase/migrations`, không thấy):**
1. Trong ứng dụng, tái dùng `Notice` (`src/app/w/_components/ui.tsx:221`, tone `error`/`warning`) như `hubs/[hubId]/page.tsx:37` và `channel-automation/page.tsx:90-102`: trang HUB, `channel-automation` và `automation` hiển thị mỗi kênh `enabled=false AND health_status='failing'` kèm nền tảng, tên kênh, mã → câu tiếng Việt cố định, liên kết tới trang kênh. Dữ liệu từ `social_channels.health_*` qua `src/lib/channels/queries.ts` (đã dùng `health_status`). Thông báo tồn tại tới khi Owner sửa và bật lại (trạng thái suy ra từ dữ liệu, không cần bảng mới).
2. Ngoài ứng dụng (tùy chọn, chỉ khi đã cấu hình): bot nội bộ `sendReviewNotices` (`src/lib/sports-news/review-notices.ts:19,57`, Telegram, env `SPORTS_NEWS_REVIEW_*`). Hàm hiện gắn với bài chờ duyệt (`claim_sports_news_review_notices`/`finish_sports_news_review_notice` theo `post_id`, `:64-75`) nên **không dùng lại nguyên trạng**; chỉ dùng lại cấu hình + cách gửi, thêm loại thông báo kênh-lỗi chống trùng theo audit id. **UNVERIFIED**: chưa đọc hết hàm claim phía DB. Không bắt buộc cho P-các-mốc đầu; in-app là bắt buộc.
**Bật lại chỉ Owner:** sửa credential (RPC đặt lại `health_status='unknown'`, `social_channels.sql:288,300`) hoặc kiểm tra health thành công, rồi gọi `set_route_channel_enabled` (Owner-only, kiểm `health_status <> 'failing'`, §3.2). Strike về 0 khi bật lại. Manager/Admin không bật lại được. Mọi bật/tắt có audit.

### 4.4 Rate-limit / 429
- Hiện: adapter chỉ trả `rate_limited` (`social.ts:115`); legacy retry mũ 5'×2^(n-1) tối đa 4 lần (`finish_social_delivery`, `…automation.sql:164-165`); CP07 coi 429 là `unknown` trừ cờ per-platform (`pq_finish_delivery:318-321`) — hai chính sách khác nhau; giữ nguyên từng đường.
- Mới (chỉ phần adapter/worker): đọc `Retry-After` an toàn: Telegram `parameters.retry_after` trong body, Discord header `Retry-After`/`retry_after` + `X-RateLimit-*`, Facebook không có header chuẩn (mã lỗi 4/17/32/613 qua body — **UNVERIFIED**, chưa tra tài liệu chính thức vì không dùng mạng/trả phí trong phiên này). Cap `Retry-After` ≤ 86400s (khớp `pq_finish_delivery:305`). Backoff **theo kênh** (bucket riêng từng kênh), không dùng chung theo HUB.
- 429 không làm hỏng kênh khác; tối đa 4 lần/đích (legacy) như hiện tại; quá ngưỡng ⇒ 5 strike liên tiếp thì tự khóa kênh + báo Owner (§4.3, lớp E3).
- Giới hạn cứng nền tảng (Telegram ~30 tin/giây toàn bot, ~20/phút/nhóm; Discord bucket theo route; Facebook theo app/page): **UNVERIFIED**, số liệu cần đối chiếu tài liệu chính thức trước khi đặt `inflight_platform`.

### 4.5 Quota — theo từng kênh, dùng nguyên cơ chế CP08 (D1, rev. 4)
Owner đổi D1 (2026-12-26): **quota tính theo từng kênh**, không chia quota HUB. Thiết kế chia đều của rev. 3 (`cp08_resplit_hub_quota`, chia lại giữa ngày, UI chỉ-đọc) **đã bỏ**.
- **Nguồn duy nhất:** `cp08_channel_automation.daily_quota` (0–120, `M/20261217090000_cp08_phase1_schema.sql:136`), Owner đặt từng kênh qua UI/RPC CP08 sẵn có. Không cột/bảng/hàm quota mới.
- **`cp08_quota_reserve` không đổi** (`M/20261219090000_cp08_phase3_stop_config_quota.sql:214`): mỗi lần gửi trừ đồng thời 4 phạm vi — kênh = min(quota kênh, FN12); HUB/nền tảng = min(`cp08_quota_caps`, FN12) (row bắt buộc, vắng = deny); project-day = FN12 (`:209-211`). Kênh không `participates` hoặc quota 0 ⇒ `quota_exhausted` (fail-closed).
- **Hệ quả cần biết (hiện hữu, không do thay đổi này):** tổng gửi của một HUB/ngày bị chặn bởi FN12 = `sports_automation_modes.daily_quota` (1–120, `M/20261128090000_sports_automation_modes.sql:40`) cộng cap HUB/nền tảng. 50 kênh × 20 bài vẫn chỉ gửi tối đa FN12 bài/HUB/ngày. Nâng trần 120 là thay đổi riêng (ngoài P1–P4), cần Owner quyết khi cần scale lượng bài.
- **Đường worker legacy:** cửa sổ auto từng đích (§3.4) lấy `max_per_day` = `daily_quota` của kênh tương ứng (đọc, không sao chép), tổng vẫn bị FN12 project-day chặn (`cp08_fn12_used` tính cả legacy claims, `phase3:205`).
- **HUB đa nền tảng:** fixture/vận hành phải có đủ row `cp08_quota_caps` cho telegram/discord/facebook (vắng = deny).

## 5. Kế hoạch test (UNRUN)
**Assertion phải đổi/giữ:** `T/99f:44-48` (non-Telegram không bật được) → **lật**: Discord/Facebook bật được khi đủ điều kiện, bị từ chối khi thiếu (status/credential/HUB/route); `T/99f:70` → chọn route chỉ bật kênh chọn; `T/99f:149` → route→legacy tắt mọi kênh HUB; `T/99zf:185-188` (H1 N-5 kênh tắt ⇒ `deny:channel_ineligible`) → **giữ** + thêm cặp dương cho kênh phụ bật (cùng G7d `:182-183`); `T/lib/cp10_chain.sql:15` → bật N kênh bằng RPC mới; `T/99e:159,164-165`, `T/99zi:131`, các file có 'telegram' (80, 99k/n/g/j/m/t, 99zd/e/j/k, 99zb) → **UNVERIFIED** chỉ cần chạy lại, chưa xác định file nào phải sửa.
**Test mới — DB (mixed-platform HUB gồm 2 Telegram + 2 Discord + 2 Facebook):**
1. Bật từng nền tảng: Owner OK; manager/viewer/anon/ngoài workspace ⇒ `42501`; kênh archived/credential `revoked|none`/HUB archived/project legacy/kênh workspace khác ⇒ từ chối; bật giữa ngày khi mode semi/auto **được** (rev. 3) và cửa sổ kênh mới không dài hơn cửa sổ primary; tắt luôn được.
1a. **Trần cấu hình (D2):** mặc định (không có dòng `pq_config`) = 50: bật kênh thứ 50 OK (hỗn hợp 3 nền tảng), thứ 51 ⇒ `fanout_cap_reached`; hai phiên song song cùng bật kênh 50/51 ⇒ đúng một thành công; ghi trực tiếp `enabled=true` vượt cap ⇒ trigger từ chối; `record_sports_news` với cap+1 đích ⇒ từ chối. **Cấu hình:** Owner `set_fanout_cap(ws, 120)` ⇒ bật tới 120 được, 121 ⇒ `fanout_cap_reached`, **không migration**; Manager/Admin/anon ⇒ `42501`; giá trị 0, âm, > 1000 ⇒ `CP706`; mỗi lần đổi có audit `fanout_cap_changed` (cũ→mới); hạ cap dưới số đang bật ⇒ không tắt kênh nào, bật thêm bị chặn, fan-out vẫn đọc đủ; cap theo workspace (workspace khác không bị ảnh hưởng). **Phân trang:** `read_fanout_channel_credentials` với N=120, `limit` nhỏ ⇒ các trang `after_id` nối nhau đủ 120, không trùng, không sót, trang cuối ngắn; `limit` > `page_max` bị cắt; kênh tắt/khác HUB/khác workspace không xuất hiện; `EXPLAIN` dùng index một phần (không seq scan HUB).
1b. **Quota theo kênh (D1, rev. 4):** hai kênh khác nền tảng cùng HUB có quota riêng (A=3, B=5) ⇒ A hết sau 3, B vẫn gửi tới 5; tổng HUB/ngày ≤ FN12 kể cả khi tổng quota kênh > FN12; thiếu row `cp08_quota_caps` của nền tảng ⇒ deny; bật/tắt kênh không đổi `daily_quota` hay bộ đếm `cp08_quota_*` của kênh khác. Test `cp08_quota_reserve` hiện có chạy lại không sửa.
1c. **Tự khóa (D3):** `report_channel_failure` từ chủ thể không phải worker/manager/anon ⇒ `42501`; E1/E2 ⇒ khóa ngay, `enabled=false`, `health_status='failing'`, mã cố định, audit `channel_auto_disabled` không chứa nội dung lỗi/token; E3 dưới 5 strike hoặc chỉ 1 delivery ⇒ không khóa, 5 strike ≥2 delivery ⇒ khóa, một lần thành công xen giữa ⇒ strike về 0; E4/E5/E6 ⇒ không khóa; RPC **không bao giờ** bật kênh; kênh khác (khác nền tảng) vẫn gửi trong cùng lượt; kênh primary bị khóa ⇒ kênh phụ vẫn gửi; N về 0 ⇒ không gửi, mode không đổi; bật lại: Manager/Admin ⇒ `42501`, Owner khi `health_status='failing'` ⇒ từ chối, sau đổi credential/health OK ⇒ bật được, strike = 0.
2. `UPDATE social_channels.enabled` trực tiếp bởi authenticated vẫn bị từ chối (guard).
3. `route_send_state`/`revalidate_route_send` đúng cho đích Discord/Facebook; sai `kind` ≠ `platform` ⇒ từ chối; kênh tắt giữa chừng ⇒ deny.
4. `claim_social_deliveries`: lô 6 đích × 3 nền tảng không bị một đích chiếm hết (fair); đích ngoài fan-out không được claim.
5. `claim_sports_auto_publish`: cửa sổ theo đích; quota/slot tách theo đích; draft gửi được cho cả 3 nền tảng, mỗi `(post,đích)` đúng một lease; không gửi lặp.
6. `record_sports_news`: `p_destinations` > `fanout_cap(ws)` ⇒ từ chối; ≤ cap ⇒ N request (cả với cap đã nâng; gọi theo batch không tạo request trùng) (thay test cap 12 hiện có — **UNVERIFIED** file test nào đang khẳng định 12).
7. Stop kênh A / platform / HUB ⇒ chỉ A / cả platform / cả HUB dừng; quota A/B độc lập; route→legacy khi có bằng chứng bị chặn (C15) và khi hợp lệ tắt tất cả.
8. Regression CP04/05/06/07/08 + rollback `up→down→up` (catalog/ACL fingerprint bằng nhau); không anon/service_role EXECUTE.
**Test mới — worker TS (fixture/mocks, không mạng):** fan-out 3 nền tảng đúng adapter/URL/header (`social.ts`); 429 một kênh (Telegram body `retry_after`, Discord header) không chặn kênh khác và đặt backoff riêng; phân loại lớp lỗi E1–E6 từ kết quả adapter (bảng §4.3); `401/403` ⇒ gọi `report_channel_failure` đúng lớp, kênh khác vẫn gửi; 5 strike 429 ⇒ khóa; UI hiển thị `Notice` cho kênh `failing` + ẩn khi Owner bật lại (`page.test.tsx` mẫu); quota: worker không tự tính quota, chỉ đọc kết quả `cp08_quota_reserve`; giải mã lỗi một kênh ⇒ kênh đó bỏ, kênh khác chạy, **không** fallback ENV; binding sai `target_ref` ⇒ `route_target_mismatch` theo kênh; giới hạn đồng thời; **fan-out theo batch với N > `page_max` (vd 250 kênh mock): đủ trang, mỗi kênh đúng một lần, số tác vụ chạy cùng lúc ≤ `worker_concurrency`, token chỉ tồn tại trong batch, một batch lỗi không chặn batch sau**; UI danh sách kênh phân trang (cursor) không render quá `page size`; idempotency khi chạy lại; `route-resolution.test.ts` và `worker-*dynamic*.test.ts` cần cập nhật (hợp đồng đổi từ 1 → N).
**Không chạy trong phiên này:** `npm run check`, `test:db` (docs-only); bot PR bị hạn chế chạy lệnh ⇒ dựa CI độc lập của PR tương ứng.

## 6. Kế hoạch migration và ETA
**Nguyên tắc:** chỉ forward migration mới (không sửa file đã áp dụng); mỗi PR có down + đăng ký ownership trong `tests/db/rollback/cp04_rollback.sh` (bài học CP09, `HANDOFF.md:34`). Hành vi đơn-kênh Telegram hiện tại phải **không đổi** sau mỗi PR (test hồi quy).
| PR | Nội dung | Rollback |
|---|---|---|
| P1 — DB nền | drop T1; thay T2 (+ đếm trần `fanout_cap(ws)`); key `fanout_channels_per_hub` trong `pq_config_cap` (cận 1000) + `fanout_cap(ws)` + RPC `set_fanout_cap` (Owner-only, audit); index một phần kênh bật; `ensure_channel_destination` + T5/T6; `set_route_channel_enabled` (Owner-only, audit, trần cấu hình, cửa sổ kênh mới); `sync_route_channel_enabled`; `destination_in_fanout`; T3/T4/T7; test 1, 1a, 1b | tắt mọi kênh ≠ primary, xóa dòng `pq_config` `fanout_channels_per_hub`, bỏ nhánh cap trong `pq_config_cap`, khôi phục thân hàm cũ, drop RPC/hàm; đưa lại CHECK Telegram-only (cần mọi kênh `enabled` đều là Telegram trước khi áp) |
| P2 — DB đường worker legacy + lỗi kênh | T8–T11, S2–S6 (cap 12→`fanout_cap(ws)`), `read_fanout_channel_credentials` (keyset `after_id`/`limit`), cửa sổ theo đích, `report_channel_failure` + bảng `channel_error_strikes`; test 1c, 3–8 | khôi phục các hàm cũ; xóa cửa sổ phụ; drop RPC + bảng strike |
| P3 — TS worker + adapter | W2–W6, binding map, fan-out theo batch + đồng thời có giới hạn §4.2, `Retry-After`, phân loại E1–E6 + gọi `report_channel_failure`, đồng thời, số liệu theo nền tảng; `src/types/database.ts` | revert PR; DB tương thích ngược |
| P4 — UI + CP10 | U1 (bật/tắt từng kênh, **danh sách kênh phân trang keyset**, form Owner đổi cap + cảnh báo "vượt cap", `Notice` kênh bị tự khóa §4.3), tùy chọn thông báo bot nội bộ, fixture CP10 + baseline fingerprint (`node tests/cp10/preflight.mjs --write-baseline`, `CP10_DESIGN.md:220`); thay R500-HOT bằng R50-HOT (dưới) | revert |
**Tác động CP10 (D2, cap cấu hình).** `CP10_DESIGN.md:38,192` (R500 = 16 HUB×30 + 1×20, mỗi HUB ≤30 kênh) vẫn **hợp lệ** ở cap mặc định 50. `CP10_DESIGN.md:193` **R500-HOT (1 HUB × 500 kênh) không hợp lệ ở cap mặc định 50** (`:43`, `:234` ~35 phút hết hiệu lực) nhưng **chạy được nếu nâng cap**: ladder đặt `fanout_channels_per_hub` lên 500 **chỉ trong DB dùng-một-lần của job CP10** (ghi trực tiếp `pq_config` trong fixture như `cp07_queue.sh:594`, hoặc `set_fanout_cap`; không đụng DB thật, không migration, không đổi mặc định 50 của sản phẩm). Vì vậy R500-HOT được **đưa lại như rung tùy chọn** (R500-HOT-OPT), không bắt buộc. Bậc mặc định:
- **R50-HOT** — 1 HUB × 50 kênh bật (17 Telegram + 17 Discord + 16 Facebook, MOCK, không mạng) × 5 bài (250 delivery), FN12 = 120, cap HUB/platform ≥120. Quota theo kênh: mỗi kênh `daily_quota` = 3 ⇒ tổng quota kênh 150 > FN12 ⇒ **sent = 120 đúng** (FN12 chặn), sent+held+refused = 250, MOCK = sent = ledger = attempts; mỗi kênh sent ≤ 3; sent > 120 = FAIL. Ước tính ~12–15 phút job (**UNMEASURED**, nhỏ hơn R500-HOT vì 50 kênh thay vì 500).
- **R51-REJECT** (âm, nhẹ): ở cap mặc định 50, kênh thứ 51 bật ⇒ `fanout_cap_reached`, không dòng nào đổi.
- **R-HOT-ABOVE50 (tùy chọn, Owner GO riêng, MOCK, không mạng, DB dùng-một-lần):** nâng cap lên 120 (hoặc 500 cho R500-HOT-OPT), 1 HUB × cap kênh bật hỗn hợp 3 nền tảng, phân trang credential + batch fan-out (N > `page_max`), quota kênh theo §4.5; kiểm sent ≤ FN12, sent+held+refused đúng, mỗi kênh một lần mỗi bài, bộ nhớ/đồng thời ≤ giới hạn; phát hiện giả định ≤50 còn sót. Thời gian **UNMEASURED** (tuyến tính theo N; R500-HOT-OPT có thể lâu hơn ~35 phút ước tính cũ ở `CP10_DESIGN.md:234`, chưa đo) — không bắt buộc cho P4 xanh.
- Bật/tắt kênh giữa chừng trong R50-HOT-LITE (N=10): quota kênh khác không đổi, tổng ≤ FN12.
Fixture cần đủ 3 row `cp08_quota_caps` (telegram/discord/facebook) cho HUB hỗn hợp. Sửa `CP10_DESIGN.md` thuộc P4, **không** nằm trong PR docs này.
Thứ tự **merge** bắt buộc P1→P2→P3→P4 (viết code được chồng lấn theo §3.6); mỗi PR chờ CI xanh + Owner duyệt riêng; không activation, không live send; FQ-7 (#182) vẫn chặn live.
**Backfill:** không cần (mỗi route hiện có đúng 1 kênh `enabled`, `M/20261209120000:37-39`). Preflight (UNRUN): không có kênh `enabled` ngoài kênh của route.
**ETA rev. 4 (UNMEASURED).** Ước lượng theo ngày làm việc của rev. 3 (~28–33) quá thận trọng so với nhịp thật của repo: CP08 (7 phase, migration+RLS+UI) đi từ design `#140` (2026-12-17) tới acceptance `#180` (2026-12-22) ≈ 6 ngày lịch. Rev. 4 bớt việc: quota theo kênh dùng nguyên CP08 (bỏ hàm chia, chia lại giữa ngày, UI chỉ-đọc, test 1b cũ). Cách chạy (Owner duyệt 2026-12-26): P1 (DB nền) và phần adapter/phân loại lỗi của P3 làm **song song** trên hợp đồng RPC đóng băng §3.6; QA + Security gộp một lượt mỗi PR; IC độc lập một lần ở cuối. ⇒ **~5–7 ngày lịch**, phụ thuộc thời gian CI full gate (UNVERIFIED), phiên cloud chạy nối tiếp và tốc độ Owner duyệt. Việc ở N≥500 và chờ Facebook App Review (D4) không nằm trong ETA.
**Quota/CI:** số phút CI Full gate **UNVERIFIED**; ladder CP10 ước ~150 runner-phút (`CP10_DESIGN.md:234`) chỉ chạy sau Owner GO riêng; không có số liệu quota Claude đã đo.

## 7. Rủi ro
R1 hai cờ `enabled`/`participates` gây hiểu nhầm — ghi hiệu lực §1.2 và hiển thị ở `cp08_read_effective_state` (`M/20261222090000_cp08_read_effective_state.sql:83`). R2 sửa ≥10 hàm đã nghiệm thu — hồi quy bắt buộc, chia PR. R3 khối lượng gửi N× — cap cấu hình (mặc định 50) + quota từng kênh + FN12 (tổng HUB ≤ FN12) + giới hạn đồng thời. R4 Discord/Facebook không chứng minh quyền đăng read-only; Facebook cần Page token có `pages_manage_posts` và App Review (**UNVERIFIED**, ngoài repo). R5 chính sách 429/Retry-After theo nền tảng chưa tra tài liệu chính thức (UNVERIFIED). R6 bật/tắt/tự khóa kênh giữa ngày đổi tập đích — xử lý trong một giao dịch dưới advisory lock (§3.4); không đụng quota. R9 tự khóa nhầm kênh do phân loại lỗi sai (đặc biệt mã lỗi từng nền tảng UNVERIFIED) — chỉ E1/E2/E3 khóa, E4–E6 không; Owner bật lại được. R10 tổng HUB/ngày bị FN12 (≤120) chặn dù có nhiều kênh — hiện hữu; nâng là thay đổi riêng khi Owner cần. R7 route→legacy bị chặn vĩnh viễn sau bằng chứng CP08 (`phase1:422-425`) — sẵn có. R8 FQ-7 (#182) vẫn pre-live blocker.

## 8. Quyết định Owner đã chốt (2026-12-26)
Không còn quyết định mở. Cách thiết kế thực hiện từng quyết định:
- **D1 — Quota (đã chốt, đổi 2026-12-26 rev. 4):** quota **theo từng kênh** bằng `cp08_channel_automation.daily_quota` sẵn có, tổng HUB/ngày vẫn bị FN12 + cap HUB/nền tảng chặn → §4.5 và test 1b. Bỏ thiết kế chia đều của rev. 3.
- **D2 — Trần (đã chốt, làm rõ 2026-12-26):** mặc định **50 kênh bật/HUB, mọi nền tảng**, là **giá trị cấu hình** (`pq_config` key `fanout_channels_per_hub`, Owner-only qua `set_fanout_cap`, có audit, cận trên cứng 1000 kiểm khi ghi), không phải hằng; nâng cap không cần đổi code/migration → §3.5 (chặn khi bật và khi fan-out; phân trang credential, fan-out batch, quota mọi N, UI phân trang, index; việc thật ở N=500/1000 nêu rõ); CP10: R50-HOT mặc định, R500-HOT/hot-HUB > 50 là rung tùy chọn bằng nâng cap trong DB dùng-một-lần → §6.
- **D3 — Lỗi kênh (đã chốt):** tự khóa + báo Owner, kênh khác vẫn gửi, bật lại chỉ Owner → §4.3 (lớp lỗi E1–E6, ngưỡng 429 = 5 strike, `Notice` trong ứng dụng, audit `channel_auto_disabled`).
- **D4 — Ngoài repo (đã chốt):** Discord bot có Send Messages (Owner xác nhận). Facebook chưa có developer account, xử lý sau: thiết kế và code **vẫn bao phủ đầy đủ Facebook** (adapter `social.ts:58-65`, mock test); kênh Facebook **không được bật để gửi live** cho tới khi Owner xác nhận App Review (`pages_manage_posts`, loại token Page). Đây là điều kiện live, không cắt phạm vi, không đổi lock hiện tại (live = NO-GO).
Mặc định thiết kế (đổi được khi Owner muốn): Option B-mở-rộng; bật/tắt kênh giữa ngày được, tắt luôn được; bật kênh phụ **không** bump `route.version`; primary có thể là mọi nền tảng. **Cơ chế chặn Facebook live (P4):** UI cảnh báo và RPC bật kênh Facebook cần cờ xác nhận App Review do Owner đặt — **UNVERIFIED** lưu ở đâu (cột/cấu hình HUB); hiện thiết kế chỉ nêu yêu cầu, chốt khi viết P4.
