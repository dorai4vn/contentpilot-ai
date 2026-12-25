# ContentPilot AI

**One RSS Story. N Channels. N Complete Posts. Fully Automated.**

Nền tảng quản lý, biên tập và tự động hóa nội dung với AI, hướng đến vận hành nhiều kênh xuất bản từ một nguồn tin, có kiểm soát chất lượng, phân quyền và Human Approval.

[Ứng dụng Production](https://contentpilot-social.vercel.app) · [Roadmap](docs/product/PRODUCT_ROADMAP.md) · [Design System](docs/product/DESIGN_SYSTEM.md) · [GitHub Actions](https://github.com/dorai4vn/contentpilot-ai/actions)

> Khẩu hiệu trên là định hướng ContentPilot AI 2.0, không phải tuyên bố rằng pipeline xuất bản đa kênh hoàn chỉnh đã hoạt động.

## Sản phẩm

| Khu vực | Chức năng |
| --- | --- |
| Tổng quan | Theo dõi hoạt động và dữ liệu vận hành trong workspace. |
| Social Automation | Newsroom, nguồn RSS, chấm điểm, chống trùng sự kiện, Auto Post và Bài chờ duyệt. |
| Content Studio | Quản lý dự án, bài viết, phiên bản và AI Agent thực hiện READ / CREATE / UPDATE trên dữ liệu thật. |
| Control Center | Quản lý HUB, kết nối kênh và thiết lập Content Profiles theo phạm vi được cấp quyền. |

Tên và nhóm điều hướng trên thể hiện định hướng UI đã duyệt tại [#107](https://github.com/dorai4vn/contentpilot-ai/issues/107). Bản hotfix chuẩn hóa sidebar và ModuleHeader tại [PR #108](https://github.com/dorai4vn/contentpilot-ai/pull/108) đã merge và triển khai Production.

Content Studio và AI Agent hiện giữ nguyên phạm vi nghiệp vụ. Hướng phát triển sau này là biên tập thủ công từng bài từ nguồn người dùng cung cấp, AI hỗ trợ viết lại và xuất bản có kiểm soát; chưa phải tính năng xuất bản đa kênh hoàn chỉnh.

## Tiến độ ContentPilot AI 2.0

Snapshot repository ngày 10/12/2026, baseline main `3a6abb5`.

| Milestone | Phạm vi | Trạng thái |
| --- | --- | --- |
| CP00 | Product reset, kiến trúc và tiêu chuẩn QC | Đã merge tài liệu |
| CP01 | Unified Control Center | Đã triển khai trong main |
| CP02 | Newsroom | Đã triển khai trong main |
| CP03 | Settings & HUB Management | Đã triển khai trong main |
| CP04 | Social Channels & Groups | Đã triển khai trong main |
| CP04.1 | Dynamic Channel Integration & UX Refinement | Đã triển khai; chưa cutover kênh Telegram test |
| CP05 | Platform Intelligence & Content Profiles | Đã triển khai trong main; UX hotfix #107 đã triển khai |
| CP06 | Content Variant Engine & Shared Images | Roadmap |
| CP07 | Publishing Queue & Delivery Workers | Roadmap |
| CP08 | Multi-Channel Auto Post | Roadmap |
| CP09 | Multi-Channel Analytics | Roadmap |
| CP10 | Scale Testing & Production Hardening | Roadmap |

Hotfix #107, commit `c84845d`: [CI PASS](https://github.com/dorai4vn/contentpilot-ai/actions/runs/48385626419), [HUB Management và Content Profiles E2E PASS trên Chromium, Firefox, WebKit](https://github.com/dorai4vn/contentpilot-ai/actions/runs/48388612263). Owner đã nghiệm thu giao diện Preview (ngoại trừ QC chuyên sâu Auto Post được hoãn). Production commit `3a6abb5` được Vercel xác nhận READY; health endpoint xác nhận database connected. Chưa xác minh độc lập việc gửi ngoài thật hoặc trạng thái Auto Post hiện tại.

## Cách hệ thống hoạt động

### Social Automation

- Newsroom: nguồn RSS thể thao, danh sách tin, điểm và bằng chứng, chống trùng, trạng thái xuất bản.
- Off: mặc định khi thiếu cấu hình; Emergency Stop đưa chế độ về Off.
- Semi: tạo nội dung để con người duyệt đúng phiên bản và đích xuất bản.
- Auto: cơ chế FN08 hiện hữu cho một đích Telegram, chịu các điều kiện an toàn và hạn mức; không đồng nghĩa fanout đa kênh.
- CP04.1 hỗ trợ cấu hình đích Telegram động; đường legacy và dynamic loại trừ nhau, chuyển đổi cần Owner cho phép khi Off.
- Adapter Telegram, Discord và Facebook hiện hữu; khả năng kết nối hoặc adapter không chứng minh tất cả nền tảng đã được phép gửi thật. Instagram chưa được triển khai.

Chi tiết: [Sports News Architecture](docs/architecture/sports-news.md) · [Auto Post Cadence](docs/ops/auto-post-cadence.md) · [CP04.1](docs/architecture/CP04_1_DYNAMIC_CHANNEL_DESIGN.md).

### Content Profiles

Kế thừa **HUB → Platform → Brand → Channel**. Editorial rules có revision, có thể tùy chỉnh theo quyền; Owner có quyền đặt mandatory, tắt quy tắc editorial hoặc khôi phục mặc định. System rules thuộc code, không thể tắt qua cấu hình editorial.

Xem [CP05 Architecture](docs/architecture/CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES.md). Quy tắc chưa xác minh được đánh dấu [U]; không tuyên bố tuân thủ tuyệt đối mọi chính sách nền tảng.

### Human Approval

AI có thể tạo yêu cầu xuất bản nhưng không tự phê duyệt. Owner/Admin có quyền duyệt theo phạm vi backend, đúng phiên bản và đích. Auto Post là ngoại lệ được thiết kế riêng, không phải quyền tự duyệt của Agent.

## Kiến trúc

```text
Next.js App Router
  ├─ Workspace / HUB / Content Studio / Social Automation
  ├─ Server Actions & API
  └─ AI Agent / RSS processing / Publishing adapters
                    │
                    ▼
        Supabase Auth + PostgreSQL + RLS
        Content / Profiles / Requests / Audit
```

Stack: **Next.js 16 · React 19 · TypeScript · Tailwind CSS 4 · Supabase · OpenAI SDK · Vercel · Vitest · Playwright · GitHub Actions**.

Kiến trúc đích CP06–CP08 tách canonical story, content variants, shared image asset, approval và delivery jobs. Đây là thiết kế roadmap, không mô tả pipeline đa kênh đã hoàn thiện.

## Phát triển cục bộ

Yêu cầu Node.js 24.x, npm, Supabase thử nghiệm (Docker nếu dùng Supabase Local).

```bash
npm ci
cp .env.example .env.local
# Cấu hình biến môi trường thử nghiệm theo .env.example
npm run dev
```

Mở http://localhost:3000. Schema được quản lý tại `supabase/migrations/`. Không chạy migration tùy tiện trên Production; không commit secret hoặc `.env.local`.

## Kiểm thử

| Lệnh | Mục đích |
| --- | --- |
| `npm run lint` | ESLint |
| `npm run typecheck` | TypeScript |
| `npm test` | Unit tests |
| `npm run build` | Build |
| `npm run check` | Lint + typecheck + unit + build |
| `npm run test:db` | Migration và RLS trên DB tạm |
| `BASE_URL=… npm run test:e2e` | Browser smoke test |
| `npm run test:e2e:local -- hub-management` | Bộ E2E HUB và Content Profiles trong môi trường thử nghiệm |

GitHub Actions: [CI](.github/workflows/ci.yml) · [E2E on demand](.github/workflows/e2e-on-demand.yml). Owner có thể gắn lại label `e2e-on-demand` để chạy suite hub-management trên ba trình duyệt cho đúng head PR. Các suite khác tuân theo tham số workflow. CI/E2E không thay thế nghiệm thu UI hoặc kiểm chứng Production.

## Triển khai và an toàn

- Production: https://contentpilot-social.vercel.app — [health endpoint](https://contentpilot-social.vercel.app/api/health).
- Theo cấu hình Vercel quan sát tại thời điểm cập nhật, `main` và `preview/*` được phép build; branch Claude mặc định bị Ignored Build Step bỏ qua.
- Preview nghiệm thu phải trỏ đúng commit đã kiểm thử và được xác nhận READY; không dùng branch Preview để gửi thật hoặc chạy migration Production.
- Merge, triển khai Production, cutover, migration và gửi ngoài thật cần Owner phê duyệt theo phạm vi tương ứng.
- Backend kiểm tra quyền workspace/HUB; RLS, validation, audit và quản lý credential an toàn. Không dùng service-role để vượt quyền người dùng.
- Không khẳng định trạng thái migration, ENV, chế độ Auto hoặc khả năng giao hàng thật trên Production nếu chưa kiểm chứng.

## Tài liệu

| Tài liệu | Nội dung |
| --- | --- |
| [Product Requirements](docs/product/PRODUCT_REQUIREMENTS.md) | Yêu cầu và tiêu chí nghiệm thu |
| [Product Roadmap](docs/product/PRODUCT_ROADMAP.md) | CP00–CP10 |
| [System Architecture](docs/product/SYSTEM_ARCHITECTURE.md) | Data model và kiến trúc đích |
| [Design System](docs/product/DESIGN_SYSTEM.md) | UI tokens và component |
| [Quality Standards](docs/product/QUALITY_STANDARDS.md) | QC và release gates |
| [Scaling Strategy](docs/product/SCALING_STRATEGY.md) | Mục tiêu tải, chi phí và benchmark |
| [CP00 Audit](docs/product/CP00_AUDIT_AND_DECISIONS.md) | Audit và quyết định kiến trúc |

## Lịch sử dự án

ContentPilot AI khởi đầu từ Capstone M1–M4 (Auth/RLS, quản lý nội dung, AI Agent, Human Approval); các kiểm thử Production của bài nộp là kết quả lịch sử, không phải xác minh hiện tại. Kiểm chứng lại trên `main` hiện tại (CI + E2E, 2026-12-25): [CAPSTONE_M1_M4_VERIFICATION.md](docs/CAPSTONE_M1_M4_VERIFICATION.md). M5 Publisher ban đầu nằm ngoài phạm vi bài nộp; các adapter xuất bản ngoài sau đó được phát triển qua Football News Control Center FN01–FN12. Owner từng xác nhận FN12 Production READY. ContentPilot AI 2.0 tiếp nối nền tảng này, phát triển theo từng milestone có QC và phê duyệt riêng.

README mô tả sản phẩm và phạm vi đã xác minh; lịch sử chi tiết của README cũ vẫn nằm trong Git history.
