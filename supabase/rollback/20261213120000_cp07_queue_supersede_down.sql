-- MANUAL rollback of 20261213120000_cp07_queue_supersede.sql (one function, no table/column). Never auto-applied.
-- Run it BEFORE 20261213110000_cp07_queue_lifecycle_down.sql. Audit rows it wrote live in a phase-1 table and go with that script.
begin;
drop function if exists public.pq_supersede_revision(uuid);
commit;
