# #167 — Đề xuất patch `.github/workflows/e2e-on-demand.yml` (focused Channel Automation)

Agent không ghi được `.github/workflows/` (giới hạn quyền GitHub App) → owner áp dụng patch dưới. Phần script (`scripts/e2e-local.sh`) đã nằm trong PR.
Không đổi: `permissions: contents: read`, action pin, SHA verify, owner id/same-repo check, label `e2e-on-demand` (full 3 browser), CI gate PG17.

```diff
@@ workflow_dispatch.inputs.suite.options
-        options: [hub-management, smoke, ... , automation-qa]
+        options: [hub-management, smoke, ... , automation-qa, channel-automation]
@@ concurrency
-  group: e2e-on-demand-${{ github.event.pull_request.number || github.ref }}
+  group: e2e-on-demand-${{ github.event.pull_request.number || github.ref }}-${{ github.event.label.name || 'dispatch' }}
@@ jobs.e2e.if
       github.event_name == 'workflow_dispatch' ||
-      (github.event.label.name == 'e2e-on-demand' &&
+      ((github.event.label.name == 'e2e-on-demand' || github.event.label.name == 'e2e-focused-channel-firefox') &&
        github.event.sender.id == 359064900 &&
@@ matrix.browser
-        browser: ${{ fromJSON(github.event_name == 'pull_request' && '["chromium","firefox","webkit"]' || format(...)) }}
+        browser: ${{ fromJSON(github.event.label.name == 'e2e-focused-channel-firefox' && '["firefox"]' || github.event_name == 'pull_request' && '["chromium","firefox","webkit"]' || format('["{0}"]', inputs.browser || 'chromium')) }}
@@ env
-      SUITE: ${{ inputs.suite || 'hub-management' }}
+      SUITE: ${{ github.event.label.name == 'e2e-focused-channel-firefox' && 'channel-automation' || inputs.suite || 'hub-management' }}
@@ step "Verify exact SHA" — thay 3 dòng case/if bằng preflight tĩnh (chạy TRƯỚC npm ci/DB/build):
-          case "$SUITE" in ... esac
-          case "$E2E_BROWSER" in ... esac
-          if [ "$SUITE" != hub-management ] && ...; then exit 2; fi
+          E2E_PREFLIGHT_ONLY=1 bash scripts/e2e-local.sh "$SUITE"
@@ step "Run E2E" — sau tee, đẩy timing vào summary:
+          grep '==> TIMING' "$SCREENSHOT_DIR/e2e.log" >> "$GITHUB_STEP_SUMMARY" || true
```

Ghi chú: `set -o pipefail` đã có nên suite fail vẫn fail job. Label focused chỉ chạy `channel-automation` + `firefox`, không mở rộng suite khác;
kết quả focused KHÔNG thay thế full 3-browser + Full PG17 gate (bắt buộc trước merge). Timing: script in `TIMING` cho build/start/từng suite;
thời gian npm ci/cài browser/Supabase xem ở log từng step của Actions. Chưa có số đo so sánh nào — cần chạy trên SHA hợp lệ sau khi patch được áp dụng.
