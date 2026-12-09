# ContentPilot AI 2.0 — Design System (Premium Sports SaaS)

Kế thừa **Design System V1.0** đã duyệt (`docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`, ngày 2026-11-27) và token thật trong `src/app/globals.css` [V]. CP00 không đổi giao diện.

## 1. Hướng thị giác
60% Premium SaaS / 40% Sports Editorial; chức năng trước; không neon, glassmorphism, nền sân vận động trang trí. Ảnh bóng đá chỉ ở thẻ bài viết, không làm nền dashboard.

## 2. Token (UI-Blue — Blue refresh, owner-approved) [V]
Thay dải cam của CP02.2 bằng xanh dương cho mọi vai trò tương tác (nút, liên kết, mục đang chọn, focus). Bề mặt Light/Dark giữ nguyên; logo chuyển sang xanh dương (xem Logo). Mọi màu đi qua biến ngữ nghĩa trong `src/app/globals.css`; không dùng hex rời trong component mới.
| Token | Light | Dark |
|---|---|---|
| background | `#F8F9FB` | `#0F0F11` |
| sidebar / topbar | `#FFFFFF` | `#141517` |
| surface (card) | `#FFFFFF` | `#1B1C1F` |
| border | `#E3E6EB` | `#2C2D30` |
| foreground | `#171A21` | `#F4F4F5` |
| muted | `#5B6472` | `#A9AAB0` |
| primary (chữ/icon xanh) | `#1D4ED8` | `#60A5FA` |
| primary-strong / accent-fg | `#1E40AF` / `#1D4ED8` | `#93C5FD` |
| brand (vạch nhấn, focus) | `#2563EB` | `#60A5FA` |
| action-bg / hover / nhấn / action-fg (nút đặc) | `#2563EB` / `#1D4ED8` / `#1E40AF` / `#FFFFFF` | `#60A5FA` / `#93C5FD` / `#3B82F6` / `#0B1A33` |
| accent (nền mục đang chọn) | `#EAF1FE` | `#172A4D` |
| success (ngữ nghĩa) | `#15803D` | `#4ADE80` |
Class Tailwind `indigo-*` của Content Studio cũ được ánh xạ sang dải xanh dương qua `@theme` để giữ nguyên markup (`indigo-500` là sắc hover/ring, đủ 6,7:1 với chữ trắng).

Tương phản (WCAG, tỉ lệ): Light — primary/surface 6.70, primary/background 6.36, chữ trắng/action 5.17, chữ trắng/hover 6.70, chữ trắng/nhấn 8.72, accent-fg/accent 5.91. Dark — primary/surface 6.70, action-fg/action 6.83, action-fg/nhấn 4.72, accent-fg/accent 7.90. Badge: violet 6.48 (Light) / 7.88 (Dark), xanh lá 8.22 (Dark). Nút đỏ: chữ trắng/`#DC2626` 4.83, chữ tối/`#F87171` 6.62. Tất cả ≥ 4,5:1.

### Màu trạng thái (UI-Blue)
Xanh dương chỉ dành cho hành động và mục đang chọn; trạng thái dùng màu riêng, luôn kèm chữ (và chấm tròn ở badge bài viết), không chỉ dựa vào màu.
| Ý nghĩa | Dùng cho | Light (nền / chữ) | Dark (nền / chữ) |
|---|---|---|---|
| Trung tính | Bản nháp, Đã hủy, Hết hạn | slate-100 / slate-700 | `#263645` / muted |
| Hổ phách | Chờ duyệt, Đang gửi, cảnh báo | amber-50 / amber-800 | `#3A301C` / `#FBD38D` |
| Tím | Sẵn sàng (đã lên lịch) | violet-50 / violet-700 | `#2A2250` / `#C4B5FD` |
| Xanh lá | Đã xuất bản, Đã phê duyệt, Đã gửi | emerald-50 / emerald-700 | `#12301D` / `#4ADE80` |
| Đỏ | Từ chối, Gửi thất bại, lỗi | red-50 / red-700 | `#42272D` / `#FCA5A5` |

Phông Inter; Lucide icons; radius 8–14 px; bóng nhẹ `--shadow-card`; chuyển động 150–200 ms, tôn trọng `prefers-reduced-motion`.

### Logo
Biểu tượng đã duyệt: kim cương isometric bo góc, tô xanh dương `#3B82F6` (UI-Blue; trước đó cam `#FF7538`; tương phản đồ họa ≥ 3:1 trên cả nền sáng và tối), nằm trên hai chevron mở hướng xuống xếp chồng. Cùng một biểu tượng ở cả hai theme (`LogoSymbol` trong `app-header.tsx`, `src/app/icon.svg`); chỉ wordmark "ContentPilot AI" đổi màu theo theme. SVG `aria-hidden`, tên truy cập nằm ở wordmark. Không tạo biến thể thương hiệu khác. `src/app/favicon.ico` đã được tạo lại từ đúng `icon.svg` này (không còn icon cũ).

### Phạm vi CP02.2
Chỉ giao diện: không có tìm kiếm/health giả, không Create HUB / Social Channels (thuộc CP03/04).

## 3. Cấu trúc điều hướng 2.0
Sidebar (CP01/CP03), giữ nhãn **Auto Post** đã được Owner duyệt:
```
Overview                       (toàn cục)
Social Automation
  └ Football HUB
      ├ Newsroom               (CP02)
      ├ Chờ duyệt
      ├ Auto Post              (Auto/Semi/Off — FN12)
      ├ Social Channels        (CP04)
      ├ Content Profiles       (CP05)
      ├ Publishing Queue       (CP07)
      └ Analytics              (CP09)
Content Studio                 (toàn cục, đóng băng, giữ nguyên)
Settings                       (toàn cục; quản lý HUB — CP03)
```
Mục chưa có milestone triển khai không hiển thị số liệu giả: ẩn hoặc trạng thái "Chưa có dữ liệu"/"Sắp có", không placeholder KPI. AI Agent giữ nguyên là điều hướng phụ (đóng băng). Chọn HUB: ghi nhớ mặc định hợp lệ phía server.

## 4. Thành phần
### Nút (UI-Blue) — `buttonClass` trong `src/app/w/_components/ui.tsx`
| Biến thể | Dùng cho | Ghi chú |
|---|---|---|
| `primary` | Lưu, Xác nhận, Duyệt | Một nút chính mỗi màn hình/hộp thoại |
| `secondary` | Hủy, Xem chi tiết | Viền xám |
| `ghost` | Để sau, Bỏ qua, Bỏ lọc | Chữ xanh, không viền |
| `warning` | Lưu trữ (đảo ngược được nhưng có hệ quả) | Hổ phách |
| `danger` | Từ chối, Thu hồi | Viền đỏ nhạt, chữ đỏ |
| `dangerSolid` / `.football-stop` | Xóa vĩnh viễn, Dừng khẩn cấp | Nền đỏ; luôn qua hộp xác nhận |
Trạng thái: hover, nhấn (`active:`), focus bàn phím (outline 2px màu primary), vô hiệu hóa (mờ 60%, con trỏ cấm), đang xử lý (`SubmitButton`: vòng xoay + nhãn "Đang …", `aria-busy`). Trong hộp xác nhận, nút xếp bên phải, nút chính ở ngoài cùng.

Thẻ bài viết (thumbnail thật, điểm + bằng chứng, trạng thái xuất bản); bảng kênh có phân trang server, bộ lọc, thao tác hàng loạt có xác nhận; badge trạng thái (enabled/disabled/health/unknown); hộp thoại xác nhận cho thao tác nguy hiểm (bật Auto, Emergency Stop) hiển thị phạm vi (HUB/nhóm/kênh); trạng thái loading/empty/error cho mọi danh sách.

## 5. Quy tắc dữ liệu
Không KPI bịa; số liệu từ RPC/DB thật; thiếu dữ liệu hiển thị "Chưa có dữ liệu" (unknown) khác với `0`; thời gian theo Asia/Dubai kèm nhãn múi giờ.

## 6. Responsive & truy cập
Desktop-first, mobile đầy đủ luồng (bảng → thẻ xếp chồng); điều hướng bàn phím, focus ring rõ, nhãn ARIA cho biểu đồ/bảng, không chỉ dựa vào màu; Light/Dark/System có bộ chọn hiển thị, lưu bền, không flash/hydration mismatch (`theme-control.tsx` [V]). Biểu đồ chỉ khi hữu ích (xem skill biểu đồ nội bộ khi triển khai).

## 7. Kiểm chứng giao diện (CP01+)
Chụp Light/Dark × desktop/mobile cho từng màn hình; kiểm tương phản; e2e `tests/e2e`; không tuyên bố hoàn thành khi chưa kiểm cả hai theme.

## 8. CP02.2 — bằng chứng kiểm chứng (remediation)
- **Favicon**: `src/app/favicon.ico` được tạo lại (16/32/48px) từ đúng `src/app/icon.svg` đã duyệt, không còn icon cũ.
- **Tablet 768–899px**: header không còn tràn ngang (chip email chỉ hiện từ `lg`); đã đo overflow = 0 ở 1280/768/390 × Light/Dark × 8 trang.
- **Focus**: selector focus toàn cục gồm cả `select`, `input` (trừ checkbox/radio) và `textarea` (trước đây bộ chọn Giao diện dùng outline mặc định của trình duyệt).
- **Tương phản (token, WCAG AA)**: Light — foreground/nền 16.2:1, muted/nền 5.6:1, primary/surface 5.7:1, nút 5.2:1, accent-fg/accent 6.6:1; Dark — foreground/nền 17.4:1, muted/nền 8.3:1, primary/surface 6.4:1, nút 7.0:1, accent-fg/accent 8.8:1.
- **Font**: Inter được tải (3 face loaded), áp cho body/button/input.
- **Theme**: Sáng/Tối/Hệ thống lưu bền sau reload và điều hướng; chế độ Hệ thống theo đổi OS trực tiếp.
- **Ảnh**: `docs/product/cp02.2-screenshots/` (Overview dark mobile, Overview light tablet, Studio dark mobile, Auto Post light desktop, Newsroom tablet dark, …). Log E2E: `e2e-run-fresh-db.log`.
- **Lỗi đã biết, có sẵn ở baseline `main` c366304**: `tests/e2e/rss-sources.cjs` — 3 assertion chiều cao hàng Dedup Log (reason cell 55px so với ngưỡng ≤40/≤48). Baseline cho kết quả giống hệt (55/37/55/55/74/55), không phải regression CP02.2; assertion không bị nới lỏng.

## 9. UI-Blue — Blue refresh: bằng chứng kiểm chứng
- **Phạm vi**: chỉ đổi màu (token, trạng thái, nút) — bố cục, dữ liệu, auth, agent không đổi. Logo đổi sang xanh dương `#3B82F6`; `icon.svg` và `favicon.ico` tạo lại bằng `node scripts/generate-brand-assets.mjs`.
- **Ảnh** (1440×900, Light/Dark, Supabase cục bộ, workspace trống): `docs/product/ui-blue-screenshots/`.
- **Kiểm thử**: `npm run check` đạt; E2E cục bộ `smoke`, `approval-ui`, `content`, `bulk-approval` đạt (assertion màu `--accent` Dark trong `bulk-approval.cjs` cập nhật từ `#2a1d15` sang `#172a4d`).

## 10. ModuleHeader — quy ước header module (CP05 UX hotfix)
Một component duy nhất `src/app/w/_components/module-header.tsx` cho mọi module của workspace; CSS `.module-*` trong `globals.css` chỉ dùng token ngữ nghĩa (Blue, Inter, Lucide), không palette/logo/dependency mới.
- **Cấu trúc**: breadcrumb (`nav[aria-label="Đường dẫn"]`, mục cuối `aria-current="page"`) → hàng [ô icon 40px (36px mobile) + **một H1** 24px/650 (22px mobile) + badge | slot `actions`] → mô tả ngắn 14px → `help` (thẻ `<details>` thu gọn cho lưu ý khả năng/cảnh báo an toàn, vẫn nằm trong DOM). Tab/hành động nội dung đặt dưới header. Khoảng cách dọc 24px giữa các khối qua `.module-page` (rộng tối đa 1100px, cùng gutter của `.football-main`).
- **Breadcrumb**: module thuộc HUB dùng `hubModuleCrumbs()` → `Social Automation › <HUB> › <Module>`, tên HUB qua `hubDisplayName` (Football HUB cho HUB gốc); không còn dòng "HUB: …" riêng. Module toàn cục dùng `globalModuleCrumbs()` → `<Workspace> › <Module>`, không giả HUB. Không còn eyebrow lặp.
- **Tên module = nhãn sidebar**: Newsroom, Auto Post, Bài chờ duyệt, Quản lý kênh, Hồ sơ nội dung, Cài đặt.
- **Mô tả ngắn**; ghi chú dài (khả năng gửi hiện tại chỉ Telegram, quy tắc phê duyệt, đổi tên workspace…) nằm trong `help` thu gọn — không bị xóa.

### Kiểm kê header (module đang hoạt động)
| Trang | Trước | Sau |
|---|---|---|
| Newsroom (`/news`, 2 tab) | `football-page-header`, h1 34px, không icon/breadcrumb | ModuleHeader, breadcrumb toàn cục |
| Auto Post | eyebrow "Social Automation" + h1 34px | ModuleHeader (bỏ eyebrow); nhánh chưa cấu hình RSS cũng dùng header |
| Bài chờ duyệt | `PageHeader` "Phê duyệt xuất bản" + breadcrumb "Bảng điều khiển" | ModuleHeader "Bài chờ duyệt" (khớp sidebar); quy tắc 7 ngày vào `help` |
| Quản lý kênh | `PageHeader` "Kênh của HUB" + 2 dòng phụ | ModuleHeader "Quản lý kênh", breadcrumb HUB, ghi chú Telegram trong `help` |
| Hồ sơ nội dung | "Content Profiles" + 2 dòng phụ + thẻ giải thích lớn | ModuleHeader "Hồ sơ nội dung"; panel thu gọn (xem dưới) |
| Trang HUB | `PageHeader` | ModuleHeader (breadcrumb `Social Automation › HUB`) |
| Cài đặt | `PageHeader` | ModuleHeader toàn cục |
| Studio (đóng băng) | `PageHeader` + Breadcrumbs | ModuleHeader — **chỉ phần trình bày**; tiêu đề, testid, breadcrumb và logic giữ nguyên |
| AI Agent (đóng băng) | `PageHeader` + Breadcrumbs | như Studio; tiêu đề "Trợ lý AI", mô tả/cảnh báo an toàn giữ nguyên |

**Ngoại lệ có chủ đích**: (1) Overview giữ hero thương hiệu CP02.2 (h1 "Your content. Your control." + tiền tố sr-only, được test và e2e khóa) và nhánh rollback `CONTROL_CENTER_ENTRY=off` giữ nguyên; (2) Studio/Agent không đổi tên theo sidebar ("Nội dung"/"AI Agent") vì đóng băng; (3) trang chi tiết (`p/[projectId]`, `posts/[postId]`, `approvals/[requestId]`), Dashboard và Account dùng `PageHeader`/`Breadcrumbs` cũ, chưa thuộc phạm vi hotfix.

### Hồ sơ nội dung — rút gọn
Tab phạm vi + danh sách/quản lý hồ sơ là nội dung chính. Hai panel `<details>` thu gọn mặc định ở cuối trang: **Cài đặt nâng cao** (giải thích biên tập vs hệ thống + công tắc Owner với xác nhận tường minh; summary luôn hiển thị trạng thái hiện tại) và **Quy tắc hệ thống** (tóm tắt: số quy tắc khóa + số mục [U]; khi mở: nhóm Telegram/Discord/Facebook Page/Bảo vệ nội bộ, tóm tắt tiếng Việt, liên kết nguồn chính thức, huy hiệu [U] chỉ ở mục chưa xác minh). Nhãn tiếng Việt chỉ là lớp trình bày (`SYSTEM_RULE_VI`); danh mục quy tắc, phiên bản và hash chính sách không đổi.

### Kiểm chứng
Unit: `module-header.test.tsx`, `profiles/page.test.tsx`, `channels/page.test.tsx`. E2E `tests/e2e/content-profiles.cjs`: panel thu gọn/mở bằng bàn phím, công tắc Owner chỉ thao tác được khi mở, và đo (desktop 1280 / tablet 820 / mobile 390) cỡ chữ/độ đậm H1, ô icon, gutter, breadcrumb, không dòng HUB trùng, không tràn ngang trên Hồ sơ nội dung, Quản lý kênh, Cài đặt, Bài chờ duyệt, Trang HUB.
