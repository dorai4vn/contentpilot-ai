-- MANUAL rollback of 20261211130000_cp06_image_assets.sql (disposable DB / Owner-approved only). Run FIRST (before the budget down script).
-- DESTROYS stored image metadata, derivative records and revision bindings.
begin;
drop function if exists public.bind_variant_asset(uuid, uuid, uuid, integer, uuid, text);
drop function if exists public.record_image_derivative(uuid, uuid, uuid, uuid, text, text, text, integer, integer, integer, text);
drop function if exists public.record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, text, text, integer, integer, integer, text, text);
drop table if exists public.cv_variant_asset_bindings;
drop table if exists public.cv_image_derivatives;
drop table if exists public.cv_image_assets;
commit;
