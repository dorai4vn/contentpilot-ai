# CP01 — Unified Control Center (báo cáo)

Baseline: `main` 4150dcc. Nhánh: `claude/issue-65-20261201-2000`. Phạm vi: Issue #65 A–E. Chưa merge/deploy; Owner duyệt chỉ cho phần triển khai.

## Đã làm
**A — Landing/Auth/workspace**
- Landing và header đổi tên **ContentPilot AI** (dùng lại BrandMark cũ).
- `/dashboard` là resolver (`src/lib/workspaces/entry.ts`): 1 workspace → vào thẳng `/w/{id}`; 0 → màn tạo; N → vào workspace mặc định hợp lệ, nếu không có thì hiện danh sách chọn. Mặc định lưu bằng cookie httpOnly `cp_default_workspace` (không đổi schema); mỗi lần vào đều kiểm membership bằng truy vấn RLS trực tiếp, cookie hỏng/bị thu hồi bị bỏ qua. Deep link `?next=` vẫn qua `safeRedirectPath`.
- Rollback/cờ: xem mục R1-QC07 bên dưới (phạm vi đã mở rộng sang toàn bộ shell + Overview).

**B — Shell**: sidebar 232px; Overview, Social Automation › Football HUB (Newsroom, Chờ duyệt, Auto Post), Content Studio (Nội dung, AI Agent), Settings. Social Channels / Content Profiles / Publishing Queue / Analytics chỉ là chữ “Sắp có” không click được (ẩn trên mobile). Header có tên workspace, theme control, tài khoản; không có thông báo/badge live giả. Mobile: xem R1-QC05 (drawer truy cập được; bản đầu tiên chỉ là thanh cuộn ngang). Analytics FN12 vẫn nằm trong trang Auto Post.

**C — Overview** (`/w/{id}`, chỉ đọc, không form/toggle chế độ): 4 KPI — Tin thu thập (đếm `sports_news_items` từ 00:00 Dubai), Chờ duyệt (`countPublishRequests.pending`), Đã xuất bản (`confirmed_today` của monitor FN12), Lỗi xuất bản (`failed` của ngày Dubai hôm nay trong analytics FN12). Dữ liệu thiếu/lỗi đọc/chưa cấu hình = “—/Chưa có dữ liệu”, không bao giờ là 0. Live Monitor thật (stage + nguồn RSS từ `get_sports_automation_monitor`), Trạng thái hệ thống (chế độ, lượt quét gần nhất, số nguồn RSS cấu hình), Hoạt động gần đây, Cần xử lý (link duyệt/lỗi). Không có % tiến độ, ETA, biểu đồ, xu hướng, trạng thái kênh. Số 38/12/24/0 không xuất hiện trong code. Truy vấn có số lượng cố định (Promise.all), không N+1. Không hiển thị trạng thái image gate/Emergency Stop vì Overview không xác minh riêng chúng (hiển thị ở Auto Post).

**D**: dùng token sẵn có + biến CSS cho Light/Dark; focus ring; không import ONNX/SigLIP/libvips (import-boundary test xanh).

## Kiểm thử thực tế
- `npm run check` (lint + typecheck + 1409 unit test + build): **đạt** (Node 24.x). Lint: 0 cảnh báo mới.
- Test mới: resolver 0/1/N, default bị thu hồi, redirect độc hại, workspace không được phép (`entry.test.ts`); KPI unknown≠0, múi giờ Dubai, action items (`overview-model.test.ts`); render Overview/nav (`overview.test.tsx`, `workspace-nav.test.tsx`).
- `football-shell.test.tsx`: tách phần assert của Overview cũ (điểm 8.6 trên trang tổng quan, nay không còn hiển thị) sang `overview.test.tsx`; phần Newsroom giữ nguyên.
- **Không chạy được / chưa chạy:** `npm run test:db` — chạy đến `tests/db/20_content_management.sql:395` thì dừng do assertion mong SQLSTATE 23503 nhưng Postgres runner trả 23001 (khác phiên bản PG, không liên quan thay đổi này vì không có migration); các test sau đó chưa chạy. E2E Playwright Chromium/Firefox/WebKit và ảnh chụp Light/Dark/mobile (1440/1280/390): **chưa chạy** (môi trường không có browser và Supabase cục bộ). Hồi quy FN12 chạy qua unit test hiện có (worker, RSS, Auto/Semi/Off, approval, image gate, import boundary — đều xanh); chưa có e2e trình duyệt.
- Không đụng workflow, migration, worker/cron/publisher, credential; không RSS thật, không gửi social, không gọi AI trả phí.

## Việc còn lại / blocker
- QC độc lập bắt buộc: xác minh diff, CI thật, ảnh chụp và nguồn dữ liệu trước khi Owner duyệt merge.
- Cần chạy e2e + chụp ảnh 3 trình duyệt trên môi trường có Supabase (CI/preview do Owner cho phép).
- E2E hiện có (`smoke`, `content`…) giả định đăng nhập → `/dashboard`; với tài khoản đã có 1 workspace nay sẽ tới `/w/{id}` (tài khoản mới 0 workspace vẫn ở `/dashboard`). Chưa chạy để xác nhận.


---

# CP01-R1 — Logic & UX Remediation (Branch Recovery)

## Bằng chứng phục hồi nhánh
- Nhánh gốc `claude/issue-65-20261201-2000` giữ nguyên làm checkpoint (không force-push/xoá), head thực tế = `702e514ad7b8dcff3a6cdb044a7019defb49603a`.
- Nhánh mới của phiên này `claude/issue-65-20261202-1957` được fast-forward từ `main` 4150dcc lên đúng 702e514 (`git merge --ff-only`), rồi commit R1 chồng lên. `git merge-base --is-ancestor 702e514… HEAD` = đạt (trước khi sửa). Kiểm lại sau push: xem mục “SHA” ở comment Issue.
- Commit `a79a59c` **không truy cập được** (`git cat-file`: không có object; GitHub API: “No commit found”). Vì vậy QC01–QC07 được **cài lại** từ đầu trên 702e514.
- Không có PR CP01 nào khác đang mở (chỉ PR #40 không liên quan). Không có agent khác trên cùng task.

## Trước → Sau
| QC | Trước (702e514) | Sau (R1) |
|---|---|---|
| QC01 | Đọc mode lỗi/giá trị lạ → mặc định `"off"`, trông như “Đã tắt”; poll dựa trên mode giả | `parseMode` chỉ nhận off/semi/auto, còn lại = `null` (không xác định). Monitor hiển thị “Chưa xác định chế độ” + cảnh báo; “Đã tắt” chỉ khi mode đọc được = off. Trạng thái tách biệt: `unconfigured` / `mode-unknown` / `error` / `no-data` / `stale` / `running` / `off`. Chỉ tự làm mới khi mode ≠ off (xác nhận); nhãn “không tự làm mới” chỉ hiện khi Off thật |
| QC02 | “Không có mục nào cần xử lý” khi thiếu dữ liệu một nguồn | `buildActionPanel`: `clear` chỉ khi mọi nguồn liên quan **biết và = 0**; còn lại `partial`/`unknown` + cảnh báo “Dữ liệu chưa đầy đủ”, vẫn liệt kê mục đã biết. Auto chưa cấu hình → failed/uncertain không liên quan (không tính unknown) |
| QC03 | “Nguồn RSS cấu hình: N” luôn hiện kể cả chưa cấu hình | Kiểm tra mã nguồn: worker đọc danh mục tĩnh `sportsFeeds` (src/lib/sports-news/sources.ts), không có cấu hình feed theo workspace trong DB. Chỉ hiện khi target FN12 được xác minh; nhãn “Danh mục nguồn RSS của worker: N nguồn (cố định trong mã)”; thêm “nguồn đọc được ở lượt quét gần nhất x/y” từ run thật; chưa cấu hình → “Chưa cấu hình” |
| QC04 | Nhãn KPI mơ hồ; `accepted_count=null` hiện “0 bài hợp lệ” | Audit RPC (`20261130210000/210100`): `confirmed_today`/`days[].failed` đếm **deliveries** của bảng `sports_auto_publish_deliveries` (chỉ Auto, gồm cả cửa sổ tạm cũ), cửa sổ ngày Dubai (`started_at at time zone 'Asia/Dubai'`). Nhãn KPI ghi rõ “chỉ chế độ Auto, chưa gồm Semi”, đơn vị deliveries, cửa sổ; “Lỗi” không gồm “chưa rõ kết quả” (nằm ở Cần xử lý). `accepted=null` → “chưa ghi nhận số bài”. **Gap tài liệu:** không có nguồn đọc hiện có đáng tin cho số bài Semi *đã gửi* (Semi dùng `content_publish_requests`, trạng thái approved ≠ đã giao), nên không thêm chỉ số Semi/tổng hợp; cần quyết định riêng nếu muốn. Chờ duyệt = `status=pending AND expires_at > now` (đã xác minh trong `withFilter`) |
| QC05 | Mobile: thanh ngang | Drawer (`workspace-nav.tsx`): nút Menu `aria-expanded/aria-controls`, `role=dialog aria-modal` khi mở, focus vào drawer, khoá Tab (`trapIndex`), Escape, backdrop, đóng khi điều hướng/bấm link, khoá scroll body, trả focus về nút, `aria-current` route hiện tại, `prefers-reduced-motion`. Chỉ ≤767px; desktop giữ sidebar cố định 248px |
| QC06 | E2E giả định đăng nhập/tạo workspace ở `/dashboard` | Helper `tests/e2e/lib/workspace.cjs` (`LANDING`, `createFirstWorkspace`); cập nhật smoke/content/agent-ui/approval-ui/bulk-approval/profiles (đích đến sau login = `/dashboard` hoặc `/w/{id}`; tạo workspace đầu tiên vào thẳng `/w/{id}`; picker qua `?all=1`). Không bỏ/nới assertion nghiệp vụ. Thêm `tests/e2e/entry-routing.cjs` (0/1/N, default hợp lệ, default bị thu hồi, cookie giả/hỏng, picker, deep link, `next=` độc hại, cô lập tenant/role, drawer). Thêm vào `scripts/e2e-local.sh` và `npm run test:e2e:entry` |
| QC07 | Cờ chỉ ảnh hưởng `/dashboard`; shell + Overview mới vẫn bật | `CONTROL_CENTER_ENTRY=off` nay khôi phục **toàn bộ**: `/dashboard` hiện danh sách cũ; `layout.tsx` render shell cũ (nhãn “Tổng quan/Luồng tin/Trợ lý AI”, nhóm “Bóng đá”, không drawer/“Sắp có”, header không có workspace); `page.tsx` render Overview cũ nguyên văn (`data-testid=legacy-overview`, không gọi `loadOverview`). Đọc ở thời điểm request (trang dynamic) nên chỉ cần đổi biến môi trường + redeploy theo quy trình của Owner (tôi không đổi cấu hình thật). Test: `rollback.test.tsx`, `workspace-nav.test.tsx` |

**Kế hoạch revert chính xác nếu cần:** (1) nhanh, không đổi code: đặt `CONTROL_CENTER_ENTRY=off` trên Vercel (Owner) + redeploy → hành vi trước CP01 cho entry/shell/Overview; (2) đầy đủ: `git revert` commit R1 rồi commit CP01 (702e514) của PR (hoặc revert PR merge). Landing đổi tên “ContentPilot AI” là chuỗi văn bản, chỉ revert được bằng (2). Route/RPC/approval/mode/image gate/Auto Post/analytics FN12 không bị sửa nên không cần rollback dữ liệu.

## Kết quả kiểm thử thực tế (R1)
- `npm run check` (lint + typecheck + vitest + build, Node v24.22.3): **đạt** — 79 file test đạt, 2 skipped; **1427 test đạt**, 2 skipped (tăng từ 1409; các skipped có sẵn từ trước). Lint không cảnh báo mới; build thành công.
- Test mới/đổi: `overview-model.test.ts` (tổ hợp 2×2×2 nguồn pending/failed/uncertain, `parseMode` giá trị lạ), `overview.test.tsx` (unknown ≠ Off, Off xác nhận, đọc lỗi, no-data, stale, running, chưa cấu hình, RSS scope, accepted null, nhãn KPI, panel hành động clear/partial/unknown), `workspace-nav.test.tsx` (drawer markup, `trapIndex`, legacy), `rollback.test.tsx` (cờ off/on, không gọi `loadOverview` khi off). Không yếu hoá/xoá test cũ; test cũ vẫn xanh.
- Hồi quy FN12 (worker, RSS, Auto/Semi/Off, exact-version approval, Emergency Stop, image evidence, Live Monitor, import boundary) nằm trong cùng 1427 test và đạt; không file FN12 nào bị sửa.
- **KHÔNG chạy được:** Playwright E2E (smoke, entry-routing và các suite khác) — môi trường này không cài `playwright`, không có Supabase/Docker cục bộ; chỉ chạy `node --check` cú pháp trên mọi file e2e (đạt). `npm run test:db`: không chạy ở R1 (không đổi DB; QC08 baseline lỗi 23503/23001 thuộc R2). Ảnh chụp Light/Dark/mobile 1440/1280/390 và Chromium/Firefox/WebKit: chưa có (R2/R3). **Không** tuyên bố E2E/drawer đã pass trên trình duyệt; hành vi drawer mới được xác minh ở mức markup/logic thuần (unit) và script e2e chưa chạy.
- Không đụng workflow, migration, worker/cron/publisher, credential; không RSS thật, không gửi social, không gọi AI trả phí, không deploy.

## Danh sách file R1
`CP01_REPORT.md`, `package.json` (script `test:e2e:entry`), `scripts/e2e-local.sh`, `src/app/globals.css`, `src/app/w/[workspaceId]/layout.tsx`, `src/app/w/[workspaceId]/page.tsx`, `src/app/w/_components/operations-overview.tsx`, `src/app/w/_components/workspace-nav.tsx`, `src/app/w/_components/workspace-nav.test.tsx`, `src/app/w/_lib/overview.ts`, `src/app/w/overview.test.tsx`, `src/app/w/rollback.test.tsx` (mới), `src/lib/sports-news/overview-model.ts`, `src/lib/sports-news/overview-model.test.ts`, `tests/e2e/{smoke,content,agent-ui,approval-ui,bulk-approval,profiles}.cjs`, `tests/e2e/entry-routing.cjs` (mới), `tests/e2e/lib/workspace.cjs` (mới).

## Còn lại / blocker
- Chưa chạy E2E trình duyệt, chưa có screenshot (R2/R3); QC08 (baseline DB) chưa xử lý.
- Số liệu Semi “đã gửi” chưa có nguồn đáng tin → Overview chỉ nêu KPI Auto và ghi rõ (cần quyết định Owner nếu muốn bổ sung).
- Quá trình QC độc lập (ChatGPT) bắt buộc trước R2/R3 và trước khi Owner duyệt merge.

---

# R2 — Database & Browser E2E (thực tế)

**Nhánh/SHA:** làm trên `claude/issue-65-20261202-2134` (fast-forward từ `1f7825f`, hậu duệ của `702e514`; không force-push). PR #66 vẫn là Draft duy nhất; session này chỉ được push nhánh `-2134`, **không** push vào nhánh `-1957` của PR #66 → Owner/reviewer quyết định cách đưa commit vào PR #66. Không tạo PR mới.

## R2-A — Múi giờ / timestamp (đã sửa)
- Guard đặt ở ranh giới đọc CP01 (`overview-model.ts`: `guardAnalytics`, `guardMonitor`, `dubaiTodayRow`; gọi trong `loadOverview` và `buildKpis`), **không** đổi parser FN12 dùng chung (`monitor-view.ts`).
- Analytics bị từ chối (→ unknown/null) khi `time_zone` ≠ `Asia/Dubai` hoặc thiếu, `server_now` không parse được, `day` sai định dạng. Monitor bị từ chối khi `server_now` hỏng hoặc `confirmed_today` âm/NaN.
- KPI "Lỗi xuất bản" **và** panel "Cần xử lý" cùng dùng `dubaiTodayRow` → cùng thành unknown; mục pending đã biết vẫn giữ, trạng thái `partial`/`unknown`, không bao giờ `clear`.
- Provenance `confirmed_today` (SQL `get_sports_automation_monitor`): đếm giao dịch Auto `state='succeeded'` theo **ngày Dubai của `started_at`** (không phải thời điểm hoàn tất); chỉ Auto, không gồm Semi. RPC analytics sinh đủ mọi ngày (`generate_series`) nên thiếu dòng hôm nay = bất thường = unknown, 0 hợp lệ vẫn là 0.
- Test mới (4): sai/thiếu timezone, timestamp/day hỏng, `confirmed_today` âm/NaN, ranh giới nửa đêm Dubai 19:59:59Z/20:00:00Z, 0 hợp lệ vs unknown.

## R2-B — DB baseline vs candidate (PostgreSQL 17.12, `postgres:17` docker, DB sạch mỗi lần)
- `bash scripts/test-db.sh` trên **candidate**: exit 0, "Database tests passed", 854 dòng `ok`.
- Trên **baseline `4150dcc`** (worktree, container sạch): exit 0, 854 dòng `ok`; so sánh danh sách `ok` (bỏ phần chi tiết lỗi) **giống hệt** (`diff` rỗng).
- `tests/db/20_content_management.sql:395` trả `23503` trên cả hai (khớp kỳ vọng). Không có diff nào trong `supabase/` và `tests/db/` giữa main và candidate. **Không** truy cập được log runner PG cũ nên không kết luận nguyên nhân của `23001` trước đó; ở môi trường PG 17.12 đồng nhất, không tái hiện lỗi 23001 ở cả baseline lẫn candidate. (Dòng `not ok` duy nhất trong log là tên test "bytes mutated after attestation => not ok", kết quả `ok`.)
- Migration chỉ áp dụng vào container Postgres dùng-một-lần và Supabase local; không động tới live/Production.

## R2-C — Trình duyệt (Supabase local qua Docker, `scripts/e2e-local.sh`, chỉ localhost)
- Chromium 1.63: `smoke` đạt (13 ok); `entry-routing` đạt (32 ok: 0/1/N, default hợp lệ, default bị thu hồi, default giả, cookie sai định dạng, cách ly tenant, deep link, 4 redirect độc hại, drawer mobile 390px: mở/đóng, aria-expanded, scroll lock, focus vào/trả về, trap Tab, Escape, backdrop, đóng khi điều hướng, aria-current, không tràn ngang).
- `content`, `agent-ui`, `approval-ui`, `bulk-approval`, `profiles`: đều đạt (Chromium).
- **Firefox:** `entry-routing` đạt (32 ok). **WebKit: BLOCKED** — tải được binary nhưng host thiếu thư viện hệ thống (libgtk-4, libgraphene, libevent, libopus, gstreamer…), không có sudo/apt → không chạy được. Các suite khác hard-code Chromium nên chỉ `entry-routing` có `BROWSER=`.
- `automation-qa`: **1 FAIL: "default mode shown is Off"** — selector `section[aria-label="Chế độ Auto Post"] h2:text-is("Off")` không còn tồn tại; file test và trang automation **không đổi** so với main (`git grep` trên `4150dcc` có selector này) nên đây là lỗi **có sẵn từ trước**, không phải do CP01. Chưa sửa (ngoài phạm vi, tránh đoán selector); chạy lần 2 trên DB đã có dữ liệu cố định cho kết quả vô nghĩa (suite không idempotent) nên không dùng. Cần quyết định/QC.
- Sửa lỗi test hợp lệ trong `entry-routing.cjs` (không nới assertion): (1) fixture thu hồi membership vi phạm trigger "workspace phải còn owner" → thêm owner thứ hai trước khi xoá, dùng workspace đó làm tenant khác cho case default giả; (2) `login()` chờ đúng URL đích (deep link không khớp regex LANDING); (3) kiểm tra "drawer đóng" dùng `waitFor hidden` (transition visibility 200ms) thay vì lấy mẫu tức thời; (4) chờ redirect/`load` ổn định (Firefox `NS_BINDING_ABORTED`).
- `npm run check` (Node v24.22.3): đạt — 79 file đạt/2 skipped, **1431 test đạt**/2 skipped (tăng 4 test R2-A).

## Blocker R2 còn lại
WebKit (thiếu thư viện hệ thống); `automation-qa` selector cũ (có sẵn từ trước); `smoke`/suite khác chỉ Chromium; chưa có screenshot (R3); chưa kiểm chứng CI trên SHA mới (chưa chạy CI cho nhánh này). Không có thay đổi workflow/migration/worker/publisher.

## Final QC (session `claude/issue-65-20261203-2012`, fast-forward từ `26cb661`, hậu duệ của `702e514`)
- **automation-qa "default mode shown is Off":** tái hiện trên **baseline sạch `4150dcc`** (worktree, `supabase db reset --local` trước khi chạy): cùng 1 FAIL → lỗi có sẵn, không do CP01 (trang automation không đổi so với main). Nguyên nhân: section `aria-label="Chế độ Auto Post"` không còn; chế độ cấu hình hiển thị trong Live Monitor ("Chế độ cấu hình" = "Off"). Đã sửa **chỉ selector** trong `tests/e2e/automation-qa.cjs` sang `[data-testid="live-monitor"] … strong:text-is("Off")`; vẫn khẳng định trạng thái Off thực tế (assertion "Off radio preselected" giữ nguyên).
- **Chromium (Supabase local, DB reset sạch):** cả 8 suite đạt (smoke, entry-routing, content, agent-ui, approval-ui, bulk-approval, profiles, automation-qa). **Firefox:** entry-routing đạt. **WebKit: BLOCKED** — binary tải được nhưng host thiếu thư viện hệ thống (cần `sudo playwright install-deps`); không cài đặc quyền.
- Playwright cài ngoài repo (`/tmp/pw`, `NODE_PATH`), không đổi package.json/workflow.
- **Screenshot thật (Chromium local):** `docs/product/cp01-screenshots/` — overview 1440/1280/390 × light/dark, drawer 390 × light/dark. Đo: overflow ngang = 0 ở cả 6 tổ hợp; sidebar desktop 232px; drawer: body `overflow:hidden` khi mở, Escape trả focus về nút "Menu", overflow 0. Workspace chụp là workspace mới chưa cấu hình Auto Post nên KPI hiển thị "Chưa có dữ liệu"/"Chưa cấu hình" (unknown ≠ 0), "Chờ duyệt = 0" là dữ liệu thật.
- Quan sát (chưa sửa, ngoài phạm vi): khi Auto Post chưa cấu hình, panel "Cần xử lý" hiện "không có mục nào cần xử lý (mọi nguồn đã đọc được và bằng 0)" — đúng theo nguồn pending đã đọc, nhưng reviewer có thể cân nhắc thêm ghi chú "Auto Post chưa cấu hình".
- `npm run check` (Node v24.22.3) trên cây trước commit test/docs: đạt, 1431 test đạt/2 skipped (79 file). Import boundary & FN12 regression: nằm trong suite unit này (đạt) + e2e ở trên.
- Chưa làm: WebKit; kiểm tra tương phản tự động (axe) chưa chạy; chỉ kiểm tra thủ công qua ảnh.
