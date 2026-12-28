# Kết nối Facebook — Bước 1 (thiết kế)

Trạng thái: **Owner duyệt 2026-12-27.** FB1 đã merge (#219), FB2 đã merge (#220), FB3 đã merge (#221); FB4: chỉ Owner xác nhận quyền đăng Facebook. FB3: chặn bật gửi theo quyền đăng của từng kênh, bỏ cờ App Review. Issue gốc: #203 (multi-channel). Ngày: 2026-12-27.

## 1. Mục tiêu

Người dùng lần đầu gắn được Fanpage vào HUB **bằng một nút**: không phải tạo Meta App, không phải vào Graph API Explorer,
không phải copy/dán token.

Flow tham chiếu (công cụ khác) bắt người dùng tự tạo Meta App, dán App ID/Secret, lấy token từ Explorer rồi dán vào.
Bước 1 giữ ba ý hay của flow đó (đồng bộ danh sách Page, kiểm tra quyền, trạng thái từng bước) và bỏ phần copy/dán.

**Không nằm trong Bước 1:**
- Tùy chọn "Meta App riêng" theo từng workspace (Bước 2, chỉ làm khi cần).
- Nộp App Review trên Meta.
- Bật gửi thật (live). Live vẫn NO-GO đến khi Owner cho phép riêng; FQ-7 (#182) vẫn chặn.

## 2. Người dùng thấy gì

Trang Kênh của HUB, chỉ hiện cho người có quyền `manager` trên HUB (đúng quyền của `create_channel`):

1. Nút **"Kết nối Facebook"**. Bấm vào thì chuyển sang hộp thoại của Facebook. Người dùng đăng nhập, chọn Page và cho phép quyền.
2. Quay về trang **"Chọn Fanpage"**. Mỗi Page hiện:
   - tên Page;
   - trạng thái: `Đủ quyền đăng ✓`, `Thiếu quyền: <lý do>` hoặc `Đã có trong HUB (sẽ cập nhật token)`;
   - một ô tick. Page thiếu quyền thì không tick được.
3. Bấm **"Thêm vào HUB"**. Mỗi Page được tick:
   - nếu chưa có trong HUB thì tạo thành một kênh mới, **tắt gửi**;
   - nếu đã có (cùng Page ID) thì giữ nguyên kênh và thay token mới.
4. Thanh trạng thái ở đầu khu Facebook: `Đã kết nối ✓ → Quyền đăng ✓ → Đã đồng bộ N Page`.
5. Nút **"Đồng bộ lại"** chạy lại đúng flow trên. Lần thứ hai Facebook thường không hỏi lại.
   Page mới sẽ hiện thêm. Page đã bị gỡ quyền sẽ báo lỗi ở lần health check kế tiếp (D3).

Bật gửi từng kênh vẫn là quyền của Owner, giữ nguyên công tắc của P4.

## 3. Kiến trúc

### 3.1 Một Meta App cho cả webapp

Env trên Vercel (Owner tự nhập; không bao giờ commit, không gửi qua chat):

| Env | Ghi chú |
|---|---|
| `FACEBOOK_APP_ID` | công khai được, nhưng vẫn để server đọc |
| `FACEBOOK_APP_SECRET` | bí mật, chỉ server dùng |
| `FACEBOOK_GRAPH_VERSION` | đã có |
| `NEXT_PUBLIC_SITE_URL` | đã có. Dùng để dựng redirect URI cố định `<site>/api/facebook/callback` |

Thiếu `FACEBOOK_APP_ID` hoặc `FACEBOOK_APP_SECRET` thì nút bị ẩn, kèm dòng "Chưa cấu hình Meta App". Fail closed.

App ở chế độ **Development**: chỉ người có vai trò trong app (admin/developer/tester) được cấp quyền (Meta "Standard Access").
Owner là admin nên dùng được ngay. Người ngoài sẽ bị Facebook từ chối cấp `pages_manage_posts`, kiểm tra quyền (3.4) sẽ báo
thiếu quyền, và kênh không bật được. Như vậy App Review được chặn tự động, không cần cờ tay.

### 3.2 Luồng OAuth (server)

```
[Kết nối Facebook]
  → GET /api/facebook/connect?ws=&hub=
      requireUser + quyền manager trên HUB
      tạo state ngẫu nhiên 32 byte → cookie httpOnly, Secure, SameSite=Lax, 10 phút, gắn {user, ws, hub}
      302 → https://www.facebook.com/<ver>/dialog/oauth?client_id&redirect_uri&state&scope=<cố định>
  → Facebook → GET /api/facebook/callback?code&state
      requireUser; state khớp cookie và cùng user; xóa cookie (dùng một lần)
      kiểm tra lại quyền manager trên HUB
      1. code → user token ngắn hạn          GET /oauth/access_token (client_secret)
      2. ngắn hạn → user token dài hạn       GET /oauth/access_token?grant_type=fb_exchange_token
      3. danh sách Page + page token         GET /me/accounts?fields=id,name,tasks,access_token&limit=100
      3b. kiểm tra user token                GET /debug_token (app token qua header Authorization): đúng app, scope theo Page
      5. lưu phiên chờ (3.3); bỏ user token, không lưu
      302 → /w/<ws>/hubs/<hub>/channels/facebook?session=<id>
```

- Scope cố định: `pages_show_list`, `pages_read_engagement`, `pages_manage_posts`. Không nhận scope từ input.
- Mọi lời gọi Graph chỉ tới `https://graph.facebook.com`:
  - timeout 8 giây, không theo redirect, giới hạn kích thước body (theo kiểu `health.ts`);
  - chỉ trả về mã lỗi cố định, không bao giờ trả thông điệp, URL hay token của Meta;
  - không log URL, token hay code.
- Người dùng bấm "Hủy" trên Facebook, state sai hoặc hết hạn: quay về trang Kênh, báo lỗi chung, không tạo gì.
- `shortcut:` chỉ lấy 100 Page đầu (không phân trang). Nâng cấp khi có người quản lý hơn 100 Page.

### 3.3 Phiên chờ chọn Page (DB, migration mới)

Cần chỗ giữ page token giữa lúc callback và lúc bấm "Thêm vào HUB". Không dùng cookie vì 20 token đã vượt 4 KB.

Bảng `contentpilot_private.facebook_connect_sessions`:

| Cột | Ghi chú |
|---|---|
| `id` | uuid |
| `workspace_id`, `hub_id`, `created_by` | |
| `expires_at` | 30 phút |
| `pages` | jsonb: `[{page_id, name, eligible, reason}]`. Không có token |
| `key_id`, `ciphertext` | các page token, mã hóa bằng `crypto.ts`. AAD có tiền tố riêng `fbconnect\|<ws>\|<hub>\|<session>` để ciphertext này không bao giờ giải mã được như credential của kênh |

- RLS bật, `revoke` khỏi `anon`, `authenticated` và `service_role`. Chỉ truy cập qua RPC `SECURITY DEFINER`
  (thêm vào allowlist của `tests/db/20_content_management.sql`):
  - `create_facebook_connect_session(ws, hub, pages, key_id, ciphertext)`: quyền manager.
  - `read_facebook_connect_session(ws, hub, id)`: chỉ `created_by` đọc được, chưa hết hạn. Trả danh sách Page cùng ciphertext.
  - `consume_facebook_connect_session(ws, hub, id)`: xóa phiên. Gọi sau khi thêm xong hoặc khi hủy.
- Phiên hết hạn được dọn mỗi khi tạo phiên mới (xóa các phiên hết hạn của cùng HUB). Không cần cron.

### 3.4 Kiểm tra quyền tự động

**Lúc kết nối (FB2, đã làm):** gọi `debug_token` **một lần** trên user token dài hạn (app token `<app_id>|<app_secret>` qua header),
thay vì gọi cho từng page token như bản nháp: tổng cộng 4 request dù có bao nhiêu Page. Page được coi là **đủ quyền đăng** khi:
- `is_valid = true` và `app_id` = app của mình (token của app khác bị từ chối);
- `scopes` có `pages_manage_posts`, và nếu có `granular_scopes.target_ids` thì danh sách đó chứa Page ID;
- Page có page token trong `/me/accounts`;
- `tasks` của Page có `CREATE_CONTENT` hoặc `MANAGE`.

**Lúc health check (FB3):** `debug_token` trên chính page token (`is_valid`, `profile_id` = Page ID, `scopes`, `expires_at`).

Thiếu một điều kiện thì ghi lý do theo mã cố định: `token_invalid`, `scope_missing`, `page_task_missing`.

`expires_at = 0` nghĩa là token không hết hạn. Tài liệu Meta nói page token lấy từ user token dài hạn thì không hết hạn.
Điều này **chưa kiểm chứng thực tế** (UNVERIFIED). Lần chạy thật đầu tiên phải xác nhận bằng chính trường này.

### 3.5 "Thêm vào HUB" (Server Action)

Server Action được validate bằng zod (`session` uuid, `pageIds` gồm 1–100 chuỗi `^[0-9]{5,25}$`). Các bước:

1. Đọc phiên, giải mã token, chỉ nhận Page có trong phiên và `eligible = true`.
2. Với mỗi Page:
   - chưa có trong HUB: `create_channel` (tên = tên Page; trùng Page ID thì đã bị ràng buộc `social_channels_target_key` chặn);
   - đã có: dùng lại kênh đó;
   - rồi `saveChannelCredential`. Hàm này mã hóa lại token với AAD của kênh, tức là dùng lại nguyên đường lưu credential CP04;
   - rồi ghi health bằng `record_channel_health` với `publish = 'indicated'`.
3. Gọi `consume_facebook_connect_session`. Trả về số kênh đã thêm, đã cập nhật và đã bỏ qua.

Mọi kênh mới đều tắt gửi (mặc định của DB). Không bật gì tự động.

### 3.6 Bỏ cờ App Review (P4b/P4c), dùng quyền của từng kênh

Hiện tại `guard_channel_enabled` chặn bật kênh Facebook khi workspace chưa có cờ `facebook_app_review`. Migration mới thay đổi
như sau:

- **Guard:** kênh Facebook chỉ bật được khi `publish_permission = 'indicated'` trên chính kênh đó. Mã lỗi đổi thành
  `facebook_publish_unverified` (CP409).
- **`set_route_channel_enabled`:** trả mã mới. **`set_sports_delivery_route`:** auto-pick và anchor tường minh dùng cùng điều kiện mới.
- **Health check Facebook** (`health.ts`): thêm lời gọi `debug_token` (tổng cộng 2 request, vẫn ≤ 3), tính `publishPermission`
  theo 3.4. Nếu không cấu hình App ID/Secret thì giữ `unverified` như hiện nay. Như vậy health check không còn xóa mất
  `indicated`, và token bị Meta thu hồi sẽ rơi về `denied`/`failing`.
- **Bỏ** RPC `get/set_facebook_app_review`, form `FacebookReviewForm`, helper `facebook_review_approved` và các dòng cờ trong
  `pq_config`. Rollback khôi phục lại thân hàm P4c, nhưng không khôi phục các dòng cờ đã xóa.
- **Lock:** khóa advisory `fbreview:<ws>` của P4c không còn cần. Điều kiện mới nằm trên chính dòng kênh, guard đọc dòng đó
  trong cùng câu `UPDATE`.

Lưu ý về độ tin cậy: `record_channel_health` vẫn là RPC mà người có quyền manager gọi được. Một manager cố ý có thể ghi
`indicated` sai. Hậu quả có giới hạn:
- bật gửi vẫn chỉ Owner làm được;
- Meta sẽ từ chối bài đăng, và D3 tự tắt kênh rồi báo Owner.

Mức tin cậy này bằng cờ tay hiện tại (cũng là Owner tự khai). Muốn chặt hơn thì chuyển ghi health sang server-only ở bước sau.

**FB4 (đã siết, Owner GO 2026-12-29):** với kênh Facebook, chỉ **Owner** ghi được `publish_permission = 'indicated'`. Health check
hoặc Connect do HUB manager chạy vẫn ghi health và vẫn hạ được quyền (`denied`/`unverified`). Nhưng nếu kết quả là `indicated` thì
DB giữ nguyên giá trị đang lưu. Lý do không làm "server-only" đúng nghĩa: app gọi DB bằng JWT của chính người dùng (không dùng
service-role), nên DB không phân biệt được lời gọi từ server với lời gọi RPC trực tiếp. Owner, người duy nhất bật được kênh, là gốc
tin cậy. Đây **không** phải "xác minh từ server": Owner gọi thẳng RPC với `indicated` giả vẫn ghi được (rủi ro đã chấp nhận).
Khi đó Meta từ chối bài và D3 tự tắt kênh. Manager vẫn hạ được cả giá trị Owner đã xác nhận (an toàn, nhưng có thể làm gián
đoạn gửi bài cho tới khi Owner kiểm tra lại). Manager bấm "Kết nối Facebook" thì kênh ở trạng thái chưa xác minh, và trang báo
Owner cần bấm "Kiểm tra kết nối". Muốn chặt hơn nữa thì cần principal hoặc secret riêng cho server
(Owner phải tạo thêm tài khoản/env).

### 3.7 Kênh Facebook nhập tay

Form thêm kênh tay (Page ID + dán token) **bỏ lựa chọn Facebook**. Telegram/Discord giữ nguyên. Kênh Facebook đã nhập tay trước
đây vẫn còn. Muốn bật được thì bấm "Kết nối Facebook" để đồng bộ: cùng Page ID nên token được thay và quyền được kiểm.
Health check (3.6) cũng nâng được chúng lên `indicated` nếu token sẵn có đủ quyền.

## 4. Bảo mật (tóm tắt)

- CSRF/OAuth: state dùng một lần, gắn user/ws/hub, cookie httpOnly. Redirect URI cố định từ env, không lấy từ input.
  Đích chuyển hướng sau callback dựng từ id đã kiểm tra (`safeRedirectPath`).
- Bí mật: `FACEBOOK_APP_SECRET` chỉ có trên server. User token không lưu. Page token chỉ lưu dạng mã hóa (phiên chờ, rồi credential kênh).
- Không dùng service-role key. Mọi ghi DB đi qua RPC `SECURITY DEFINER` có kiểm tra quyền rõ ràng.
- Lỗi trả cho người dùng là thông điệp chung. Không trả lỗi DB hay lỗi Meta nguyên văn.
- `src/proxy.ts`: hai route `/api/facebook/*` yêu cầu đăng nhập như các trang khác.
- N-11 (`queue-static-boundary.test.ts`): thêm đúng tên các file mới vào allow-list PHASE7. Không dùng định danh `pq_` trong app.

## 5. Chia PR

| PR | Nội dung | Kiểm tra |
|---|---|---|
| FB1 | Migration: bảng phiên chờ, 3 RPC, rollback + đăng ký vào mọi script rollback và manifest | 99zm-style SQL test: ACL, quyền manager, người khác không đọc được, hết hạn, consume |
| FB2 | Graph client (`src/lib/channels/facebook-connect.ts`), 2 route handler, trang Chọn Fanpage, Server Action, ẩn Facebook trong form tay | unit test với fetch giả: state sai/hết hạn, hủy, thiếu scope, thiếu task, token không hợp lệ, trùng Page, 0 Page; `npm run check` |
| FB3 | Migration đổi guard sang `publish_permission`, bỏ cờ App Review + UI, health check gọi `debug_token`, cập nhật HANDOFF | 99zm: bật bị chặn khi `unverified`, cho phép khi `indicated`, auto-pick/anchor; rollback; race script P4c gỡ khỏi manifest |

Thứ tự FB1 → FB2 → FB3. FB3 phải đi sau FB2, nếu không thì sẽ không có cách nào làm kênh Facebook đủ điều kiện bật.

Ước tính: 2–3 ngày công cho cả ba PR (UNMEASURED).

## 6. Việc Owner làm một lần (ngoài code)

1. Tạo Meta App loại Business trên developers.facebook.com và thêm sản phẩm Facebook Login.
2. Trong Valid OAuth Redirect URIs, thêm `<NEXT_PUBLIC_SITE_URL>/api/facebook/callback`.
3. Nhập `FACEBOOK_APP_ID` và `FACEBOOK_APP_SECRET` vào Vercel (Production + Preview).
4. Để app ở Development. Ai cần dùng thử thì thêm làm Tester trong App Roles.

Khi muốn mở cho người ngoài: nộp App Review cho `pages_manage_posts`, `pages_read_engagement`, `pages_show_list`
(việc riêng, cần Owner GO; Meta cần chính sách quyền riêng tư và URL xóa dữ liệu).

## 7. Điểm chưa chắc (phải kiểm khi làm)

- Page token từ user token dài hạn có `expires_at = 0` hay không (3.4).
- Page thuộc Business Manager có cần thêm `business_management` hay không. Nếu `/me/accounts` thiếu Page thì đây là nghi phạm đầu tiên.
- Tên field `tasks` và các giá trị `CREATE_CONTENT`/`MANAGE` ở Graph version đang dùng.
- Development mode có cho Tester đăng lên Page thật mà không cần App Review hay không. Tài liệu Access Levels nói có (Standard Access).
