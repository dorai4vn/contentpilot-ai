-- MANUAL rollback of 20261211180000_cp06_image_no_search.sql (disposable DB / Owner-approved only). Run FIRST.
begin;
alter table public.cv_image_assets drop constraint cv_image_assets_no_search;
commit;
