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
- KHÔNG đạt: viền input #e3e6eb trên trắng chỉ 1.25:1 (viền decorative như cũ, chưa nâng lên 3:1 — ngoài phạm vi token này, cần owner quyết định).

## Chưa thực hiện (chưa có bằng chứng)
Ảnh before/after 1280/768/390, so sánh Dark computed style và E2E chưa chạy trong runner này (cần app đăng nhập + Supabase). Không tuyên bố PASS cho các mục đó.
