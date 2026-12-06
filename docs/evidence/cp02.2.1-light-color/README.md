# CP02.2.1 — Light Mode Color Refinement

Base: main c2d455af. Chỉ sửa `src/app/globals.css` (token Light + vài override scope `html:not(.dark)`). Dark không đổi (mọi token Light đều bị `html.dark` ghi đè; token mới `--headline` ở Dark = `#ff7538` = giá trị `--primary` cũ).

## Token Light (trước → sau)
| Token | Trước | Sau |
|---|---|---|
| background | #fbf8f5 | #f8f9fb |
| foreground | #1f1b16 | #171a21 |
| border | #e8dfd6 | #e3e6eb |
| muted | #6b6259 | #5b6472 |
| primary (text) | #b83b06 | #c74a00 |
| primary-strong / accent-fg | #9a3004 | #b34000 |
| accent | #ffede0 | #ffeee3 |
| action-bg / hover | #c2410c / #a8370a (chữ trắng) | #f97316 / #ea580c (chữ #1f1b16) |
| headline (mới) | — (dùng primary) | #e0580c |
| hero-from | #ffe9da | #ffeadb |
| selection (mới) | rgb(255 117 56/.25) | #ffe5d4 |

## Contrast tính toán (WCAG, script công thức sRGB)
- #c74a00: 4.76 trên trắng, 4.52 trên #f8f9fb (text thường ≥4.5 ✔)
- #b34000 trên accent #ffeee3: 5.09 ✔; trên trắng 5.75
- #e0580c headline lớn: 3.24 trên hero-from, 3.58 trên #f8f9fb (≥3 ✔)
- #5b6472 muted: 5.68 trên #f8f9fb, 5.14 trên hero ✔
- Nút #f97316 + chữ #1f1b16: 6.11 ✔; hover #ea580c: 4.81 ✔
- Candidate #C74A00 trên accent #ffe5d4 chỉ 3.95 → không dùng cho chữ trên nền selected; dùng #b34000.
- Viền control (input/select) Light: trước #e3e6eb (1.25:1) → token mới `--control-border: #858e9c` = 3.31:1 trên trắng, 3.14:1 trên #f8f9fb (đo computed: rgb(133,142,156)). Chỉ áp dụng `html:not(.dark)`; viền card/hero/divider vẫn decorative; Dark không đổi.

## Bằng chứng thực tế (local Supabase + 2 bản build: main c2d455a vs nhánh này)
- `shots/` : ảnh before/after Overview Light + Dark ở 1280/768/390, 5 trang đại diện (Light 1280) và `measurements.json` (computed style, contrast, overflow).
- Dark computed styles (body, hero gradient, headline, brand, nav active, sidebar, viền input) **giống hệt** baseline ở cả 3 độ rộng (`darkDiff` = identical; loại trừ logo vì logo là thay đổi được duyệt).
- Không có horizontal overflow: Overview 3 độ rộng x 2 theme + 5 trang Light 1280, cả before lẫn after.
- Gradient hero Light: linear-gradient(120deg, #ffeadb, #fffaf6 70%) — đo thực tế.
- Favicon: 2 thẻ `<link rel=icon>` với hash mới (favicon.ico + icon.svg) — không còn asset cũ.
- `npm run check`: lint 0 lỗi (1 warning có sẵn ở tests/e2e/rss-sources.cjs), 1573 test pass / 2 skipped, build OK.
- E2E local (smoke, entry-routing, content, newsroom): tất cả pass.

## Final QC (run 47661306377, từ head f9ff60b)
- Môi trường: Docker Supabase local dùng 1 lần + `next start` (env Sports News cố định như scripts/e2e-local.sh) + Playwright cài tạm ở /tmp (không đổi package.json).
- E2E (exit 0, số dòng `ok`): smoke 13, entry-routing 32, content 57, newsroom 24, agent-ui 45, approval-ui 57, bulk-approval 44, profiles 22, automation-qa 65, rss-sources 76, rss-source-management 39 — 0 FAIL. (Lần đầu automation-qa/rss-* fail vì app chưa set SPORTS_NEWS_* — lỗi môi trường, đã chạy lại đúng env.)
- Đo computed trong trình duyệt trên /login (Light & Dark × 1280/768/390), đợi transition 400ms: không overflow ngang; focus-visible outline = --primary (Light rgb(199,74,0), Dark rgb(255,117,56)) cho a/input/button.
- **Lỗi tìm thấy & sửa (Light-only):** nút submit ngoài `.football-shell` (login/signup) hover `indigo-500` #f0642a + chữ trắng = 3.20:1 (<4.5). Thêm rule `html:not(.dark) .hover:bg-indigo-500:hover:not(:is(.football-shell *))` → #a8370a (6.53:1 với chữ trắng). Dark đo lại: hover vẫn rgb(240,100,42), không đổi. Rest #c2410c/trắng 5.18:1. Disabled giữ opacity-60 (trạng thái vô hiệu, miễn trừ WCAG).
- Favicon: trình duyệt chọn `/favicon.ico?favicon.<hash>.ico` (48x48) và `/icon.svg?icon.<hash>.svg`; cả hai HTTP 200, icon.svg không còn `<rect>`/nền tối; canvas alpha 4 góc = 0 cho cả icon.svg (32px) và favicon.ico (48px), ~45% pixel opaque.
- `npm run check`: exit 0, 1573 pass / 2 skipped, build OK.
- `npm run test:db`: **exit 3, KHÔNG liên quan diff**: tests/db/20_content_management.sql:395 mong SQLSTATE 23503 nhưng Postgres 17.12 của Supabase CLI trả 23001 (RESTRICT). Không có file SQL/migration nào trong PR này đổi; chưa sửa/nới test (ngoài phạm vi, cần owner quyết định).

## Chưa đo được / còn lại
- Screenshot before/after đã có từ checkpoint trước; lượt này không chụp thêm (chỉ đo computed).
- Hover/focus/disabled chỉ đo trên nút submit của /login; các nút trong `.football-shell` dùng token (6.11 / 4.81) chưa đo computed.
- Chưa có độc lập review; Draft giữ nguyên.

## Logo & favicon (xem docs/evidence/cp02.2.1-logo/)
Hình học chuẩn duy nhất `src/lib/brand/logo-geometry.json` → `<LogoSymbol/>`, `src/app/icon.svg`, `src/app/favicon.ico` (16/32/48, sinh bằng `node scripts/generate-brand-assets.mjs`). Ba lớp đặc rộng (kim cương + 2 dải chevron dày), bỏ rect charcoal, nền trong suốt (test kiểm alpha=0 ở 4 góc mọi kích thước). Header mark 26 → 34px, không overflow ở 390px. Ảnh so sánh trên nền trắng/tối/xanh/vàng: `logo-before-after.png`.
