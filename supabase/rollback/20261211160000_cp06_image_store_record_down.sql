-- MANUAL rollback of 20261211160000_cp06_image_store_record.sql (disposable DB / Owner-approved only). Run FIRST (before the image_limits down script).
begin;
drop function if exists public.store_and_record_image_derivative(uuid, uuid, uuid, uuid, text, text, bytea);
drop function if exists public.store_and_record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, bytea, text);
commit;
