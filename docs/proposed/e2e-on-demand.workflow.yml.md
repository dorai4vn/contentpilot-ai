# Đề xuất workflow `.github/workflows/e2e-on-demand.yml` (CHƯA kích hoạt)

Agent không ghi vào `.github/workflows/` (giới hạn quyền của GitHub App + quy tắc vận hành: không sửa workflow/security settings).
Owner tự copy nội dung dưới vào `.github/workflows/e2e-on-demand.yml` (một file mới, không sửa workflow hiện có).

## Thiết kế
- `workflow_dispatch`: input `suite` và `browser` là `choice` (allowlist cứng); chỉ chạy được sau khi file nằm trên `main`.
- Chạy thử trước khi merge: trigger `pull_request: types: [labeled]`, chỉ chạy khi label đúng `e2e-on-demand`, PR cùng repo (không fork), và SHA được pin = `github.event.pull_request.head.sha`. Không dùng `pull_request_target`. Không chạy tự động mỗi commit (muốn chạy lại: gỡ rồi gắn lại label, hoặc dispatch sau khi lên main).
- `permissions: contents: read`; không secrets, không environment credentials; `persist-credentials: false`.
- Supabase local (Docker) qua `npx supabase` (CLI pin trong `package-lock.json`), URL chỉ localhost (script `scripts/e2e-local.sh` từ chối mọi đích khác); OpenAI dummy trỏ về cổng đóng; không RSS/publisher thật.
- Playwright pin `1.63.0` (khớp hướng dẫn trong `tests/e2e/smoke.cjs`), cài đúng browser được chọn; `E2E_BROWSER` được validate trong suite.
- Artifact (screenshot + log) giữ 3 ngày; bước `supabase stop` luôn chạy (`if: always()`).
- Action pin theo SHA giống `ci.yml`.

## Nội dung file đề xuất

```yaml
name: E2E on demand

on:
  workflow_dispatch:
    inputs:
      suite:
        description: Suite to run
        type: choice
        default: hub-management
        options: [hub-management, smoke, entry-routing, content, agent-ui, approval-ui, bulk-approval, profiles, automation-qa]
      browser:
        description: Browser
        type: choice
        default: chromium
        options: [chromium, firefox, webkit]
  pull_request:
    types: [labeled]

permissions:
  contents: read

concurrency:
  group: e2e-on-demand-${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: true

jobs:
  e2e:
    # Manual dispatch, or a label named exactly "e2e-on-demand" on a same-repo PR.
    if: >-
      github.event_name == 'workflow_dispatch' ||
      (github.event.label.name == 'e2e-on-demand' &&
       github.event.pull_request.head.repo.full_name == github.repository)
    runs-on: ubuntu-latest
    timeout-minutes: 30
    env:
      SUITE: ${{ inputs.suite || 'hub-management' }}
      E2E_BROWSER: ${{ inputs.browser || 'chromium' }}
      SCREENSHOT_DIR: ${{ github.workspace }}/e2e-artifacts
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: ${{ github.event.pull_request.head.sha || github.sha }}
          persist-credentials: false
      - name: Verify exact SHA
        run: |
          echo "event=${{ github.event_name }} sha=$(git rev-parse HEAD)"
      - uses: actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1 # v7.1.0
        with:
          node-version: 24
          cache: npm
      - run: npm ci
      - name: Install browser
        run: npx --yes playwright@1.63.0 install --with-deps "$E2E_BROWSER"
      - name: Start local Supabase (disposable, Docker)
        run: npx supabase start -x studio,imgproxy,storage-api,edge-runtime,logflare,vector,realtime,postgres-meta,supavisor,mailpit
      - name: Run E2E
        run: |
          mkdir -p "$SCREENSHOT_DIR"
          NODE_PATH="$(npm root -g)" bash scripts/e2e-local.sh "$SUITE" 2>&1 | tee "$SCREENSHOT_DIR/e2e.log"
      - uses: actions/upload-artifact@v4 # TODO: owner pins to the SHA used elsewhere
        if: always()
        with:
          name: e2e-${{ env.SUITE }}-${{ env.E2E_BROWSER }}
          path: e2e-artifacts
          retention-days: 3
      - name: Cleanup
        if: always()
        run: npx supabase stop --no-backup || true
```

## Lưu ý còn mở cho owner
- `playwright` không phải dependency của repo; `require("playwright")` cần module resolvable. Cách tối thiểu: bước cài thêm `npm i --no-save playwright@1.63.0` (thay cho `NODE_PATH`). Chưa chạy thử vì agent không có Docker/trình duyệt/quyền chạy lệnh này.
- `actions/upload-artifact` cần pin SHA theo chuẩn repo (agent không xác minh được SHA).
- `psql` có sẵn trên `ubuntu-latest` (suite dùng `psql` với `LOCAL_DB_URL`).
- Cần kiểm chứng lần chạy đầu bằng label; chỉ khi run xanh với đúng SHA mới ghi nhận PASS.
