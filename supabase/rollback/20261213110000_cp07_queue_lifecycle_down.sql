-- MANUAL rollback of 20261213110000_cp07_queue_lifecycle.sql (phase 3d RPCs only; no table/column was added). Never auto-applied.
-- Run it BEFORE 20261213100000_cp07_queue_rpcs_down.sql. Rows the RPCs wrote (audit, tombstones) live in phase-1 tables and go with that script.
begin;
drop function if exists public.pq_retention_cleanup(uuid, integer);
drop function if exists public.pq_requeue_dead(uuid);
drop function if exists public.pq_sweep_needs_manual(uuid);
commit;
