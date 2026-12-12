-- MANUAL rollback of 20261211140000_cp06_image_blobs.sql (disposable DB / Owner-approved only). Run FIRST (before the image_assets down script).
-- DESTROYS stored image bytes.
begin;
drop trigger if exists cv_image_derivatives_blob on public.cv_image_derivatives;
drop trigger if exists cv_image_assets_blob on public.cv_image_assets;
drop function if exists public.get_image_blob(uuid, uuid, text);
drop function if exists public.store_image_blob(uuid, uuid, text, bytea);
drop table if exists public.cv_image_blobs;
drop function if exists contentpilot_private.cp06_require_blob();
drop function if exists contentpilot_private.cp06_blob_derive();
drop function if exists contentpilot_private.cp06_image_header(bytea);
commit;
