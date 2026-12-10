-- MANUAL rollback of 20261211110000_cp06_generation_batches.sql (disposable DB / Owner-approved only). Run BEFORE the selection down script.
-- DESTROYS batch plans and the (test-seeded) selection_cap config.
begin;
drop function if exists public.create_generation_batches(uuid, uuid, uuid, jsonb, text, integer);
drop table if exists public.cv_batch_channels;
drop table if exists public.cv_generation_batches;
drop table if exists contentpilot_private.cp06_generation_config;
commit;
