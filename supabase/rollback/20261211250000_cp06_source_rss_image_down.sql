-- MANUAL rollback of 20261211250000_cp06_source_rss_image.sql (disposable DB / Owner-approved only). Run FIRST. Destroys the pinned RSS image URLs only.
begin;
drop function if exists public.pin_source_rss_image(uuid, uuid, uuid, integer, text);
drop function if exists public.get_source_rss_image(uuid, uuid, uuid);
drop table if exists public.cv_source_images;
commit;
