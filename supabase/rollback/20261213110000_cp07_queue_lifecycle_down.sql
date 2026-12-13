-- MANUAL rollback of 20261213110000_cp07_queue_lifecycle.sql (phase 3d RPCs + their private retention predicate; no table/column is added here: unknown_since belongs to the schema migration and goes with its down script). Never auto-applied.
-- Run it BEFORE 20261213100000_cp07_queue_rpcs_down.sql. Rows the RPCs wrote (audit, tombstones) live in phase-1 tables and go with that script.
begin;
drop function if exists public.pq_retention_cleanup(uuid, integer);
drop function if exists public.pq_requeue_dead(uuid);
drop function if exists public.pq_sweep_needs_manual(uuid);
drop function if exists contentpilot_private.pq_retention_due(uuid);
commit;
