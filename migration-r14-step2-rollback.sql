-- 還原 R14 第 2 步：恢復成原本的上傳規則（任何人可上傳、單檔 5 MB、不限類型），並停止自動清除
-- 已經清除的檔案不會回來，只能從備份救回
BEGIN;
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ecard-unused-photo-cleanup';
DROP POLICY IF EXISTS "依限制上傳 ecard 照片" ON storage.objects;
DROP POLICY IF EXISTS "任何人可上傳 ecard 照片" ON storage.objects;
CREATE POLICY "任何人可上傳 ecard 照片" ON storage.objects FOR INSERT TO anon, authenticated
  WITH CHECK (bucket_id = 'ecard-photos');
DROP FUNCTION IF EXISTS public.can_upload_ecard_photo(TEXT);
DROP FUNCTION IF EXISTS public.queue_unused_ecard_photos(TIMESTAMPTZ);
UPDATE storage.buckets SET file_size_limit = 5242880, allowed_mime_types = NULL WHERE id = 'ecard-photos';
COMMIT;
