# ContentPilot AI 2.0 — Chiến lược mở rộng (CP00)

Mọi con số dưới đây là **tính toán số học từ giả định ghi rõ** hoặc hằng số trong mã [V]; **không có benchmark đo thật, không có giá thật**. 1/10/90/250/500 kênh là *mục tiêu benchmark*, không phải năng lực được cam kết. Ví dụ "20 story × 90 kênh = 1 800 variant & delivery/ngày" là kịch bản tiềm năng, **không được đảm bảo** (quota, QC, rate-limit, chính sách nền tảng có thể giảm).

## 1. Biến
- `S` = số story được chấp nhận/ngày (ví dụ 20). `C` = số kênh đủ điều kiện được chọn mỗi story. `V = S·C` = variant = delivery tiềm năng/ngày.
- `R = 12` lượt cron/ngày hiện tại (`0 */2 * * *`) [V]. `Kcur = 6 × 5 = 30` [V: `DELIVERY_CLAIM_BATCH`, `DELIVERY_MAX_ROUNDS`] là cận theo vòng lặp **chỉ của `runSportsDelivery` cho đường giao Semi/approved**; tick quét đến hạn gọi `sendApproved` một lần (≤6); Auto dùng `claim_sports_auto_publish` (theo `posts_per_scan`/quota ngày); dispatch sau approval là đường riêng. `R·Kcur = 360`/ngày là **cận lý thuyết lạc quan** cho giao Semi/approved nếu cả 12 tick đều chạy đủ 5 vòng — **không phải số đo, không phải năng lực tổng hợp hay Auto**.
- Giả định tham số (**[A], phải đo**): `n_b` = số variant mỗi batch; `Tsh` = token prompt chung (facts + profile) mỗi batch; `Tout` = token đầu ra mỗi variant; `p_in`, `p_out` = đơn giá token (**[U], không giả định giá**); `L` = độ trễ một cuộc gọi gửi (đo); `W` = số worker song song.

## 2. Bảng kịch bản (S = 20; tính số học)

| C (kênh) | V = S·C /ngày | V/12 (phân đều theo 12 tick, số học) | Số học so với cận Kcur=30 (không phải đo) | Batch LLM/ngày — **cận dưới lý tưởng** S·⌈C/n_b⌉, n_b=10* |
|---:|---:|---:|---|---:|
| 1 | 20 | ≈1,7 | dưới 30 | 20 |
| 10 | 200 | ≈16,7 | dưới 30 | 20 |
| 90 | 1 800 | 150 | lớn hơn 30 (≈5×) về số học | 180 |
| 250 | 5 000 | ≈416,7 | lớn hơn 30 (≈13,9×) về số học | 500 |
| 500 | 10 000 | ≈833,3 | lớn hơn 30 (≈27,8×) về số học | 1 000 |

\* `n_b = 10` chỉ minh hoạ, không phải khuyến nghị. Cột batch là **cận dưới lý tưởng** giả định *một nhóm đồng nhất* (cùng nền tảng/profile/prompt). Công thức thực: `Batches/ngày = Σ_story Σ_p ⌈C_p / n_p⌉`, p chạy trên các nhóm (nền tảng × profile revision) với `C_p` kênh và `n_p` cỡ batch của nhóm đó; mỗi nhóm có prompt/ngữ cảnh/đầu ra khác nhau (Tsh_p, Tout_p) và chịu QC/regenerate (hệ số `1+ρ_p`), nên số batch và token thực **lớn hơn** cận dưới và phải đo.
Kết luận: số học cho thấy V lớn hơn nhiều so với cận 30 của riêng đường Semi/approved; chưa có benchmark nên **không kết luận** về năng lực thực. Hướng thiết kế: worker liên tục/hàng đợi (CP07) và rate-limit theo nền tảng, quyết định sau khi đo. Rate-limit/chính sách chính thức của Telegram/Discord/Facebook **chưa được xác minh trong CP00** [U]: phiên CP00 không có truy cập mạng để xác minh nguồn chính thức; việc xác minh **được hoãn sang CP04 (API/quyền/health-check) và CP05 (chính sách nội dung)**, trước khi tính thời gian xả hàng thật. Không dùng con số nền tảng nào từ trí nhớ.

Số worker tối thiểu để xả `V` giao trong cửa sổ `H` giờ nếu không bị rate-limit: `W ≥ ⌈ V·L / (3600·H) ⌉` (L giây/giao; chưa có L đo thật [U]).

## 3. Công thức chi phí (ký hiệu; không điền giá)

```
Cost_day = S·(c_rss + c_score)                      -- thu thập + chấm điểm (hiện đã có trong 1 lời gọi assessment)
         + Σ_batch [ (Tsh + n_b·T_ctx)·p_in + n_b·Tout·p_out ]   -- sinh variant (+ lần regenerate × (1+ρ), ρ = tỉ lệ QC-fail)
         + V·c_deliver                              -- gọi mạng/function/runtime
         + S·c_image_net + c_storage(asset, DB)     -- tải ảnh + lưu trữ; không AI ảnh
c_image_ai = 0 (mục tiêu CR16; đo bằng ai_usage_ledger.image_ai_calls)
```
Ghi chú: `Σ_batch` chạy trên mọi batch thực `Σ_story Σ_p ⌈C_p/n_p⌉`, mỗi batch dùng `Tsh_p`, `T_ctx_p`, `Tout_p` riêng; không điền đơn giá `p_in/p_out` (chưa biết).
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

## 5b. Chỉ số benchmark & đề xuất mục tiêu (chưa đo)
| Chỉ số | Đề xuất mục tiêu (cần Owner duyệt, **không phải cam kết**) | Hiện tại |
|---|---|---|
| Thời gian xả hàng đợi V job (mock publisher) | đặt theo cửa sổ H do Owner chọn; công thức `W ≥ ⌈V·L/(3600·H)⌉` | Unknown (chưa đo L) |
| Tỉ lệ job succeeded/skipped/DLQ | báo cáo thực, không đặt ngưỡng đẹp trước | Unknown |
| p95 truy vấn danh sách kênh/delivery (có phân trang) | ngưỡng đặt sau lần đo đầu ở CP02/CP10 | Unknown |
| Token/variant, tỉ lệ regenerate ρ | đo thật khi Owner cho phép gọi AI | Unknown |
| Tăng kích thước DB/ngày | đo | Unknown |
| Lần gửi trùng sau chaos (ambiguous/lease chết) | mục tiêu đề xuất = 0 trong test mô phỏng | Unknown |
Quy tắc: số liệu chưa đo hiển thị "chưa đo", không điền ước lượng như thể là kết quả.

## 6. Mục tiêu nghiệm thu mô phỏng (CP10)
Mỗi mức 1/10/90/250/500: chạy với publisher mock + dữ liệu tổng hợp; báo cáo (đo thật hoặc "chưa đo"): thời gian xả hàng đợi, tỉ lệ job thành công/skip/DLQ, p95 truy vấn danh sách kênh, kích thước DB tăng, token ledger (nếu cho phép gọi AI). Kịch bản lỗi: nền tảng 5xx/429/401 trên một kênh, worker chết giữa lease, stop khẩn cấp, DB failover. Staged rollout: 1 HUB → 1 nhóm nhỏ → mở rộng, mỗi bước có tiêu chí dừng và rollback.
Không đăng hàng loạt thật trong bất kỳ bước benchmark nào.
