# Multi-channel đa nền tảng per HUB — khảo sát và thiết kế (Issue #203, rev. 2)
**Trạng thái: DESIGN ONLY.** Không migration, không code, không test, không workflow, không activation, không live send, không API trả phí. Mọi kết quả kiểm thử là **kế hoạch, UNRUN**. Locks không đổi: CP06/CP07 OFF, CP08 live send DENY, FQ-7 (#182) là pre-live blocker, live = NO-GO (`docs/agents/HANDOFF.md:16`). CP10 Stage D (PR #201) HOLD.
Base: `main` `616fdde`. Quy ước: `M/` = `supabase/migrations/`, `T/` = `tests/db/`, `S/` = `src/lib/`. Số dòng đọc trực tiếp trên base này; mục chưa đọc/chưa chạy ghi **UNVERIFIED**.

**Yêu cầu Owner (2026-12-26, thay thế bản Telegram-only):** một HUB bóng đá đăng đồng thời lên **nhiều kênh Telegram + Discord + Facebook**, kể cả trên đường worker Football News. Bản trước khuyến nghị giữ worker legacy một kênh và giữ CHECK Telegram-only: **đã bỏ**. Các cổng an toàn giữ nguyên (§3).

## 0. Tóm tắt
- Hạn chế gồm **hai lớp**: (1) khóa Telegram-only ở 10 điểm trong DB và ~6 điểm trong TS/UI (§2); (2) khóa **một-đích-mỗi-project** trên đường worker legacy: `sports_automation_modes` PK `(workspace, project)` chỉ có MỘT `destination_id` (`M/20261128090000_sports_automation_modes.sql:35-47`), claim chỉ nhận đích trùng đích của mode (`M/20261128220000_rss_image_evidence_binding.sql:150-151`), route chỉ trả MỘT credential (`M/20261209120000_cp04_1_worker_route_credential.sql:93-107`). Chỉ gỡ Telegram-only là **chưa đủ** để worker gửi nhiều kênh.
- Adapter đã đa nền tảng: `S/publishing/adapters/social.ts:82-126`; đường duyệt tay `sendApproved` đã chọn adapter theo `delivery.kind` và token theo `destination_id` (`S/sports-news/delivery-worker.ts:74,102`), nên phần gửi gần như sẵn sàng; phần chặn là route/mode/claim/credential.
- **Thiết kế: Option B-mở-rộng "route = cổng + primary; fan-out = tập kênh `enabled` của HUB".** Giữ route 1 dòng/project (cổng + kênh primary, kênh primary có thể là bất kỳ nền tảng). Tập fan-out = các kênh `enabled` của HUB được Owner bật. Không bảng mới cho tập kênh; thêm 1 RPC bật/tắt kênh, 1 RPC tạo destination cho kênh, 1 RPC đọc credential nhiều kênh, và thay các điều kiện "đúng một đích" bằng helper "đích thuộc fan-out của project". Option A (bảng con có version/audit) và C (bỏ cổng `enabled`) loại; lý do §1.2.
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
| S4 | `M/20261126133056…:76` | `cardinality(p_destinations) > 12` | cap cấu hình `fanout_max` (Owner quyết, §7 D2); đồng bộ với `record_sports_news_assessment` (`M/20261126190356_sports_news_scoring_rubric.sql:9-19` gọi lại hàm này) |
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
- `public.set_route_channel_enabled(ws, channel, enabled)`: Owner-only, `search_path=''`. Bật cần: kênh `active`, credential `active`, HUB `active`, project có route dynamic, và **mode project = Off** (mặc định an toàn, §7 ghi như ngầm định); tắt luôn được; audit (**UNVERIFIED** cột `hub_audit_events`). Revoke public/anon/service_role.
- `sync_route_channel_enabled`: chọn route ⇒ bật kênh được chọn nhưng **không** tắt kênh cũ; route → legacy ⇒ tắt mọi kênh HUB.

### 3.3 `read_fanout_channel_credentials(ws, project, after_id, limit)`
Trả ciphertext + `credential_version`, `hub_id`, `channel_id`, `destination_id`, `target_ref`, `platform`, `route_version` cho kênh fan-out, **phân trang** (giới hạn ≤ `fanout_max`). Chỉ cho `can_run_news` (như `read_route_channel_credential`). Giải mã ở app như hiện tại (`route-resolution.ts:35-37`; AAD workspace/hub/channel/version), mỗi kênh một lần.

### 3.4 Cửa sổ auto-publish theo đích
Giữ bảng `sports_auto_publish_windows` theo `(workspace, project, destination)`. `set_sports_automation_mode` (T8) tạo/đóng cửa sổ cho **mọi** đích fan-out trong cùng giao dịch dưới advisory lock có sẵn (`phase4:189`). Vì chỉ bật kênh khi mode Off, tập đích không đổi trong lúc Auto chạy. Phần còn lại của `claim_sports_auto_publish` (sau `:75` của `20261129140000`: slot/quota theo cửa sổ) **UNVERIFIED** chưa đọc — cần đọc trước khi migration để khẳng định quota/slot tách theo đích.

## 4. Xử lý theo nền tảng
### 4.1 Credential
| Nền tảng | Định dạng / gửi | Nguồn |
|---|---|---|
| Telegram | bot token `^\d+:[\w-]+$` trong URL `bot<token>` | `social.ts:22,36`; `health.ts:88` |
| Discord | header `Authorization: Bot <token>` | `social.ts:52` |
| Facebook | Page token `Bearer`; Graph version env `FACEBOOK_GRAPH_VERSION` mặc định `v25.0` | `social.ts:58-65` |
Mỗi kênh ciphertext riêng, AAD `(workspace, hub, channel, version)`. **Cách ly lỗi theo kênh**: giải mã thất bại một kênh ⇒ bỏ kênh đó trong lượt này, ghi mã cố định `credential_undecryptable`, **không** ném lỗi cả lượt (khác `route-resolution.ts:41` hiện ném) và không bao giờ fallback. Primary lỗi ⇒ kênh primary bị bỏ, các kênh khác vẫn chạy (**UNVERIFIED** quyết định này cần Owner xác nhận trong D3).
Binding một kênh → `Map<destinationId, binding>`; `sendApproved` và `sendTemporarySportsPost` gọi `revalidateRouteSend` với binding **của đích đó** (sửa `delivery-worker.ts:82,85`, `route-resolution.ts:64` hiện chỉ so một đích).

### 4.2 Fan-out trong worker (một item → mọi kênh bật)
1. `resolveDeliveryRoute` (primary, giữ) + `read_fanout_channel_credentials` ⇒ `fanout: Map<destinationId, {kind, binding, token}>`.
2. Truyền `p_destinations = [...fanout.keys()]` vào `record_sports_news` (đã fan-out request mỗi đích `…automation.sql:93-98`; cap `fanout_max`).
3. **Duyệt tay/semi**: `claim_social_deliveries` (S2/S3) → `sendApproved` đã đa nền tảng; map binding theo đích.
4. **Auto**: với mỗi draft đủ điều kiện, với mỗi đích trong fan-out có cửa sổ hiệu lực: `claim_sports_auto_publish(ws, project, destination, post)` → `sendTemporarySportsPost` với `kind` của đích. Mỗi `(draft, đích)` là một lease/`idempotencyKey` riêng (`auto-delivery.ts:68` `rss-auto:${lease.id}`) ⇒ không trùng gửi. Đã có chống trùng theo `(post, destination)` trong claim (`M/20261129140000…:64`).
5. Đồng thời có giới hạn: theo nền tảng tối đa 16, theo kênh 4 (cùng số CP07 `…queue_schema.sql:40`, **cấu hình riêng cho worker legacy**, UNVERIFIED chưa có). Thất bại/429 một kênh không chặn kênh khác (`Promise.allSettled` như `delivery-worker.ts:70`).
6. Báo cáo: tổng + theo nền tảng (`obs.counters` hiện chỉ cộng gộp — **UNVERIFIED** schema số liệu theo nền tảng; thêm nếu chưa có). Run `partial` nếu có kênh lỗi.
7. Nội dung: `render` theo nền tảng (`social.ts:89-98`, giới hạn ký tự `:103`); ảnh dùng cùng bytes đã đối chiếu (`requireRssImage`); Telegram caption 1024 khi có ảnh.

### 4.3 Health
Giữ `checkChannelHealth` read-only (`health.ts`). Quy tắc hiệu lực mới: kênh có `health_status='failing'` do `unauthorized` hoặc `target_not_found` bị loại khỏi lượt gửi (circuit-breaker, fail-closed); `degraded` vẫn gửi nhưng ghi nhận. Quyền đăng Discord/Facebook **không kiểm chứng được read-only** (`health.ts:119,129`) ⇒ chỉ lần gửi thật mới biết; **UNVERIFIED** và là điều kiện của live (FQ-7/Owner GO), không thuộc thiết kế này.
Cơ chế circuit-breaker: khi adapter trả `unauthorized` (`social.ts:116`) ⇒ worker tự đặt stop cấp kênh (CP08 stop, `phase1:60-80`) hoặc `health_status='failing'` ⇒ cần Owner bật lại. **UNVERIFIED** worker có quyền ghi stop/health hay không; nếu không, cần RPC hẹp mới `report_channel_failure` (SECURITY DEFINER, chỉ nâng mức an toàn, không bao giờ tự bật).

### 4.4 Rate-limit / 429
- Hiện: adapter chỉ trả `rate_limited` (`social.ts:115`); legacy retry mũ 5'×2^(n-1) tối đa 4 lần (`finish_social_delivery`, `…automation.sql:164-165`); CP07 coi 429 là `unknown` trừ cờ per-platform (`pq_finish_delivery:318-321`) — hai chính sách khác nhau; giữ nguyên từng đường.
- Mới (chỉ phần adapter/worker): đọc `Retry-After` an toàn: Telegram `parameters.retry_after` trong body, Discord header `Retry-After`/`retry_after` + `X-RateLimit-*`, Facebook không có header chuẩn (mã lỗi 4/17/32/613 qua body — **UNVERIFIED**, chưa tra tài liệu chính thức vì không dùng mạng/trả phí trong phiên này). Cap `Retry-After` ≤ 86400s (khớp `pq_finish_delivery:305`). Backoff **theo kênh** (bucket riêng từng kênh), không dùng chung theo HUB.
- 429 không làm hỏng kênh khác; tối đa 4 lần/đích (legacy) như hiện tại; quá ngưỡng ⇒ `failed` + circuit-breaker tạm (Owner xem lại).
- Giới hạn cứng nền tảng (Telegram ~30 tin/giây toàn bot, ~20/phút/nhóm; Discord bucket theo route; Facebook theo app/page): **UNVERIFIED**, số liệu cần đối chiếu tài liệu chính thức trước khi đặt `inflight_platform`.

### 4.5 Quota
- Mỗi kênh một bộ đếm: `cp08_channel_automation.daily_quota`/`participates` (`phase1:127,136`) và cap hiệu lực min(kênh, FN12) (`phase3:209-228`). Quota FN12 `daily_quota` 1–120 (`phase4:194` kiểm) hiện là **theo project**; ở fan-out phải quyết "theo kênh hay tổng" (§7 D1). Mặc định đề xuất: **theo kênh** (khớp CP08), tổng khối lượng = N × quota ⇒ cần cap `fanout_max`.
- Cap platform/HUB do CP08 (`phase3`) giữ nguyên; trên đường legacy chưa có cap platform — **UNVERIFIED** có cần thêm không; mặc định dùng bộ giới hạn đồng thời §4.2.5 làm bảo vệ.

## 5. Kế hoạch test (UNRUN)
**Assertion phải đổi/giữ:** `T/99f:44-48` (non-Telegram không bật được) → **lật**: Discord/Facebook bật được khi đủ điều kiện, bị từ chối khi thiếu (status/credential/HUB/route); `T/99f:70` → chọn route chỉ bật kênh chọn; `T/99f:149` → route→legacy tắt mọi kênh HUB; `T/99zf:185-188` (H1 N-5 kênh tắt ⇒ `deny:channel_ineligible`) → **giữ** + thêm cặp dương cho kênh phụ bật (cùng G7d `:182-183`); `T/lib/cp10_chain.sql:15` → bật N kênh bằng RPC mới; `T/99e:159,164-165`, `T/99zi:131`, các file có 'telegram' (80, 99k/n/g/j/m/t, 99zd/e/j/k, 99zb) → **UNVERIFIED** chỉ cần chạy lại, chưa xác định file nào phải sửa.
**Test mới — DB (mixed-platform HUB gồm 2 Telegram + 2 Discord + 2 Facebook):**
1. Bật từng nền tảng: Owner OK; manager/viewer/anon/ngoài workspace ⇒ `42501`; kênh archived/credential `revoked|none`/HUB archived/project legacy/kênh workspace khác ⇒ từ chối; mode ≠ Off ⇒ từ chối bật; tắt luôn được.
2. `UPDATE social_channels.enabled` trực tiếp bởi authenticated vẫn bị từ chối (guard).
3. `route_send_state`/`revalidate_route_send` đúng cho đích Discord/Facebook; sai `kind` ≠ `platform` ⇒ từ chối; kênh tắt giữa chừng ⇒ deny.
4. `claim_social_deliveries`: lô 6 đích × 3 nền tảng không bị một đích chiếm hết (fair); đích ngoài fan-out không được claim.
5. `claim_sports_auto_publish`: cửa sổ theo đích; quota/slot tách theo đích; draft gửi được cho cả 3 nền tảng, mỗi `(post,đích)` đúng một lease; không gửi lặp.
6. `record_sports_news`: `p_destinations` > `fanout_max` ⇒ từ chối; ≤ cap ⇒ N request.
7. Stop kênh A / platform / HUB ⇒ chỉ A / cả platform / cả HUB dừng; quota A/B độc lập; route→legacy khi có bằng chứng bị chặn (C15) và khi hợp lệ tắt tất cả.
8. Regression CP04/05/06/07/08 + rollback `up→down→up` (catalog/ACL fingerprint bằng nhau); không anon/service_role EXECUTE.
**Test mới — worker TS (fixture/mocks, không mạng):** fan-out 3 nền tảng đúng adapter/URL/header (`social.ts`); 429 một kênh (Telegram body `retry_after`, Discord header) không chặn kênh khác và đặt backoff riêng; `401/403` ⇒ circuit-breaker; giải mã lỗi một kênh ⇒ kênh đó bỏ, kênh khác chạy, **không** fallback ENV; binding sai `target_ref` ⇒ `route_target_mismatch` theo kênh; giới hạn đồng thời; idempotency khi chạy lại; `route-resolution.test.ts` và `worker-*dynamic*.test.ts` cần cập nhật (hợp đồng đổi từ 1 → N).
**Không chạy trong phiên này:** `npm run check`, `test:db` (docs-only); bot PR bị hạn chế chạy lệnh ⇒ dựa CI độc lập của PR tương ứng.

## 6. Kế hoạch migration và ETA
**Nguyên tắc:** chỉ forward migration mới (không sửa file đã áp dụng); mỗi PR có down + đăng ký ownership trong `tests/db/rollback/cp04_rollback.sh` (bài học CP09, `HANDOFF.md:34`). Hành vi đơn-kênh Telegram hiện tại phải **không đổi** sau mỗi PR (test hồi quy).
| PR | Nội dung | Rollback |
|---|---|---|
| P1 — DB nền | drop T1; thay T2; `ensure_channel_destination` + T5/T6; `set_route_channel_enabled`; `sync_route_channel_enabled`; `destination_in_fanout`; T3/T4/T7 | tắt mọi kênh ≠ primary, khôi phục thân hàm cũ, drop RPC; đưa lại CHECK Telegram-only (cần mọi kênh `enabled` đều là Telegram trước khi áp) |
| P2 — DB đường worker legacy | T8–T11, S2–S6, `read_fanout_channel_credentials`, cap `fanout_max`, cửa sổ theo đích | khôi phục các hàm cũ; xóa cửa sổ phụ |
| P3 — TS worker + adapter | W2–W6, binding map, fan-out §4.2, `Retry-After`, circuit-breaker, đồng thời, số liệu theo nền tảng; `src/types/database.ts` | revert PR; DB tương thích ngược |
| P4 — UI + CP10 | U1 (bật/tắt từng kênh), fixture CP10 N kênh + baseline fingerprint (`node tests/cp10/preflight.mjs --write-baseline`, `CP10_DESIGN.md:220`), R1→R10→…; R500-HOT cần 500 kênh (`:232-236` UNMEASURED) | revert |
Thứ tự bắt buộc P1→P2→P3→P4; mỗi PR chờ CI xanh + Owner duyệt riêng; không activation, không live send; FQ-7 (#182) vẫn chặn live.
**Backfill:** không cần (mỗi route hiện có đúng 1 kênh `enabled`, `M/20261209120000:37-39`). Preflight (UNRUN): không có kênh `enabled` ngoài kênh của route.
**ETA (UNMEASURED, ngày làm việc):** duyệt thiết kế 0.5–1; P1 4–5; P2 5–6; P3 5–6; P4 3–4; vòng CI/sửa/hồi quy CP04–08 4–5 ⇒ **~22–27 ngày làm việc, ~14–18 phiên Claude** (bản trước ~4–5 ngày cho Telegram-only đã không còn đúng). Cắt giảm được ~5 ngày nếu D2 chọn cap nhỏ và bỏ circuit-breaker tự động (D3).
**Quota/CI:** số phút CI Full gate **UNVERIFIED**; ladder CP10 ước ~150 runner-phút (`CP10_DESIGN.md:234`) chỉ chạy sau Owner GO riêng; không có số liệu quota Claude đã đo.

## 7. Rủi ro
R1 hai cờ `enabled`/`participates` gây hiểu nhầm — ghi hiệu lực §1.2 và hiển thị ở `cp08_read_effective_state` (`M/20261222090000_cp08_read_effective_state.sql:83`). R2 sửa ≥10 hàm đã nghiệm thu — hồi quy bắt buộc, chia PR. R3 khối lượng gửi N× — cap `fanout_max` + giới hạn đồng thời. R4 Discord/Facebook không chứng minh quyền đăng read-only; Facebook cần Page token có `pages_manage_posts` và App Review (**UNVERIFIED**, ngoài repo). R5 chính sách 429/Retry-After theo nền tảng chưa tra tài liệu chính thức (UNVERIFIED). R6 bật kênh phụ làm đổi tập đích — chỉ cho khi mode Off. R7 route→legacy bị chặn vĩnh viễn sau bằng chứng CP08 (`phase1:422-425`) — sẵn có. R8 FQ-7 (#182) vẫn pre-live blocker.

## 8. Quyết định Owner thực sự cần (thay Q1–Q6 cũ)
- **D1 — Quota:** `daily_quota` (1–120) tính **theo từng kênh** (đề xuất, khớp CP08; tổng = N × quota) hay **tổng theo project** chia cho các kênh?
- **D2 — Trần fan-out trên đường worker Football News:** `fanout_max` bao nhiêu kênh/HUB (hiện cứng 12, `…automation.sql:76`; sản phẩm đã nêu 1000/HUB)? Đề xuất khởi điểm 50, tăng bằng migration riêng sau khi đo.
- **D3 — Khi một kênh lỗi credential (401/403) hoặc 429 lặp:** tự khóa kênh (cần Owner bật lại; đề xuất, fail-closed) hay chỉ cảnh báo? Và nếu **primary** lỗi, các kênh phụ vẫn gửi (đề xuất) hay dừng cả HUB?
- **D4 — Điều kiện Facebook/Discord ngoài repo:** Owner xác nhận Facebook app đã/sẽ qua App Review (`pages_manage_posts`) và loại token Page; Discord bot đã có quyền Send Messages ở các kênh — nếu chưa, các kênh đó chỉ được bật sau khi xác nhận (thuộc điều kiện live, không đổi lock hiện tại).
Mặc định đã chọn (không cần hỏi, đổi được khi Owner muốn): chọn Option B-mở-rộng; chỉ bật/tắt kênh phụ khi mode Off (tắt luôn được); bật kênh phụ **không** bump `route.version`; primary có thể là mọi nền tảng.
