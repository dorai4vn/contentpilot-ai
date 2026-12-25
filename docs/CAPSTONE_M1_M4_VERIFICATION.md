# Capstone M1–M4 — current verification (2026-12-25)

Kiểm chứng lại các yêu cầu bắt buộc của đồ án "Agentic App" trên `main` hiện tại. Đây là bằng chứng mới,
không thay cho kết quả lịch sử của bài nộp ban đầu.

- **SHA kiểm chứng:** `4bbe12b05942c82375ccf31f8223092db185371c` (merge của PR #193).
- **Full CI trên SHA này:** [run 51730024703](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51730024703),
  gồm Lint/typecheck/test/build, DB shard A/B/C (PG17 FULL), Migrations + RLS và Full gate, tất cả PASS.
- **E2E trình duyệt** (workflow `E2E on demand`, Chromium, Supabase tạm trong runner, không có production data):

| Suite | Run | Kết quả |
|---|---|---|
| `smoke` | [51733325876](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51733325876) | PASS, "Smoke test passed." |
| `agent-ui` | [51733632988](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51733632988) | PASS, "All agent UI E2E checks passed." |
| `approval-ui` | [51733960403](https://github.com/dorai4vn/contentpilot-ai/actions/runs/51733960403) | PASS, "All approval UI E2E checks passed." |

## Đối chiếu yêu cầu → code → kiểm thử

| Yêu cầu | Code | Kiểm thử |
|---|---|---|
| Đăng nhập thật + Postgres | Supabase Auth; `src/proxy.ts`; `requireUser()` trong `src/lib/auth/dal.ts`; client theo người dùng `src/lib/supabase/server.ts` | E2E `smoke` (đăng ký/đăng nhập, dashboard được bảo vệ, tạo workspace ghi DB thật, đăng xuất, cô lập tenant) |
| Cô lập dữ liệu (RLS) | `supabase/migrations/*` (RLS + policies, revoke `anon`) | `tests/db/10_rls_workspaces.sql` và toàn bộ `tests/db/` trong CI |
| M3: AI agent đọc dữ liệu | `src/lib/agent/tools.ts`: `list_projects`, `list_posts`, `get_post`, `list_publish_destinations` | E2E `agent-ui`; unit test trong `src/lib/agent/` |
| M3: AI agent tạo dữ liệu | `create_post` | như trên; nhật ký `agent_actions` (`20261120180000_agent_actions.sql`, `tests/db/30_agent_actions.sql`) |
| M3: AI agent cập nhật dữ liệu | `update_post` (khóa lạc quan qua `expected_version`) | như trên |
| M4: hành động rủi ro cần người duyệt | `request_publish` chỉ tạo yêu cầu *pending*, owner/admin duyệt tại `/w/[workspaceId]/approvals` (`20261120200000_publish_approval.sql`, `20261121150000_agent_publish_requests.sql`) | E2E `approval-ui` (duyệt, từ chối, hết hạn 8 ngày); `tests/db/40_publish_approval.sql`, `tests/db/70_agent_publish_requests.sql` |
| Triển khai | Vercel, `https://contentpilot-social.vercel.app` | `GET /api/health` trả 200 (2026-12-25, chỉ kiểm tra health) |

## Giới hạn (UNRUN, không phải PASS)

- Trong `agent-ui`, chỉ `POST /api/agent` được giả lập ngay trong trình duyệt, nên không gọi OpenAI thật. Dữ liệu, RLS
  và nhật ký agent là thật trên Supabase tạm.
- Chưa chạy E2E trên production. `smoke` trên production sẽ ghi user/workspace thật và cần tài khoản test của
  Owner, nên phải có Owner duyệt riêng.
- Gọi agent bằng mô hình thật trên production (tốn phí OpenAI) cũng cần Owner duyệt riêng.
- Các tính năng sau Capstone (CP06–CP10) vẫn đang OFF. Live send vẫn NO-GO, xem `docs/CP08_FINAL_ACCEPTANCE.md`.
