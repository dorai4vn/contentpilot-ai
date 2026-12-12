-- MANUAL rollback of 20261211120000_cp06_budget_ledger.sql (disposable DB / Owner-approved only). Run FIRST (before the batches down script).
-- DESTROYS the budget ledger, reservations and settlement history.
begin;
drop function if exists public.set_generation_budget(uuid, uuid, bigint, integer), public.unfreeze_generation_ledger(uuid, uuid, text, boolean),
  public.reconcile_generation_reservation(uuid, uuid, uuid, text, bigint, text), public.get_budget_status(uuid, uuid),
  public.reserve_generation_budget(uuid, uuid, uuid, text, integer, integer, integer), public.claim_batch_for_send(uuid, uuid, uuid, uuid),
  public.release_unclaimed_reservation(uuid, uuid, uuid), public.record_generation_failure(uuid, uuid, uuid, uuid, text, bigint),
  public.mark_stale_batches_ambiguous(uuid, uuid, integer);
drop function if exists contentpilot_private.cv_lock_batch(uuid, uuid, uuid), contentpilot_private.cv_lock_ledger(uuid, uuid, date),
  contentpilot_private.cv_settle(uuid, bigint, text, text, text, boolean), contentpilot_private.cv_mark_ambiguous(uuid),
  contentpilot_private.cv_batch_outcome(uuid, text), contentpilot_private.cp06_period();
drop table if exists contentpilot_private.cv_budget_reservations;
drop function if exists contentpilot_private.cv_reservation_guard();
drop table if exists contentpilot_private.cv_budget_ledgers;
commit;
