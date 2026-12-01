# ContentPilot AI 2.0 — Chiến lược mở rộng (CP00)

Mọi con số dưới đây là **tính toán số học từ giả định ghi rõ** hoặc hằng số trong mã [V]; **không có benchmark đo thật, không có giá thật**. 1/10/90/250/500 kênh là *mục tiêu benchmark*, không phải năng lực được cam kết. Ví dụ "20 story × 90 kênh = 1 800 variant & delivery/ngày" là kịch bản tiềm năng, **không được đảm bảo** (quota, QC, rate-limit, chính sách nền tảng có thể giảm).

## 1. Biến
- `S` = số story được chấp nhận/ngày (ví dụ 20). `C` = số kênh đủ điều kiện được chọn mỗi story. `V = S·C` = variant = delivery tiềm năng/ngày.
- `R = 12` lượt cron/ngày hiện tại (`0 */2 * * *`) [V]. Dung lượng giao hiện có/lượt: `Kcur = 6 × 5 = 30` [V: `DELIVERY_CLAIM_BATCH`, `DELIVERY_MAX_ROUNDS`], tức ≤ `R·Kcur = 360`/ngày cho đường cron.
- Giả định tham số (**[A], phải đo**): `n_b` = số variant mỗi batch; `Tsh` = token prompt chung (facts + profile) mỗi batch; `Tout` = token đầu ra mỗi variant; `p_in`, `p_out` = đơn giá token (**[U], không giả định giá**); `L` = độ trễ một cuộc gọi gửi (đo); `W` = số worker song song.

## 2. Bảng kịch bản (S = 20; tính số học)

| C (kênh) | V = S·C /ngày | Giao/lượt cron (V/12) | So với Kcur=30 | Batch LLM/ngày (⌈C/n_b⌉·S) với n_b=10* |
|---:|---:|---:|---|---:|
| 1 | 20 | ≈1,7 | vừa | 20 |
| 10 | 200 | ≈16,7 | vừa (<30) | 20 |
| 90 | 1 800 | 150 | **vượt 5×** | 180 |
| 250 | 5 000 | ≈416,7 | **vượt ≈13,9×** | 500 |
| 500 | 10 000 | ≈833,3 | **vượt ≈27,8×** | 1 000 |

\* `n_b = 10` chỉ là giá trị minh hoạ để tính bảng, không phải khuyến nghị; kích thước batch thật do ngân sách token & giới hạn ký tự nền tảng (`SYSTEM_ARCHITECTURE.md` §9).
Kết luận số học: kiến trúc claim 30/lượt hiện tại **không** đáp ứng ≥90 kênh với S=20 nếu giữ nhịp 2 giờ; cần worker liên tục/hàng đợi (CP07) và rate-limit theo nền tảng. Rate-limit chính thức của Telegram/Discord/Facebook **chưa được xác minh trong CP00** [U] — phải đọc tài liệu chính thức ở CP04/CP05 trước khi tính thời gian xả hàng thật.

Số worker tối thiểu để xả `V` giao trong cửa sổ `H` giờ nếu không bị rate-limit: `W ≥ ⌈ V·L / (3600·H) ⌉` (L giây/giao; chưa có L đo thật [U]).

## 3. Công thức chi phí (ký hiệu; không điền giá)

```
Cost_day = S·(c_rss + c_score)                      -- thu thập + chấm điểm (hiện đã có trong 1 lời gọi assessment)
         + Σ_batch [ (Tsh + n_b·T_ctx)·p_in + n_b·Tout·p_out ]   -- sinh variant (+ lần regenerate × (1+ρ), ρ = tỉ lệ QC-fail)
         + V·c_deliver                              -- gọi mạng/function/runtime
         + S·c_image_net + c_storage(asset, DB)     -- tải ảnh + lưu trữ; không AI ảnh
c_image_ai = 0 (mục tiêu CR16; đo bằng ai_usage_ledger.image_ai_calls)
```
Với nội dung nhân bản N kênh, số batch ≈ `S·⌈C/n_b⌉` (tăng ~tuyến tính theo C nhưng phần `Tsh` được chia sẻ trong batch — đó là lý do cần batch theo nền tảng); pipeline nhân bản theo kênh sẽ trả `Tsh` C lần (bị loại bỏ bởi DEC-02).
Chi phí AI ghi vào `ai_usage_ledger`; giá trị chưa đo hiển thị "unknown", không điền số.

## 4. Hosting & runtime
- **Control plane:** Vercel (UI, Server Actions) — giữ. **Dữ liệu:** Supabase Postgres/Auth.
- **Worker:** đánh giá 3 phương án (A cron Vercel hiện tại; B worker chạy dài; C hàng đợi/edge của nhà cung cấp dữ liệu) bằng benchmark mock publisher ở CP07/CP10; **không cam kết dịch vụ trả phí**; quyết định cuối cần Owner. Giới hạn đã biết: 180 s/function [V], GitHub Actions job timeout 4 phút [V].
- **Không** nhân bản pipeline theo kênh; worker stateless, scale theo `W`, claim bằng `SKIP LOCKED`.

## 5. Lưu trữ & sự cố storage
- Ảnh base64 trong Postgres (≤2 000 000 ký tự/ảnh) [V]; asset dùng chung giảm còn 1 bản gốc/story (CR15) + derivative theo spec. Ước tính `~ S·size_asset·ngày_giữ` — kích thước thật [U].
- Retention: lịch sử vận hành giữ 30 ngày (`purge_sports_automation_history`) [V]; delivery/attempt cần chính sách riêng (đề xuất ở CP07/CP09), không xoá bằng chứng audit.
- Ràng buộc Functions Storage/bundle: `docs/ops/VERCEL_PREVIEW_BUILD_POLICY.md`; giữ `delivery-worker.ts` không kéo `sharp`/LLM [V].
- Backup/PITR/quota Supabase: [U] — cần xác nhận với Owner trước CP10.

## 6. Mục tiêu nghiệm thu mô phỏng (CP10)
Mỗi mức 1/10/90/250/500: chạy với publisher mock + dữ liệu tổng hợp; báo cáo (đo thật hoặc "chưa đo"): thời gian xả hàng đợi, tỉ lệ job thành công/skip/DLQ, p95 truy vấn danh sách kênh, kích thước DB tăng, token ledger (nếu cho phép gọi AI). Kịch bản lỗi: nền tảng 5xx/429/401 trên một kênh, worker chết giữa lease, stop khẩn cấp, DB failover. Staged rollout: 1 HUB → 1 nhóm nhỏ → mở rộng, mỗi bước có tiêu chí dừng và rollback.
Không đăng hàng loạt thật trong bất kỳ bước benchmark nào.
