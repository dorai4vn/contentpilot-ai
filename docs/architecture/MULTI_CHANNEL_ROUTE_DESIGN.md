# Multi-channel đa nền tảng per HUB — khảo sát và thiết kế (Issue #203, rev. 3)
**Trạng thái: DESIGN ONLY.** Không migration, không code, không test, không workflow, không activation, không live send, không API trả phí. Mọi kết quả kiểm thử là **kế hoạch, UNRUN**. Locks không đổi: CP06/CP07 OFF, CP08 live send DENY, FQ-7 (#182) là pre-live blocker, live = NO-GO (`docs/agents/HANDOFF.md:16`). CP10 Stage D (PR #201) HOLD.
Base: `main` `616fdde`. Quy ước: `M/` = `supabase/migrations/`, `T/` = `tests/db/`, `S/` = `src/lib/`. Số dòng đọc trực tiếp trên base này; mục chưa đọc/chưa chạy ghi **UNVERIFIED**.

**Yêu cầu Owner (2026-12-26, thay thế bản Telegram-only):** một HUB bóng đá đăng đồng thời lên **nhiều kênh Telegram + Discord + Facebook**, kể cả trên đường worker Football News. Bản trước khuyến nghị giữ worker legacy một kênh và giữ CHECK Telegram-only: **đã bỏ**. Các cổng an toàn giữ nguyên (§3).

**Quyết định Owner đã chốt (2026-12-26), áp dụng ở rev. 3 — xem §8:** D1 quota 1 HUB chia đều cho các kênh đang bật; D2 trần 50 kênh/HUB mọi nền tảng; D3 kênh lỗi tự khóa + báo Owner, kênh khác vẫn gửi; D4 Discord đã có Send Messages, Facebook chưa có developer account nên chỉ là điều kiện live (không cắt phạm vi thiết kế/code).

## 0. Tóm tắt
- Hạn chế gồm **hai lớp**: (1) khóa Telegram-only ở 10 điểm trong DB và ~6 điểm trong TS/UI (§2); (2) khóa **một-đích-mỗi-project** trên đường worker legacy: `sports_automation_modes` PK `(workspace, project)` chỉ có MỘT `destination_id` (`M/20261128090000_sports_automation_modes.sql:35-47`), claim chỉ nhận đích trùng đích của mode (`M/20261128220000_rss_image_evidence_binding.sql:150-151`), route chỉ trả MỘT credential (`M/20261209120000_cp04_1_worker_route_credential.sql:93-107`). Chỉ gỡ Telegram-only là **chưa đủ** để worker gửi nhiều kênh.
- Adapter đã đa nền tảng: `S/publishing/adapters/social.ts:82-126`; đường duyệt tay `sendApproved` đã chọn adapter theo `delivery.kind` và token theo `destination_id` (`S/sports-news/delivery-worker.ts:74,102`), nên phần gửi gần như sẵn sàng; phần chặn là route/mode/claim/credential.
- **Thiết kế: Option B-mở-rộng "route = cổng + primary; fan-out = tập kênh `enabled` của HUB".** Giữ route 1 dòng/project (cổng + kênh primary, kênh primary có thể là bất kỳ nền tảng). Tập fan-out = các kênh `enabled` của HUB được Owner bật. Không bảng mới cho tập kênh; thêm 1 RPC bật/tắt kênh, 1 RPC tạo destination cho kênh, 1 RPC đọc credential nhiều kênh, và thay các điều kiện "đúng một đích" bằng helper "đích thuộc fan-out của project". Option A (bảng con có version/audit) và C (bỏ cổng `enabled`) loại; lý do §1.2.
- Rev. 3: quota HUB chia đều theo kênh bật (§4.5), trần cứng 50 kênh bật/HUB (§3.5), kênh lỗi tự khóa + thông báo Owner (§4.3), **bỏ** điều kiện "chỉ bật kênh khi mode Off" của rev. 2 (D1 yêu cầu chia lại quota giữa ngày; bật giữa ngày được, cửa sổ kênh mới không bao giờ dài hơn cửa sổ primary, §3.4).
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
| S4 | `M/20261126133056…:76` | `cardinality(p_destinations) > 12` | trần cứng 50 (D2, §3.5; thay số 12) qua `contentpilot_private.fanout_cap()`; đồng bộ với `record_sports_news_assessment` (`M/20261126190356_sports_news_scoring_rubric.sql:9-19` gọi lại hàm này) |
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
- `public.set_route_channel_enabled(ws, channel, enabled)`: Owner-only, `search_path=''`. Bật cần: kênh `active`, credential `active`, HUB `active`, project có route dynamic, và HUB chưa đủ 50 kênh bật (§3.5); **không yêu cầu mode Off** (rev. 3, do D1); trong cùng giao dịch, dưới advisory lock `automation:`+ws+project (mẫu `phase4:189`), chạy chia lại quota (§4.5) và tạo cửa sổ cho kênh mới (§3.4). Tắt luôn được (cũng chia lại quota). Audit qua `contentpilot_private.audit_hub(ws, hub, action, target, detail)` (`M/20261207090000_hub_access_control.sql`, bảng `hub_audit_events` `:39`; mẫu gọi `M/20261209090000…roles_and_delivery_route.sql:74,88`), action `channel_enabled` / `channel_disabled`. **Bật lại kênh bị tự khóa chỉ Owner** (Owner-only `roles_and_delivery_route.sql:188`) và chỉ khi `health_status <> 'failing'` (§4.3). Revoke public/anon/service_role.
- `sync_route_channel_enabled`: chọn route ⇒ bật kênh được chọn nhưng **không** tắt kênh cũ; route → legacy ⇒ tắt mọi kênh HUB.

### 3.3 `read_fanout_channel_credentials(ws, project, after_id, limit)`
Trả ciphertext + `credential_version`, `hub_id`, `channel_id`, `destination_id`, `target_ref`, `platform`, `route_version` cho kênh fan-out, (tối đa 50 = `fanout_cap()`, §3.5). Chỉ cho `can_run_news` (như `read_route_channel_credential`). Giải mã ở app như hiện tại (`route-resolution.ts:35-37`; AAD workspace/hub/channel/version), mỗi kênh một lần.

### 3.4 Cửa sổ auto-publish theo đích
Giữ bảng `sports_auto_publish_windows` theo `(workspace, project, destination)`. `set_sports_automation_mode` (T8) tạo/đóng cửa sổ cho **mọi** đích fan-out trong cùng giao dịch dưới advisory lock có sẵn (`phase4:189`). Rev. 3: bật/tắt kênh giữa ngày cũng chạy trong lock này: kênh mới nhận cửa sổ `starts_at = now()`, `ends_at` **bằng** của cửa sổ primary (không bao giờ dài hơn; giữ Auto Publish có thời hạn); tắt kênh đóng cửa sổ của đích đó. `max_per_day` mỗi cửa sổ = phần chia §4.5 (hiện `phase4:208,221` đặt = `p_daily_quota`). **UNVERIFIED**: ngữ nghĩa `'infinity'` ở `phase4:221` và opt-in auto persistent — đọc trước khi viết migration.

### 3.5 Trần 50 kênh bật/HUB (D2)
- Hằng `contentpilot_private.fanout_cap()` = 50 (IMMUTABLE; đổi số = migration riêng sau khi đo). Áp cho **kênh `enabled` của một HUB, cộng mọi nền tảng** (không tính theo nền tảng). Thay số 12 cứng ở `M/20261126133056…:76` và bỏ khái niệm `fanout_max` cấu hình của rev. 2. Trần tổng kênh đã đăng ký/HUB của sản phẩm (1000) không đổi.
- **Chặn khi bật:** `set_route_channel_enabled` đếm kênh `enabled` của HUB dưới lock HUB (advisory lock theo `(ws, hub)`, lấy sau lock project để cùng thứ tự với `phase4:189`); đã ≥50 ⇒ từ chối `fanout_cap_reached` (mã cố định). Lớp hai: trigger `guard_channel_enabled` (T2) đếm lại khi `enabled false→true` (phòng ghi trực tiếp/đua tranh).
- **Chặn khi fan-out:** `read_fanout_channel_credentials` trả tối đa 50 (`order by id`, không phân trang vượt cap), `record_sports_news` từ chối `cardinality(p_destinations) > 50`, `destination_in_fanout` chỉ tính kênh bật. Đường CP07/CP08 hưởng cùng cap vì cùng cờ `enabled` (C12; **UNVERIFIED** có kênh `participates` nhưng không `enabled` nào được gửi hay không — test N-5 `99zf` cho thấy kênh tắt bị `deny:channel_ineligible`).
- Hệ quả CP10: xem §6 (R500-HOT không còn hợp lệ). Phần còn lại của `claim_sports_auto_publish` (sau `:75` của `20261129140000`: slot/quota theo cửa sổ) **UNVERIFIED** chưa đọc — cần đọc trước khi migration để khẳng định quota/slot tách theo đích.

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
1. `resolveDeliveryRoute` (primary, giữ) + `read_fanout_channel_credentials` ⇒ `fanout: Map<destinationId, {kind, binding, token}>`.
2. Truyền `p_destinations = [...fanout.keys()]` vào `record_sports_news` (đã fan-out request mỗi đích `…automation.sql:93-98`; cap 50, §3.5).
3. **Duyệt tay/semi**: `claim_social_deliveries` (S2/S3) → `sendApproved` đã đa nền tảng; map binding theo đích.
4. **Auto**: với mỗi draft đủ điều kiện, với mỗi đích trong fan-out có cửa sổ hiệu lực: `claim_sports_auto_publish(ws, project, destination, post)` → `sendTemporarySportsPost` với `kind` của đích. Mỗi `(draft, đích)` là một lease/`idempotencyKey` riêng (`auto-delivery.ts:68` `rss-auto:${lease.id}`) ⇒ không trùng gửi. Đã có chống trùng theo `(post, destination)` trong claim (`M/20261129140000…:64`).
5. Đồng thời có giới hạn: theo nền tảng tối đa 16, theo kênh 4 (cùng số CP07 `…queue_schema.sql:40`, **cấu hình riêng cho worker legacy**, UNVERIFIED chưa có). Thất bại/429 một kênh không chặn kênh khác (`Promise.allSettled` như `delivery-worker.ts:70`).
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

### 4.5 Quota — một quota/ngày cho cả HUB, chia đều (D1)
**Lưu ở đâu.** Quota HUB **Q** = `sports_automation_modes.daily_quota` (1–120, `M/20261128090000_sports_automation_modes.sql:40`; ghi bởi `set_sports_automation_mode`, kiểm `phase4:194`). Một HUB = một project (C2) nên đây đã là quota "toàn HUB"; **không thêm cột/bảng cho Q**. Phần chia từng kênh là **dữ liệu dẫn xuất** ghi vào `cp08_channel_automation.daily_quota` (0–120, `phase1:136`) và `max_per_day` của cửa sổ auto từng đích (§3.4), để `cp08_quota_reserve` (`phase3:214`) **không phải sửa**.

**Quy tắc chia (hàm `contentpilot_private.cp08_resplit_hub_quota(ws, project)`).** N = số kênh `enabled` của HUB (mọi nền tảng, ≤50). Xếp kênh theo `(created_at, id)` tăng dần (ổn định, không phụ thuộc thứ tự bật). `base = floor(Q/N)`, `r = Q mod N`; `r` kênh đầu nhận `base+1`, còn lại nhận `base`. Tổng phần chia luôn **đúng bằng Q**. Ví dụ Q=120, N=50 ⇒ 20 kênh ×3 + 30 kênh ×2 = 120; Q=40, N=3 ⇒ 14,13,13.
- **N = 0:** không ghi phần chia nào; Q giữ nguyên; không có kênh gửi được (`cp08_quota_reserve` fail-closed khi không có kênh tham gia: `phase3:228`). Không đổi mode.
- **Q < N:** `base=0`, chỉ `Q` kênh đầu nhận 1, các kênh còn lại nhận **0 = đã hết quota** (fail-closed, `phase3:211,228`), vẫn `enabled`; hiển thị cảnh báo "quota HUB nhỏ hơn số kênh".
- **Chia lại giữa ngày** (bật/tắt kênh, tự khóa D3, Owner đổi Q): chạy đồng bộ trong **cùng giao dịch** với thao tác, dưới advisory lock project (`phase4:189`; `cp08_quota_reserve` cũng lấy lock project-day `phase3:232`, nên không đua tranh). Bộ đếm đã dùng theo kênh-ngày (`cp08_quota_*`) **không bao giờ bị reset, chuyển hay xóa**: lượng đã gửi giữ nguyên. Còn lại của một kênh = `max(0, phần_mới − đã_dùng)`; kênh đã gửi nhiều hơn phần mới thì coi như hết, không bị thu hồi. Quota chưa dùng của kênh bị tắt **không** chuyển riêng cho kênh nào, nhưng được phản ánh vì phần chia mới của kênh còn lại lớn hơn.
- **Bất biến HUB không vượt Q:** `cp08_quota_reserve` vẫn trừ vào phạm vi `fn12_project_day` = Q (tính cả legacy claims, `phase3:207-211`) nên **tổng gửi cả ngày ≤ Q kể cả khi chia lại nhiều lần** (một kênh có thể đã dùng hơn phần mới; tổng vẫn bị chặn bởi Q). Hệ quả chấp nhận: giữa ngày có thể có kênh dùng ít hơn phần cuối cùng của nó khi N tăng; không bù ngược.
- **Quan hệ với cap HUB/platform:** `cp08_quota_caps` (bảng `phase3:176`, row bắt buộc, vắng = deny `:233-236`, 0..1000) giữ nguyên; hiệu lực = `min(cap, Q)`. Vì tổng phần chia = Q nên cap ≥ Q không bao giờ ràng buộc; cap thấp hơn vẫn ràng buộc (chủ ý, Owner hạ cap = ưu tiên). Fixture/vận hành phải có đủ 3 row platform (telegram/discord/facebook) cho HUB đa nền tảng.
- Cho phép Owner đổi Q giữa ngày (đã có ở `set_sports_automation_mode`): kích hoạt chia lại; hạ Q dưới mức đã dùng ⇒ mọi kênh hết, không thu hồi.
- Đường CP07/CP08 queue dùng cùng `cp08_channel_automation.daily_quota` ⇒ hưởng cùng phần chia; **UNVERIFIED** nơi khác có ghi trực tiếp cột này (UI `channel-automation` cho Owner sửa quota từng kênh): khi bật D1, UI phải hiển thị phần chia là **chỉ đọc** (dẫn xuất từ Q) để tránh hai nguồn sự thật — cần đọc `src/lib/validation/channel-automation.ts` và action tương ứng trước P4.
- Trên đường legacy chưa có cap platform — **UNVERIFIED** có cần thêm không; mặc định dùng giới hạn đồng thời §4.2.5.

## 5. Kế hoạch test (UNRUN)
**Assertion phải đổi/giữ:** `T/99f:44-48` (non-Telegram không bật được) → **lật**: Discord/Facebook bật được khi đủ điều kiện, bị từ chối khi thiếu (status/credential/HUB/route); `T/99f:70` → chọn route chỉ bật kênh chọn; `T/99f:149` → route→legacy tắt mọi kênh HUB; `T/99zf:185-188` (H1 N-5 kênh tắt ⇒ `deny:channel_ineligible`) → **giữ** + thêm cặp dương cho kênh phụ bật (cùng G7d `:182-183`); `T/lib/cp10_chain.sql:15` → bật N kênh bằng RPC mới; `T/99e:159,164-165`, `T/99zi:131`, các file có 'telegram' (80, 99k/n/g/j/m/t, 99zd/e/j/k, 99zb) → **UNVERIFIED** chỉ cần chạy lại, chưa xác định file nào phải sửa.
**Test mới — DB (mixed-platform HUB gồm 2 Telegram + 2 Discord + 2 Facebook):**
1. Bật từng nền tảng: Owner OK; manager/viewer/anon/ngoài workspace ⇒ `42501`; kênh archived/credential `revoked|none`/HUB archived/project legacy/kênh workspace khác ⇒ từ chối; bật giữa ngày khi mode semi/auto **được** (rev. 3) và cửa sổ kênh mới không dài hơn cửa sổ primary; tắt luôn được.
1a. **Trần 50 (D2):** bật kênh thứ 50 OK (hỗn hợp 3 nền tảng), thứ 51 ⇒ `fanout_cap_reached`; hai phiên song song cùng bật kênh 50/51 ⇒ đúng một thành công; ghi trực tiếp `enabled=true` vượt 50 ⇒ trigger từ chối; `record_sports_news` với 51 đích ⇒ từ chối, 50 ⇒ 50 request; `read_fanout_channel_credentials` không trả quá 50.
1b. **Quota chia đều (D1):** Q=120/N=50 ⇒ 20×3+30×2, tổng 120; Q=40/N=3 ⇒ 14,13,13; N=1 ⇒ Q; **N=0** ⇒ không phần chia, không gửi, Q giữ; **Q<N** ⇒ đúng Q kênh nhận 1, còn lại 0 và bị `quota_exhausted`; chia lại giữa ngày khi bật/tắt/tự khóa/đổi Q: tổng phần chia luôn = Q, `cp08_quota_*` đã dùng không đổi, kênh đã dùng > phần mới ⇒ hết, **tổng gửi cả ngày ≤ Q** sau nhiều lần chia lại (property test); thứ tự dư ổn định; cap platform/HUB thấp hơn Q vẫn ràng buộc; thiếu row `cp08_quota_caps` ⇒ deny; hai bộ chia lại và `cp08_quota_reserve` song song không deadlock (mẫu `concurrency/cp07_queue.sh`).
1c. **Tự khóa (D3):** `report_channel_failure` từ chủ thể không phải worker/manager/anon ⇒ `42501`; E1/E2 ⇒ khóa ngay, `enabled=false`, `health_status='failing'`, mã cố định, audit `channel_auto_disabled` không chứa nội dung lỗi/token; E3 dưới 5 strike hoặc chỉ 1 delivery ⇒ không khóa, 5 strike ≥2 delivery ⇒ khóa, một lần thành công xen giữa ⇒ strike về 0; E4/E5/E6 ⇒ không khóa; RPC **không bao giờ** bật kênh; kênh khác (khác nền tảng) vẫn gửi trong cùng lượt; kênh primary bị khóa ⇒ kênh phụ vẫn gửi; N về 0 ⇒ không gửi, mode không đổi; bật lại: Manager/Admin ⇒ `42501`, Owner khi `health_status='failing'` ⇒ từ chối, sau đổi credential/health OK ⇒ bật được, strike = 0, quota chia lại.
2. `UPDATE social_channels.enabled` trực tiếp bởi authenticated vẫn bị từ chối (guard).
3. `route_send_state`/`revalidate_route_send` đúng cho đích Discord/Facebook; sai `kind` ≠ `platform` ⇒ từ chối; kênh tắt giữa chừng ⇒ deny.
4. `claim_social_deliveries`: lô 6 đích × 3 nền tảng không bị một đích chiếm hết (fair); đích ngoài fan-out không được claim.
5. `claim_sports_auto_publish`: cửa sổ theo đích; quota/slot tách theo đích; draft gửi được cho cả 3 nền tảng, mỗi `(post,đích)` đúng một lease; không gửi lặp.
6. `record_sports_news`: `p_destinations` > 50 ⇒ từ chối; ≤ 50 ⇒ N request (thay test cap 12 hiện có — **UNVERIFIED** file test nào đang khẳng định 12).
7. Stop kênh A / platform / HUB ⇒ chỉ A / cả platform / cả HUB dừng; quota A/B độc lập; route→legacy khi có bằng chứng bị chặn (C15) và khi hợp lệ tắt tất cả.
8. Regression CP04/05/06/07/08 + rollback `up→down→up` (catalog/ACL fingerprint bằng nhau); không anon/service_role EXECUTE.
**Test mới — worker TS (fixture/mocks, không mạng):** fan-out 3 nền tảng đúng adapter/URL/header (`social.ts`); 429 một kênh (Telegram body `retry_after`, Discord header) không chặn kênh khác và đặt backoff riêng; phân loại lớp lỗi E1–E6 từ kết quả adapter (bảng §4.3); `401/403` ⇒ gọi `report_channel_failure` đúng lớp, kênh khác vẫn gửi; 5 strike 429 ⇒ khóa; UI hiển thị `Notice` cho kênh `failing` + ẩn khi Owner bật lại (`page.test.tsx` mẫu); quota: worker không tự tính phần chia, chỉ đọc kết quả `cp08_quota_reserve`; giải mã lỗi một kênh ⇒ kênh đó bỏ, kênh khác chạy, **không** fallback ENV; binding sai `target_ref` ⇒ `route_target_mismatch` theo kênh; giới hạn đồng thời; idempotency khi chạy lại; `route-resolution.test.ts` và `worker-*dynamic*.test.ts` cần cập nhật (hợp đồng đổi từ 1 → N).
**Không chạy trong phiên này:** `npm run check`, `test:db` (docs-only); bot PR bị hạn chế chạy lệnh ⇒ dựa CI độc lập của PR tương ứng.

## 6. Kế hoạch migration và ETA
**Nguyên tắc:** chỉ forward migration mới (không sửa file đã áp dụng); mỗi PR có down + đăng ký ownership trong `tests/db/rollback/cp04_rollback.sh` (bài học CP09, `HANDOFF.md:34`). Hành vi đơn-kênh Telegram hiện tại phải **không đổi** sau mỗi PR (test hồi quy).
| PR | Nội dung | Rollback |
|---|---|---|
| P1 — DB nền | drop T1; thay T2 (+ đếm trần 50); `fanout_cap()`; `ensure_channel_destination` + T5/T6; `set_route_channel_enabled` (Owner-only, audit, trần 50, chia lại quota, cửa sổ kênh mới); `sync_route_channel_enabled`; `destination_in_fanout`; `cp08_resplit_hub_quota`; T3/T4/T7; test 1, 1a, 1b | tắt mọi kênh ≠ primary, xóa phần chia quota về trạng thái trước, khôi phục thân hàm cũ, drop RPC/hàm; đưa lại CHECK Telegram-only (cần mọi kênh `enabled` đều là Telegram trước khi áp) |
| P2 — DB đường worker legacy + lỗi kênh | T8–T11, S2–S6 (cap 12→50), `read_fanout_channel_credentials`, cửa sổ theo đích, `report_channel_failure` + bảng `channel_error_strikes`; test 1c, 3–8 | khôi phục các hàm cũ; xóa cửa sổ phụ; drop RPC + bảng strike |
| P3 — TS worker + adapter | W2–W6, binding map, fan-out §4.2, `Retry-After`, phân loại E1–E6 + gọi `report_channel_failure`, đồng thời, số liệu theo nền tảng; `src/types/database.ts` | revert PR; DB tương thích ngược |
| P4 — UI + CP10 | U1 (bật/tắt từng kênh, hiển thị phần chia quota chỉ-đọc, `Notice` kênh bị tự khóa §4.3), tùy chọn thông báo bot nội bộ, fixture CP10 + baseline fingerprint (`node tests/cp10/preflight.mjs --write-baseline`, `CP10_DESIGN.md:220`); thay R500-HOT bằng R50-HOT (dưới) | revert |
**Tác động CP10 (D2).** Hiện `CP10_DESIGN.md:38,192` (R500 = 16 HUB×30 + 1×20, mỗi HUB ≤30 kênh) vẫn **hợp lệ** vì ≤50/HUB. `CP10_DESIGN.md:193` **R500-HOT (1 HUB × 500 kênh) không còn hợp lệ** (HUB không thể có quá 50 kênh bật; `:43`, `:234` ước tính ~35 phút cũng hết hiệu lực). Thay bằng:
- **R50-HOT** — 1 HUB × 50 kênh bật (17 Telegram + 17 Discord + 16 Facebook, MOCK, không mạng) × 5 bài (250 delivery), FN12 = 120, cap HUB/platform ≥120. Quota stress đúng nghĩa D1: phần chia = 20 kênh×3 + 30 kênh×2 ⇒ **sent = 120 đúng**, sent+held+refused = 250, MOCK = sent = ledger = attempts; mỗi kênh sent ≤ phần của nó; sent > 120 = FAIL (vượt quota). Ước tính ~12–15 phút job (**UNMEASURED**, nhỏ hơn R500-HOT vì 50 kênh thay vì 500).
- **R51-REJECT** (âm, nhẹ): kênh thứ 51 bật ⇒ `fanout_cap_reached`, không dòng nào đổi.
- Mid-day re-split trong R50-HOT-LITE (N=10, Q=40): bật rồi tắt kênh giữa chừng ⇒ tổng ≤ Q, `cp08_quota_*` đã dùng không đổi.
Fixture cần đủ 3 row `cp08_quota_caps` (telegram/discord/facebook) cho HUB hỗn hợp. Sửa `CP10_DESIGN.md` thuộc P4, **không** nằm trong PR docs này.
Thứ tự bắt buộc P1→P2→P3→P4; mỗi PR chờ CI xanh + Owner duyệt riêng; không activation, không live send; FQ-7 (#182) vẫn chặn live.
**Backfill:** không cần (mỗi route hiện có đúng 1 kênh `enabled`, `M/20261209120000:37-39`). Preflight (UNRUN): không có kênh `enabled` ngoài kênh của route.
**ETA rev. 3 (UNMEASURED, ngày làm việc):** duyệt thiết kế 0.5–1; P1 5–6 (+quota chia đều, trần 50); P2 6–7 (+`report_channel_failure`, bảng strike); P3 6–7 (+phân loại lỗi); P4 4–5 (+`Notice`, UI quota chỉ-đọc, R50-HOT nhẹ hơn R500-HOT); vòng CI/sửa/hồi quy CP04–08 5–6 ⇒ **~27–32 ngày làm việc, ~18–22 phiên Claude** (rev. 2: ~22–27 ngày). Các quyết định D1–D3 làm tăng ~5 ngày so với rev. 2. Facebook **không** cộng ngày: code/test vẫn làm đủ bằng mock; việc chờ developer account/App Review (D4) là phụ thuộc ngoài, không nằm trong ETA.
**Quota/CI:** số phút CI Full gate **UNVERIFIED**; ladder CP10 ước ~150 runner-phút (`CP10_DESIGN.md:234`) chỉ chạy sau Owner GO riêng; không có số liệu quota Claude đã đo.

## 7. Rủi ro
R1 hai cờ `enabled`/`participates` gây hiểu nhầm — ghi hiệu lực §1.2 và hiển thị ở `cp08_read_effective_state` (`M/20261222090000_cp08_read_effective_state.sql:83`). R2 sửa ≥10 hàm đã nghiệm thu — hồi quy bắt buộc, chia PR. R3 khối lượng gửi N× — trần 50 + quota HUB chia đều (tổng ≤ Q) + giới hạn đồng thời. R4 Discord/Facebook không chứng minh quyền đăng read-only; Facebook cần Page token có `pages_manage_posts` và App Review (**UNVERIFIED**, ngoài repo). R5 chính sách 429/Retry-After theo nền tảng chưa tra tài liệu chính thức (UNVERIFIED). R6 bật/tắt/tự khóa kênh giữa ngày đổi tập đích — xử lý trong một giao dịch dưới advisory lock (§3.4, §4.5); rủi ro đua tranh với `cp08_quota_reserve` cần test song song. R9 tự khóa nhầm kênh do phân loại lỗi sai (đặc biệt mã lỗi từng nền tảng UNVERIFIED) — chỉ E1/E2/E3 khóa, E4–E6 không; Owner bật lại được. R10 chia đều làm kênh ít dùng "giữ" quota không dùng; chấp nhận theo D1. R7 route→legacy bị chặn vĩnh viễn sau bằng chứng CP08 (`phase1:422-425`) — sẵn có. R8 FQ-7 (#182) vẫn pre-live blocker.

## 8. Quyết định Owner đã chốt (2026-12-26)
Không còn quyết định mở. Cách thiết kế thực hiện từng quyết định:
- **D1 — Quota (đã chốt):** một quota/ngày cho cả HUB, chia đều cho các kênh đang bật (mọi nền tảng) → §4.5 (lưu ở `sports_automation_modes.daily_quota`; chia dẫn xuất vào `cp08_channel_automation.daily_quota`; dư cho các kênh đầu; N=0, Q<N, chia lại giữa ngày, bộ đếm đã dùng giữ nguyên) và test 1b.
- **D2 — Trần (đã chốt):** tối đa **50 kênh bật/HUB, mọi nền tảng**, thay số 12 cứng và `fanout_max` → §3.5 (chặn khi bật và khi fan-out); CP10: R500-HOT bị thay bằng R50-HOT → §6.
- **D3 — Lỗi kênh (đã chốt):** tự khóa + báo Owner, kênh khác vẫn gửi, bật lại chỉ Owner → §4.3 (lớp lỗi E1–E6, ngưỡng 429 = 5 strike, `Notice` trong ứng dụng, audit `channel_auto_disabled`).
- **D4 — Ngoài repo (đã chốt):** Discord bot có Send Messages (Owner xác nhận). Facebook chưa có developer account, xử lý sau: thiết kế và code **vẫn bao phủ đầy đủ Facebook** (adapter `social.ts:58-65`, mock test); kênh Facebook **không được bật để gửi live** cho tới khi Owner xác nhận App Review (`pages_manage_posts`, loại token Page). Đây là điều kiện live, không cắt phạm vi, không đổi lock hiện tại (live = NO-GO).
Mặc định thiết kế (đổi được khi Owner muốn): Option B-mở-rộng; bật/tắt kênh giữa ngày được (do D1), tắt luôn được; bật kênh phụ **không** bump `route.version`; primary có thể là mọi nền tảng. **Cơ chế chặn Facebook live (P4):** UI cảnh báo và RPC bật kênh Facebook cần cờ xác nhận App Review do Owner đặt — **UNVERIFIED** lưu ở đâu (cột/cấu hình HUB); hiện thiết kế chỉ nêu yêu cầu, chốt khi viết P4.
