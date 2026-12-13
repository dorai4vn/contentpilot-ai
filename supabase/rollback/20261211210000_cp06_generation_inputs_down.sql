-- MANUAL rollback of 20261211210000_cp06_generation_inputs.sql (disposable DB / Owner-approved only). Run FIRST. Read-only function; no data touched.
begin;
drop function if exists public.get_generation_inputs(uuid, uuid, uuid, uuid);
commit;
