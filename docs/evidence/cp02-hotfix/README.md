# CP02 hotfix — Newsroom QC evidence (PR #72)

Captured by `tests/e2e/newsroom.cjs` (`SHOT_DIR`) against a LOCAL disposable Supabase stack and a local `next start`
(fixture data only; no production access, no external image fetch, no live RSS/sends).

| Viewport | Light | Dark |
| --- | --- | --- |
| Desktop 1280×900 | `newsroom-desktop-light.png` | `newsroom-desktop-dark.png` |
| Mobile 390×844 | `newsroom-mobile-light.png` | `newsroom-mobile-dark.png` |

Measured in that run: typical desktop row 36–36.5 px; zero `/api/sports-news` requests while loading the default list;
whole page at 390px: `scrollWidth == clientWidth == 390` (was 393 — header gap fixed in `app-header.tsx`).

## Integration test `publish-pagination` (4 failures)

Identical 4 failures on baseline `48c3e9b` and on PR head `b85828f` (`pending 24 / expired 11` instead of `30 / 5`):
the fixture hard-coded `expires_at = 2026-11-27`, which the wall clock (2026-12-04) had passed, so 6 "pending" rows
were legitimately "expired". Not a regression of this PR (it touches no `src/lib` or integration code). The fixture
now derives its timestamps from "now" (assertions unchanged).
