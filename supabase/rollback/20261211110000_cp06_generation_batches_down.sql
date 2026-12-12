-- MANUAL rollback of 20261211110000_cp06_generation_batches.sql (disposable DB / Owner-approved only). Run AFTER the budget down script, BEFORE the selection down script.
-- DESTROYS batch plans/state and the (test-seeded or Owner-set) selection_cap config.
begin;
drop function if exists public.create_generation_batches(uuid, uuid, uuid, jsonb, text, integer);
drop table if exists public.cv_batch_state;
drop function if exists contentpilot_private.cv_batch_state_guard();
drop table if exists public.cv_batch_plans;
drop table if exists public.cv_batch_channels;
drop table if exists public.cv_generation_batches;
drop table if exists contentpilot_private.cp06_generation_config;
commit;
