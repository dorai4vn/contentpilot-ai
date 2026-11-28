# FN11-D4c — Caption schema validation (offline only)

Evidence (D4b run 46202155907): provider OK (gpt-4.1-mini, 1 call, 1178/189 tokens) but caption `local_error / ZodError`.
The raw response and failing fields were NOT captured, so the exact failing field is UNKNOWN and was not reproduced.

## Audit findings (hypotheses, not verified against the real response)
- `response_format: json_object` only guarantees "some JSON"; `draftSchema` is a `strictObject` with REQUIRED nullable keys
  (`photoSubject`, `matchPhoto`), `min(1)` strings and `iso.date`. The old prompt said only "Trả JSON với title, body, photoSubject và matchPhoto",
  so a missing key, `""` instead of null, extra key or non-ISO date each fail Zod. Any of these is a plausible cause.
## Changes
- `editor.ts`: draft requests use strict structured output (`json_schema`, all 4 keys required, `additionalProperties:false`, nullable unions);
  the prompt now states the exact 4-key shape. Zod stays the authority for lengths/format (no gate loosened, no defaults filled in).
  `assessSportsNews` and other callers keep `json_object` unchanged.
- `CaptionResponseError` (reason: empty_content | refusal | truncated | malformed_json | schema_invalid) with at most 8 allowlisted issues
  `{path (known field names only), code (Zod code), got (missing|null|string|number|boolean|object|array)}`. No raw response, values, messages.
  Legacy message `sports_editor_empty_response` is preserved.
- `fn11-audit.ts`: `caption.schemaIssues/finishReason`; `probeVerdict()` returns CAPTION_VALID / PROVIDER_OK_CAPTION_INVALID / PROVIDER_FAILED.
  The probe workflow (`audit/fn11-d4b-once`, not editable here) should report `probeVerdict(...)` and `caption.schemaIssues` instead of only `providerOk`.
## Limitations
- All tests use a synthetic SDK `fetch`; no real model output, no real API call was made.
- `json_schema` strict mode is supported by gpt-4.1-mini per OpenAI docs but unverified live; if a provider rejects it the failure surfaces as a 400 `provider_http`.
## Proposed next step (needs owner authorization)
One live call with the same synthetic article, report `probeVerdict` + `schemaIssues` (allowlisted only).
