# ContentPilot AI 2.0 — Design System (Premium Sports SaaS)

Kế thừa **Design System V1.0** đã duyệt (`docs/FOOTBALL_NEWS_PRODUCT_DIRECTION.md`, ngày 2026-11-27) và token thật trong `src/app/globals.css` [V]. CP00 không đổi giao diện.

## 1. Hướng thị giác
60% Premium SaaS / 40% Sports Editorial; chức năng trước; không neon, glassmorphism, nền sân vận động trang trí. Ảnh bóng đá chỉ ở thẻ bài viết, không làm nền dashboard.

## 2. Token hiện có [V]
| Token | Light | Dark |
|---|---|---|
| background | `#F1F5F4` | `#101820` |
| surface | `#FFFFFF` | `#1B2632` |
| foreground | `#152B27` | `#F1F5F9` |
| primary | `#087F5B` | `#34D399` |
| accent | `#D6F5E5` | `#193D34` |
| border | `#D7E3DE` | `#354655` |
| muted | `#526963` | `#BCCBD5` |
Phông Inter; Lucide icons; radius 8–12 px; bóng `--shadow-card/--shadow-raised`; chuyển động 150–200 ms, tôn trọng `prefers-reduced-motion`.
Mọi token mới (trạng thái success/warning/danger/info, màu biểu đồ) phải khai báo thành biến ngữ nghĩa cho cả Light và Dark và **kiểm tra tương phản WCAG AA** (≥4,5:1 chữ thường, ≥3:1 thành phần UI lớn/biểu đồ) trước khi dùng — chưa có bảng tương phản đã đo cho token mới trong CP00 [U].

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
