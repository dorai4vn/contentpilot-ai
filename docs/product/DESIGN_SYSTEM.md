# ContentPilot AI 2.0 — Design System (Premium Sports SaaS)

Kế thừa **Design System V1.0** đã duyệt (`docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`, ngày 2026-11-27) và token thật trong `src/app/globals.css` [V]. CP00 không đổi giao diện.

## 1. Hướng thị giác
60% Premium SaaS / 40% Sports Editorial; chức năng trước; không neon, glassmorphism, nền sân vận động trang trí. Ảnh bóng đá chỉ ở thẻ bài viết, không làm nền dashboard.

## 2. Token (CP02.2 — Visual Identity Refresh, owner-approved) [V]
Thay bảng V1.0 (xanh lục) bằng bảng cam/charcoal đã duyệt. Mọi màu đi qua biến ngữ nghĩa trong `src/app/globals.css`; không dùng hex rời trong component mới.
| Token | Light | Dark |
|---|---|---|
| background | `#FBF8F5` | `#0F0F11` |
| sidebar / topbar | `#FFFFFF` | `#141517` |
| surface (card) | `#FFFFFF` | `#1B1C1F` |
| border | `#E8DFD6` | `#2C2D30` |
| foreground | `#1F1B16` | `#F4F4F5` |
| muted | `#6B6259` | `#A9AAB0` |
| primary (chữ/icon cam) | `#B83B06` | `#FF7538` |
| primary-strong / accent-fg | `#9A3004` | `#FFAB76` |
| brand (logo, viền nhấn) | `#FF7538` | `#FF7538` |
| action-bg / action-fg (nút đặc) | `#C2410C` / `#FFFFFF` | `#FF7538` / `#1A0F08` |
| accent (nền active ấm) | `#FFEDE0` | `#2A1D15` |
| success (ngữ nghĩa) | `#15803D` | `#4ADE80` |
Hero Overview: gradient ấm nhẹ `--hero-from → --hero-to`. Class Tailwind `indigo-*` của Content Studio cũ được ánh xạ sang dải cam qua `@theme` để giữ nguyên markup. Trạng thái success/warning/danger giữ nghĩa xanh lục/hổ phách/đỏ.

Tương phản đã tính (WCAG, tỉ lệ): Light — primary/surface 5.73, primary/background 5.41, accent-fg/accent 6.59, chữ trắng/action 5.18, muted/background 5.64, success/trắng 5.02. Dark — primary/surface 6.37, primary/background 7.16, accent-fg/accent 8.82, action-fg/action 7.04, muted/surface 7.35, foreground/surface 15.5. Tất cả ≥ 4,5:1.

Phông Inter; Lucide icons; radius 8–14 px; bóng nhẹ `--shadow-card`; chuyển động 150–200 ms, tôn trọng `prefers-reduced-motion`.

### Logo
Biểu tượng đã duyệt: kim cương isometric bo góc, tô cam, nằm trên hai chevron mở hướng xuống xếp chồng. Cùng một biểu tượng ở cả hai theme (`LogoSymbol` trong `app-header.tsx`, `src/app/icon.svg`); chỉ wordmark "ContentPilot AI" đổi màu theo theme. SVG `aria-hidden`, tên truy cập nằm ở wordmark. Không tạo biến thể thương hiệu khác. `src/app/favicon.ico` đã được tạo lại từ đúng `icon.svg` này (không còn icon cũ).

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
