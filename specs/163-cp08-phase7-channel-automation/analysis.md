# Analysis — spec/plan/tasks consistency (#163 Checkpoint A)
- R1–R8 each map to a task (T1–T6) and a test file; UX-07 server rules rely on the Phase 3 RPC (DB tests exist from Phase 3); UI only hides Auto for non-Owner.
- Gap (intentional, Checkpoint B): UX-09 bulk, UX-14 stop-clear buttons, effective-mode resolution, e2e.
- Risk: the Owner-only Auto option is a UI hint; enforcement is in the RPC (42501 ⇒ "forbidden" message).
- No constitution conflict: no migration, no service role, no network, no secret.
