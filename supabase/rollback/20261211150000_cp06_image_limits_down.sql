-- MANUAL rollback of 20261211150000_cp06_image_limits.sql (disposable DB / Owner-approved only). Run FIRST (before the image_blobs down script).
begin;
alter table public.cv_image_blobs drop constraint cv_image_blobs_original;
alter table public.cv_image_blobs add constraint cv_image_blobs_original check (kind <> 'original' or (width between 400 and 8000 and height between 400 and 8000 and width::bigint * height <= 40000000));
commit;
