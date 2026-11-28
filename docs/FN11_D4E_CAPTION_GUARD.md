# FN11-D4e — Caption guard root-cause review (offline only)

Evidence (D4d run 46203091644): 1 provider call OK (3212 ms, 1365 in / 180 out tokens), schema valid, then `guard_rejected / local_guard / ungrounded_number`.
The rejected caption and offending token were NOT persisted. The exact cause is therefore UNKNOWN and not reproduced.

## Verified (by code reading + tests)
- The request to the model contains only `{title, summary, source}`. No `publishedAt`/timestamp is sent (test: "request body ... NO publishedAt"), so `publishedAt=1` cannot induce dates.
- Grounding compares caption numbers only against source `title + summary` (not source name, not examples).
- Defect 1 (demonstrated): `numbers()` stripped `.`/`,` so `1.5` and `15` collided (false accept AND false reject). Now decimals stay `1.5`, thousands grouping (`1,000`/`1.000`) is stripped.
- Defect 2 (demonstrated): English/Vietnamese number words in the source ("two goals", "hai bàn") never grounded the digit the Vietnamese caption naturally writes ("2 bàn") => false rejects. Source-side words 2..12 (en) and hai/bốn/sáu/bảy/tám/chín/mười now ground digits. `one/một/ba/năm` are excluded (articles, "father", "year") so they cannot ground fabricated digits. Caption-side words need no grounding.
- Prompt aligned with the guard: explicit number rule (verbatim digits, no derived values such as "3 điểm" for a win, rank, round, date, season, minute).

## Hypotheses (NOT verified against the real response)
- Most plausible for the D4d fixture: the model added a derived number not in the source (e.g. "3 điểm", round/season/date) or a digit form of a source word. Only the second is now fixed; the first remains (correctly) rejected.

## Diagnostics
`CaptionQualityError.detail` (only for ungrounded_number): up to 8 offending and 8 source tokens, each strictly `digits[.digits]` (max 12+12 chars, else `?`). Surfaced as `caption.guardDetail` in the audit report. Rejected title/body stay unpersisted. No free text can reach CI artifacts.

## Known residual limits (tests assert them)
- Grounding is per-token: a score rebuilt from grounded digits (`3-1` from `90+3` and `2-1`) or a derived value that equals some other source number passes. Not a semantic fact check; score order/winner is unchecked.
- Number words >12, `một/ba/năm` and ordinals ("thứ ba") are not mapped.
- No live caption PASS is claimed. D4d budget (1/1) is exhausted.

## Realistic next audit plan (needs separate owner authorization)
1. One live call with the same synthetic article using `guardDetail` (numeric tokens only) to confirm the cause: 1 call.
2. If CAPTION_VALID, a bounded batch of <=5 real articles (<=5 calls, retries=0), then the 20-article D audit.
