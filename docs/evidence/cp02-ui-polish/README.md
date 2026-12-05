# CP02 UI polish — QC evidence (PR #74)

Captured by `tests/e2e/rss-sources.cjs` (`SHOT_DIR`) against a LOCAL disposable Supabase stack and a local `next start`
(fixture data only; no production access, no live RSS, no sends). Full-page screenshots; all 18 (3 pages × 390/1280/1440 × light/dark)
were inspected, 6 are persisted. Run: `NODE_PATH=<playwright> SHOT_DIR=… bash scripts/e2e-local.sh rss-sources newsroom`.

Verified: whole-page `scrollWidth <= clientWidth` at 390/1280/1440 in both themes; zero `/api/sports-news` and zero external image requests;
Sources rows 40px; Newsroom title column no longer squeezed by the wrapped-less time header; actions keep right padding.
