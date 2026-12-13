-- CP06 step 3c: align the original-image DB bound with the approved design (<= 25 MP, aspect ratio <= 3:1 either way).
-- Additive tightening of one CHECK on cv_image_blobs (engine-only, default-Off table). Rollback: supabase/rollback/20261211150000_cp06_image_limits_down.sql
begin;
alter table public.cv_image_blobs drop constraint cv_image_blobs_original;
alter table public.cv_image_blobs add constraint cv_image_blobs_original check (kind <> 'original' or (
  width between 400 and 8000 and height between 400 and 8000 and width::bigint * height <= 25000000 and width <= 3 * height and height <= 3 * width));
commit;
