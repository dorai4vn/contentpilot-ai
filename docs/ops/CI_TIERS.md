# Tiered CI (issue #141) — trạng thái: ĐỀ XUẤT, chưa kích hoạt

## Hiện trạng
`ci.yml` luôn chạy `app` + `database` (`scripts/test-db.sh`, PG17) cho mọi PR. Baseline: CI 49747572478, job DB 153250813742 = 46m53s.

## Tier
| Tier | Khi nào | Chạy |
|---|---|---|
| docs | PR **draft**, mọi file là `*.md` (root hoặc `docs/`) | chỉ `classify` |
| app | PR **draft**, chỉ `src/**/*.{ts,tsx,css}` (+ md) | `app` (lint/typecheck/unit/build) |
| full | mọi trường hợp khác: ready-for-review, push `main`, workflow/scripts/package*/supabase/tests/.claude/config, rename, file lạ, SHA lỗi/diff rỗng, merge-base lỗi | `app` + `database` đầy đủ |

Lý do `app` bỏ qua DB an toàn: `scripts/test-db.sh` chỉ chạy SQL trong `supabase/migrations` + `tests/db`, không đọc `src/`.
Phân loại: `scripts/ci-classify.mjs` (fail-closed, dùng `--no-renames` nên rename = xoá+thêm, diff theo merge-base). Test: `node --test scripts/ci-classify.test.mjs` (19 pass).

## CHẶN (blocker)
1. GitHub App **không được sửa `.github/workflows`** → `docs/proposed/ci-tiered.yml` chỉ là bản đề xuất, Owner phải áp dụng tay.
2. Nếu job `database` bị `skipped` thì required check "Migrations + RLS tests" hiển thị *skipped* (GitHub coi là đạt) — **không phải full PASS**. Vì vậy chỉ draft mới được bỏ qua; ready-for-review/main luôn full. Owner cần xác nhận cách đọc *skipped* này trước khi bật (không đổi branch protection).
3. Chưa shard `test-db.sh` song song: giữ nguyên toàn bộ test, vòng lặp, benchmark, rollback. Shard cần tách DB riêng cho từng shard — để PR sau, sau QC.

## Benchmark
Chưa đo được trên CI (workflow chưa áp dụng). Chỉ có kết quả test classifier local. Mục tiêu 1–2m / 5–10m chỉ là mục tiêu, không đảm bảo.

## Rollback
Xoá `docs/proposed/ci-tiered.yml` (chưa có tác dụng) hoặc revert `ci.yml` về bản hiện tại; không đổi branch protection.
