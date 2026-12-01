**Thông tin về webapp ContentPilot AI**

ContentPilot AI là ứng dụng quản lý nội dung tích hợp AI Agent, cho phép người dùng đăng nhập, quản lý dự án và bài viết trong workspace, giao nhiệm vụ thao tác dữ liệu thật cho AI và kiểm soát hành động xuất bản bằng cơ chế Human Approval (con người phê duyệt).
Trạng thái (**lịch sử học thuật**): M1–M4 là phạm vi bài tập Capstone, đã được triển khai và kiểm thử trên Production tại thời điểm nộp bài (xem mục 4, ghi chú lịch sử). M5 (khung đồ án "Publisher" Telegram/Discord/Facebook/Instagram) **không nằm trong bài nộp M1–M4**; phần xuất bản ngoài hiện có trong `main` đến từ Football News Control Center FN01–FN12 (adapter Telegram/Discord/Facebook trong `src/lib/publishing/adapters/social.ts`), không phải một M5 hoàn chỉnh. Xem phần tiếp theo.

Football News Control Center (tin bóng đá từ RSS, chấm điểm, chống trùng sự kiện, chế độ tự động Off/Semi/Auto, bằng chứng ảnh, Automation Live Monitor) là hướng phát triển chính của sản phẩm. **Trạng thái đã mã hóa trong `main` (base CP00 `456d618`, FN12 — PR #58):** worker RSS, chấm điểm `sports-v2`, chống trùng ngữ nghĩa (FN05), ba chế độ Off/Semi/Auto (FN08), cadence cấu hình được (FN09), retention lịch sử (FN10), gate bằng chứng ảnh RSS (FN11/IPL) và Live Monitor + analytics (FN12). Báo cáo Owner ghi FN12 **Production READY**; trạng thái migration/ENV/mode trên Production hiện tại là **không thể xác minh từ repository** và README này không khẳng định từng migration. Thiếu cấu hình thì mặc định **Off**; **Semi** yêu cầu Human Approval đúng phiên bản; **Auto** (FN08, bền vững, không hết hạn cho tới khi đổi chế độ) gửi bản đạt điều kiện không cần duyệt thủ công nhưng chỉ tới **một đích Telegram** và chịu hạn mức ngày/lượt quét; cửa sổ Auto tạm thời có thời hạn (`ends_at`) chỉ là cơ chế cũ (legacy). Mọi chế độ đều bị chặn khi Off/Emergency Stop. Phân biệt: *kiểm chứng lúc phát hành FN12* là báo cáo lịch sử của Owner [H]; *trạng thái Production hiện tại* **chưa được xác minh** trong repo này. Vẫn chưa có kiểm chứng giấy phép ảnh hay fact-check độc lập (ngoài phạm vi).

**ContentPilot AI 2.0 — One RSS Story. N Channels. N Complete Posts. Fully Automated.** Lộ trình CP00–CP10 đã được Owner duyệt (chỉ là hướng phát triển, **chưa triển khai**; CP00 chỉ là tài liệu): xem [`docs/product/`](docs/product/).

- Ứng dụng trực tuyến: https://contentpilot-social.vercel.app
- Mã nguồn: https://github.com/dorai4vn/contentpilot-ai
- Công nghệ: Next.js 16 (App Router, TypeScript, Tailwind CSS 4), Supabase (PostgreSQL, Authentication, Row Level Security), Vercel, Vitest và GitHub Actions.
- 
**1. Mục tiêu dự án**
  
ContentPilot AI minh họa cách xây dựng một ứng dụng AI Agent không chỉ trả lời hội thoại mà còn có thể thao tác với dữ liệu thực trong hệ thống. Các thao tác quan trọng được bảo vệ bằng xác thực người dùng, phân quyền theo workspace và quy trình yêu cầu phê duyệt.

**2. Tiến độ triển khai**
  
Giai đoạn	Chức năng	Trạng thái
- M1: Nền tảng	Đăng nhập/đăng ký, workspace, PostgreSQL, phân quyền RLS, API kiểm tra hệ thống	✅ Hoàn thành
- M2: Quản lý nội dung	Quản lý dự án, bài viết và các phiên bản nội dung	✅ Hoàn thành
- M3: AI Agent	AI đọc, tạo và cập nhật dữ liệu thật; ghi nhật ký hoạt động	✅ Hoàn thành
- M4: Human Approval	Tạo yêu cầu xuất bản, phê duyệt bởi Owner/Admin, chặn AI tự duyệt, ghi nhận kết quả	✅ Hoàn thành, đã kiểm thử trên Production
- M5: Xuất bản ra nền tảng ngoài (khung đồ án)	Telegram/Discord/Facebook/Instagram Publisher	📌 Ngoài phạm vi bài Capstone 2 (lịch sử); một phần khả năng xuất bản Telegram/Discord/Facebook đã có trong `main` qua FN (không phải M5 hoàn chỉnh; Instagram chưa có)
- Football News Control Center FN01–FN12 (RSS thể thao, chấm điểm, Off/Semi/Auto, Live Monitor)	Có trong `main` (FN12, PR #58); Owner báo Production READY cho FN12; chưa có xác nhận độc lập trong repo về từng lần gửi ngoài thật	✅ Đã merge; trạng thái Production = theo báo cáo Owner
- ContentPilot AI 2.0 (CP00–CP10)	Reset sản phẩm & kiến trúc đa kênh: CP00 docs, CP01 Control Center, CP02 Newsroom, CP03 HUB, CP04 Kênh & nhóm, CP05 Profile, CP06 Variant & ảnh dùng chung, CP07 Queue & worker, CP08 Auto Post đa kênh, CP09 Analytics, CP10 Scale/Hardening	📌 Lộ trình đã duyệt, chưa triển khai (CP00 chỉ tài liệu)
- FN05: Khử trùng sự kiện theo ngữ nghĩa	Danh tính sự kiện, bằng chứng, chỉ duyệt thủ công cho ca không chắc chắn	✅ Đã merge và triển khai (Owner xác nhận); ⏳ chưa có bằng chứng kiểm chứng trên bài báo thật


**3. Các chức năng chính**

3.1. Xác thực và workspace
- Đăng ký, đăng nhập, đăng xuất qua Supabase Auth.
- Mỗi người dùng làm việc trong workspace và được phân quyền Owner, Admin hoặc Member.
- PostgreSQL và Row Level Security (RLS) giới hạn truy cập dữ liệu theo quyền thành viên.
- Tài khoản không có quyền không được xem hoặc thao tác dữ liệu của workspace khác.

3.2. Quản lý nội dung
- Tạo và quản lý dự án nội dung.
- Tạo, xem và chỉnh sửa bài viết.
- Lưu các phiên bản nội dung và theo dõi lịch sử thay đổi.

3.3. AI Agent thao tác dữ liệu thật
- AI Agent có khả năng thực hiện các thao tác với dữ liệu ứng dụng:
- Nhóm thao tác	Ý nghĩa	Ví dụ kiểm thử
- READ	Đọc dữ liệu được phép truy cập	Yêu cầu AI liệt kê dự án hoặc bài viết hiện có
- CREATE	Tạo bản ghi trong database	Yêu cầu AI tạo bài viết nháp mới
- UPDATE	Cập nhật bản ghi có sẵn	Yêu cầu AI sửa nội dung một bài viết


Các thao tác được thực hiện thông qua backend và cơ chế phân quyền của ứng dụng, không chỉ là nội dung trả lời giả lập. Hoạt động của Agent được ghi nhật ký để có thể kiểm tra.

**4. Human Approval — Phê duyệt trước khi xuất bản**

Quy trình:
- Người dùng hoặc AI Agent tạo yêu cầu xuất bản cho bài viết.
- Yêu cầu ở trạng thái Pending; bài viết chưa được xuất bản.
- Owner/Admin xem nội dung và chủ động Approve hoặc Reject.
- Với điểm xuất bản Internal, khi được phê duyệt, hệ thống ghi nhận bài viết đã xuất bản và tạo kết quả giao nội dung tương ứng.

**5. Log và history để kiểm tra.**

Giới hạn quan trọng: AI Agent được phép đề xuất hoặc tạo yêu cầu xuất bản, nhưng không được tự phê duyệt (vẫn đúng). *Lịch sử:* phạm vi M1–M4 khi nộp bài chỉ xuất bản nội bộ. *Hiện tại trong `main`:* Football News Control Center có adapter Telegram/Discord/Facebook; chế độ Semi gửi qua Human Approval đúng phiên bản + đích; chế độ Auto là ngoại lệ có chủ đích đã được Owner duyệt (FN08), mặc định Off (xem mục 10).

**4. Kết quả kiểm thử Production (ghi chú lịch sử — M1–M4 tại thời điểm nộp bài; không phải xác minh của hiện tại)**

Các bước sau đã được thực hiện trên website thật vào thời điểm đó:
- ✅ Triển khai đủ bốn migration của M4 và xác minh các bảng/ràng buộc cần thiết.
- ✅ Vercel Production triển khai thành công; đăng nhập hoạt động.
- ✅ Tạo yêu cầu xuất bản và thấy trạng thái Pending.
- ✅ Owner phê duyệt; yêu cầu chuyển Approved, bài viết chuyển Published.
- ✅ Bản ghi giao nội dung có trạng thái Succeeded; có sự kiện audit.
- ✅ AI Agent tự tạo được yêu cầu xuất bản Pending.
- ✅ Thử yêu cầu AI tự phê duyệt: hệ thống chặn thành công.
Đây là kết quả kiểm thử đã thực hiện cho bản triển khai hiện tại; không phải cam kết mọi tình huống hay mọi tài khoản đều đã được kiểm thử.

**5. Hướng dẫn thầy Phong đẹp trai check in webapp**

Bước 1 — Truy cập ứng dụng: Vào trình duyệt mở https://contentpilot-social.vercel.app

Bước 2 — Đăng nhập: sử dụng tài khoản demo do người nộp bài cung cấp riêng. Không đưa mật khẩu, API key hoặc token vào README công khai. Nếu được phép tự đăng ký, có thể tạo tài khoản mới; tài khoản mới không mặc nhiên có quyền vào workspace demo.

Bước 3 — Kiểm tra dữ liệu: mở workspace, xem dự án và các bài viết.

Bước 4 — Thử AI Agent: lần lượt yêu cầu Agent liệt kê bài viết (READ), tạo bản nháp (CREATE) và cập nhật bản nháp đó (UPDATE). Kiểm tra dữ liệu thay đổi thực tế sau khi tải lại trang.

Bước 5 — Thử Human Approval: yêu cầu Agent tạo yêu cầu xuất bản cho một bản nháp, xác nhận trạng thái Pending. Thử yêu cầu Agent tự phê duyệt để quan sát cơ chế từ chối.

Bước 6 — Duyệt bằng con người: đăng nhập tài khoản Owner/Admin được cấp quyền, mở yêu cầu đang chờ và bấm Approve. Xác nhận bài viết được xuất bản nội bộ và sự kiện được ghi nhận.
Lưu ý: Quyền Owner/Admin là bắt buộc để duyệt yêu cầu. Nên chuẩn bị tài khoản demo có sẵn workspace, ít nhất một bài viết nháp và quyền phù hợp. Không dùng dữ liệu cá nhân hay kênh xuất bản thật để demo.

**6. Kiến trúc và bảo mật**

Người dùng / AI Agent
         │
         ▼
Next.js (giao diện + server actions/API)
         │
         ▼
Supabase Auth + PostgreSQL + RLS
         │
         ├── Workspace / Projects / Posts / Versions
         ├── Agent Actions (nhật ký thao tác)
         └── Publish Requests (Pending)
                      │
                      ▼
               Owner/Admin duyệt
                      │
                      ▼
             Internal Delivery + Audit
Nguyên tắc bảo mật: xác thực người dùng ở backend; RLS theo workspace; các hành động nhạy cảm được kiểm soát bằng quyền Owner/Admin; AI không thể vượt qua bước phê duyệt; không lưu Supabase service-role key trong mã nguồn hoặc README.

**7. Chạy ứng dụng ở môi trường phát triển**

Yêu cầu: Node.js 24.x (`engines` trong `package.json`, xem `.nvmrc`), npm và dự án Supabase (hoặc Docker để dùng Supabase Local).
npm install
cp .env.example .env.local

Điền các biến môi trường phù hợp trong .env.local
npm run dev

Mở http://localhost:3000. Để dựng schema database, áp dụng các file SQL trong supabase/migrations/ theo thứ tự tên file trên database thử nghiệm. Không chạy migration tùy tiện trên Production.

Các biến môi trường cần thiết và cách cấu hình chi tiết được mô tả trong .env.example và mã nguồn. Không commit .env.local hay secret lên GitHub.

**8. Kiểm thử và chất lượng**

Lệnh	Mục đích
- npm run lint	Kiểm tra quy tắc ESLint
- npm run typecheck	Kiểm tra kiểu TypeScript
- npm test	Chạy unit test
- npm run build	Build bản Production
- npm run check	Chạy bộ kiểm tra tổng hợp
- npm run test:db	Kiểm tra migration và bảo mật database trên môi trường thử nghiệm
- BASE_URL=... npm run test:e2e	Kiểm thử giao diện theo cấu hình của dự án


Workflow CI được lưu trong .github/workflows/. Cần cấu hình môi trường thử nghiệm và các biến phù hợp trước khi chạy các bài kiểm thử tích hợp.

**9. Triển khai**

Ứng dụng được triển khai bằng Vercel và sử dụng Supabase làm backend xác thực và database. Theo ghi nhận lịch sử, Production đã có M1–M4; FN12 được Owner báo Production READY; trạng thái Production hiện tại (migration, ENV, chế độ) **chưa được xác minh** từ repository.
- Website: https://contentpilot-social.vercel.app
- API kiểm tra hệ thống: https://contentpilot-social.vercel.app/api/health
- GitHub: https://github.com/dorai4vn/contentpilot-ai

**10. Hướng phát triển tiếp theo**
Tính năng thử nghiệm RSS thể thao và xuất bản sau khi duyệt được mô tả trong [Tin thể thao từ RSS](docs/architecture/sports-news.md). Tóm tắt theo code hiện tại (chưa phải kết quả Production):

- Mỗi lượt chỉ xét bài xuất bản cùng ngày Asia/Dubai (bài có timestamp tương lai bị loại); mốc 48 giờ chỉ dùng làm lịch sử chống trùng.
- Điểm 0–10 theo barem `sports-v2` mặc định 30/25/25/20 (độ phổ biến / tầm quan trọng / độ mới / engagement), ngưỡng mặc định 8, cấu hình riêng theo workspace/dự án; quyết định cũ không bị chấm lại âm thầm khi đổi cấu hình.
- Mỗi lượt quét chọn tối đa số bài phân biệt cấu hình được (Posts per Scan mặc định 2, 1–10; `SPORTS_NEWS_OUTPUT_PER_SCAN = 2`; ngân sách ứng viên đánh giá `SPORTS_NEWS_DRAFT_CALL_BUDGET = 10` tách riêng); hạn mức ngày (Asia/Dubai) cấu hình được, mặc định 20 (1–120); chu kỳ quét 2–24 giờ. Xem `docs/ops/auto-post-cadence.md`.
- Giới hạn hiện tại (đã kiểm chứng trong mã): một workspace/dự án cho mỗi deployment worker, tối đa 12 token kênh trong ENV (`SPORTS_NEWS_SOCIAL_TOKENS`), Auto Post chỉ một đích Telegram. Đa kênh là mục tiêu CP04–CP08, **chưa có**. Năng lực giao tối đa theo mã chỉ là cận lý thuyết (xem `docs/product/SCALING_STRATEGY.md`), không phải số đo.
- Ba chế độ theo dự án: **Off** (mặc định khi thiếu cấu hình, dừng khẩn cấp → Off), **Semi** (tự động đến bản nháp, duyệt đúng phiên bản trước khi gửi), **Auto** (FN08 bền vững: không hết hạn, hiệu lực đến khi đổi chế độ hoặc dừng khẩn cấp; cửa sổ tạm thời có `ends_at` là cơ chế legacy tách biệt; tin `unresolved_identity`/`uncertain_facts`/`follow_up`/`reconsidered` không cần duyệt thủ công, bản trùng đã xác nhận vẫn bị chặn).
- Chế độ test có giới hạn riêng và không bao giờ vào Auto.
- Chưa có xác nhận độc lập về việc gửi thật ra kênh ngoài hay kiểm chứng giấy phép ảnh; module kiểm chứng giấy phép ảnh và kiểm chứng sự thật của tin nằm ngoài phạm vi.

Tài liệu định hướng 2.0 (CP00): [Yêu cầu sản phẩm](docs/product/PRODUCT_REQUIREMENTS.md) · [Roadmap CP00–CP10](docs/product/PRODUCT_ROADMAP.md) · [Kiến trúc](docs/product/SYSTEM_ARCHITECTURE.md) · [Design System](docs/product/DESIGN_SYSTEM.md) · [Scaling](docs/product/SCALING_STRATEGY.md) · [Chất lượng](docs/product/QUALITY_STANDARDS.md) · [Báo cáo audit](docs/product/CP00_AUDIT_AND_DECISIONS.md). Content Studio và AI Agent được đóng băng.

M5 (ghi chú lịch sử, kế hoạch đồ án gốc) — Telegram/Discord/Facebook/Instagram Publisher: thêm điểm xuất bản bên ngoài, lưu thông tin kết nối an toàn, worker xử lý hàng đợi, retry có kiểm soát, chống gửi trùng ở mức khả thi và nhật ký lỗi. Trong phạm vi bài M1–M4, mọi gửi ra ngoài đi qua Human Approval; ngoại lệ hiện có duy nhất ở `main` là chế độ Auto của Football News (mục trên), M5 không mở rộng ngoại lệ này. Đa kênh/hàng đợi bền vững thật sự được định hướng ở CP04–CP08. Do bận đi kiếm tiền nên M5 tạm thời chưa thể triển khai trong phiên bản nộp bài này. Có thời gian em sẽ phát triển tiếp.
