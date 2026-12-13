-- MANUAL rollback of 20261211220000_cp06_image_completion_reads.sql (disposable DB / Owner-approved only). Run FIRST. Read-only functions; no data touched.
begin;
drop function if exists public.get_image_completion_inputs(uuid, uuid, uuid);
drop function if exists public.get_selection_profiles(uuid, uuid, uuid);
drop function if exists public.get_story_original_blob(uuid, uuid, uuid);
commit;
