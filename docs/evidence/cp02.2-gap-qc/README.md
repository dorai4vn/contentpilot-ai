# CP02.2 gap QC (dialogs, contrast, focus, dedup, soccer icon)

Base: PR #82 head 9ca0d40. Fresh local disposable Supabase (`db reset`), fresh `next build` + `next start` on 127.0.0.1:3100, fixture data only.
No Preview, no live RSS, no sends, no paid AI, no CSS/source change in this checkpoint (evidence only).

## Targeted E2E on current CSS (`e2e-smoke-bulk-automation.log`)
`bash scripts/e2e-local.sh smoke bulk-approval automation-qa` -> exit 0, 122 `ok` checks, 0 failures
(the one `curl ... Failed to connect` line is the server-start wait loop before `/api/health` came up).

## Gap capture (`gap-capture.cjs.txt` -> `gap-report.json`, PNGs here)
Light/Dark x 1280/390; RSS Add form (open), RSS Edit (custom source added through the UI), Bulk approval toolbar + confirm alertdialog,
Dedup Log with seeded rows (short / medium / very long titles), 390px nav drawer.
- Overflow: 0 (`scrollWidth<=clientWidth`) in every capture.
- Contrast (computed WCAG ratio, canvas-normalised colours, effective background composited): 148 control/text samples
  (labels, inputs, buttons, summaries, links, dialog text) -> 0 below AA (4.5 normal / 3 large). One first-pass reading of 4.13 on the
  "Phê duyệt đã chọn" button was a hover colour-transition artefact; re-measured after 500 ms with pointer moved away: 5.18.
- Soccer SVG: present and visible (18px sidebar Newsroom item, 16px Overview KPI "Tin thu thập"), stroke follows the theme token
  (Light `rgb(184,59,6)` accent / Dark `rgb(255,117,56)`); at 390px the sidebar icon is visible inside the opened drawer (2 instances visible).
- Dedup Log (1280): rows 37 px (short), 55 px (medium), 92 px (very long title, natural wrap); no cell clipped (scrollWidth/Height <= client).
  At 390: 96-151 px natural wrap, no clipping, no horizontal overflow.
- Keyboard focus in the bulk confirm dialog: every one of 6 consecutive Tab stops had a visible outline or ring (0 without indicator).

## Honest gaps / notes
- Bulk confirm is an inline `role="alertdialog"` panel that does not trap focus (Tab leaves it after its buttons); Escape closes it. This is
  unchanged vs main (`bulk-approval.tsx` has no diff against main), so not a CP02.2 regression; not changed here.
- Dark mode secondary buttons ("Add", "Disable") have text contrast >= AA but a very low-contrast border against the card; cosmetic, not changed.
- Contrast is numeric on computed styles for the sampled controls, not an axe audit; focus ring contrast itself was checked for presence, not ratio.
- Theme persistence/System was covered by the automation-qa suite (section 6) in this run; the 78-page capture was not repeated as instructed.
