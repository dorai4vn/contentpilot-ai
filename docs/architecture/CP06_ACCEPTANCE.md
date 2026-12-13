# CP06 — Acceptance matrix (offline implementation, head 0f7abd4 + this doc)

Design: `CP06_CONTENT_VARIANT_ENGINE_AND_SHARED_IMAGES.md` (b585a0d + owner Amendment A1). The doc blob differs from b585a0d **only** by A1 (search removed), the D-14/D-13 addenda and the closeout checklist — owner-approved scope changes. Issue #116. Evidence = CI 49066154808 (1962 unit tests; PG17 with `CP06_REQUIRE_PG=1`: 4/4 TS-PG adapters; CP04/05/06 rollback/reapply) + `src/lib/variants/samples.test.ts` (8 tests, local run).

**Scope check:** Internet search is REMOVED (A1): chain = RSS → article → `no_valid_image`. D-2 is no longer a gate. No AI image, no extra LLM call.

## Matrix (§8.1 vs. evidence)
| Req | Status | Evidence |
|---|---|---|
| CR03 S×C cardinality, 1 active/pair | Covered | 99h/99i, diff.pg.test.ts (2-channel) |
| CR05 emoji, sensitive ⇒ 0 emoji | Covered | variants.test.ts "sensitive topic"; emoji rejection in text still fail-closed (not final product behaviour) |
| CR06 profile snapshot/mandatory | Covered | profile.ts tests, 99i |
| CR07 fact binding, rumour/hedge, unknown entity | Covered (lexical limits) | checks.test.ts, extract.test.ts, samples A1–A4 |
| CR08 QC record, bounded regenerate (batch 2 / variant 3) | Covered | retry-planner.test.ts, 99p, e2e.pg.test.ts |
| CR11/12 RSS before article | Covered | acquire.test.ts, complete.test.ts, process.pg.test.ts |
| CR13 search | **Superseded by A1** | no code path; static absence |
| CR14/16 no AI image | Covered | static/unit tests |
| CR15 1 original/story, derivative cache, cross-story | Covered | 99k, concurrency `cp06_images.sh` (same original, same derivative, cross-story race) |
| Image gate / rights | Covered | 99s/99t, rights.pg.test.ts |
| Pin/idempotency/ingestion gate | Covered | 99o, 99i, concurrency selection |
| Off classes N/S/C/X | Covered | 99h, concurrency Off vs claim |
| Budget reserve/claim/overrun/freeze | Covered | 99j, `cp06_budget.sh` races |
| Settlement + replay | Covered | 99l, result-runner tests |
| Differentiation + regression warning | Covered | diff.pg.test.ts, 99q |
| Rollback | Covered | cp06_rollback.sh (CI) |
| Partial call-cap headroom | **Partial**: TS planner unit test (chunks of 10, CP611 stops) + 99j refusal of over-cap plan; no PG test that a plan crossing the cap authorises only the chunks that fit | not a merge blocker: DB is the cap authority and refuses fail-closed; add before activation |
| Cache concurrency | Covered at DB level (`cp06_images.sh`); not at TS fetch level; live TLS peer test absent | no concrete defect found |
| Humanizer ≤300 tokens | **Unverified** (no provider tokenizer) | activation gate |

## Offline Vietnamese samples (actually run through `runQc`, synthetic entities)
PASS (`qc_text_pass`, 0 blocking):
- S1 "FC Alpha thắng Beta United 2-1. Một kết quả đáng nhớ cho đội chủ nhà."
- S2 "Ai làm chủ cuộc đối đầu cuối tuần?" + "FC Alpha đánh bại Beta United với tỷ số 2-1."
- S3 (tin đồn có nguồn) "Theo Báo Mẫu, Nam Quang đang đàm phán với Gamma City."
- S4 "Văn Huy nghỉ thi đấu 3 tuần vì chấn thương."

FAIL (`qc_fail`): A1 tỷ số 3-1 sai · A2 tin đồn viết như đã xác nhận · A3 đàm phán mất nguồn dẫn · A4 chấn thương 6 tuần sai.

`qc_text_pass` = đủ điều kiện vào vòng differentiation, **không** là fact-check hay đánh giá chất lượng văn.

## Human review rubric (chưa thực hiện — cần Owner/biên tập viên)
Mẫu ≥ 20 bài thật đã ẩn danh, chấm 1–5 mỗi tiêu chí; đạt nếu không có điểm 1 ở mục 1–2 và trung bình ≥ 3.5:
1. Dữ kiện (tỷ số, tên, số liệu) khớp nguồn; 2. Tin đồn luôn có nguồn dẫn và mức chắc chắn đúng; 3. Văn phong tự nhiên, hook hấp dẫn, không rập khuôn; 4. Các kênh cùng nền tảng thực sự khác nhau; 5. Hashtag/emoji/CTA đúng hồ sơ; 6. Ảnh đúng bài (RSS/bài gốc), có quyền sử dụng.

## Gates
- **Merge blockers:** none concrete found; CI green.
- **Activation gates (not merge):** D-8 (budget + selection_cap), D-13 (engine runtime identity), per-source reuse-rights policy, Humanizer token bound, human review above, TLS peer test, partial-cap PG test.

## Verdict
**READY FOR MERGE** as dark code (per-HUB Off by default, no entrypoint, no worker) — conditional on Owner reading this matrix. **NOT READY FOR ACTIVATION.** Human review NOT done.
