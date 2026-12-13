-- MANUAL rollback of 20261212100000_cp06_result_replay.sql (disposable DB / Owner-approved only). Read-only function; no data touched. Run FIRST.
begin;
drop function if exists public.get_settled_result(uuid, uuid, uuid, uuid, bigint, text);
commit;
