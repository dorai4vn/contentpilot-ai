# CP01 — Unified Control Center (báo cáo)

Baseline: `main` 4150dcc. Nhánh: `claude/issue-65-20261201-2000`. Phạm vi: Issue #65 A–E. Chưa merge/deploy; Owner duyệt chỉ cho phần triển khai.

## Đã làm
**A — Landing/Auth/workspace**
- Landing và header đổi tên **ContentPilot AI** (dùng lại BrandMark cũ).
- `/dashboard` là resolver (`src/lib/workspaces/entry.ts`): 1 workspace → vào thẳng `/w/{id}`; 0 → màn tạo; N → vào workspace mặc định hợp lệ, nếu không có thì hiện danh sách chọn. Mặc định lưu bằng cookie httpOnly `cp_default_workspace` (không đổi schema); mỗi lần vào đều kiểm membership bằng truy vấn RLS trực tiếp, cookie hỏng/bị thu hồi bị bỏ qua. Deep link `?next=` vẫn qua `safeRedirectPath`.
- Rollback/cờ: `CONTROL_CENTER_ENTRY=off` (env) hoặc `/dashboard?all=1` giữ danh sách `/dashboard` cũ. Đặt biến này trên Vercel là việc của Owner (tôi không đổi cấu hình).

**B — Shell**: sidebar 232px; Overview, Social Automation › Football HUB (Newsroom, Chờ duyệt, Auto Post), Content Studio (Nội dung, AI Agent), Settings. Social Channels / Content Profiles / Publishing Queue / Analytics chỉ là chữ “Sắp có” không click được (ẩn trên mobile). Header có tên workspace, theme control, tài khoản; không có thông báo/badge live giả. Mobile dùng thanh điều hướng cuộn ngang sẵn có (không phải drawer). Analytics FN12 vẫn nằm trong trang Auto Post.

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
