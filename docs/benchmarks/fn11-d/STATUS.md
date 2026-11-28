# FN11-D real-output editorial audit — STATUS: HARNESS READY, AUDIT NOT RUN

- Real audit: **NOT RUN**. Provider calls made: **0 / cap 20**. Tokens/cost: 0. Articles audited: 0. No PASS is claimed.
- Why: the Claude agent run has no `OPENAI_*` access by design (workflow passes only the Claude token; no secrets were read or requested).
- Prepared this checkpoint: `src/lib/sports-news/fn11-audit.ts` (+ unit tests, all MOCK, explicitly labelled), opt-in real runner
  `fn11-audit.run.test.ts`, minimal `EditorProvider` injection in `editor.ts` (production default unchanged),
  and `AUDIT_WORKFLOW_PROPOSAL.md` (documentation for an owner-reviewed isolated workflow).
- Still NOT done / pending: the real 20-article run; human visual review of accepted images; factual-fidelity review; 16-historic-post
  regression (no sanitized fixtures exist in the repo — to be built only from existing evidence, nothing invented); final QC (PG17.12, 7 E2E,
  Vercel runtime smoke, image recall target).
- Older `scripts/fn11-d-preflight.mjs` (credential presence check) is kept; the new runner supersedes it for the real run.
