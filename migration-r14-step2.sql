-- R14（照片上傳限制）第 2 步：收緊 ecard-photos 上傳規則，並自動清除沒用到的新照片
-- 必須等第 1 步 SQL 和新版前端都上線後才能執行。可以重複執行
-- 不影響現有檔案，也不動 prompt-images 和 covers。還原：migration-r14-step2-rollback.sql

BEGIN;

-- 單檔上限 1 MB，只收 JPEG（網站上傳前都會轉成 JPEG）
UPDATE storage.buckets SET file_size_limit = 1048576, allowed_mime_types = ARRAY['image/jpeg']
WHERE id = 'ecard-photos';

-- 能不能上傳這個檔案。只回答可不可以，不說明原因
CREATE OR REPLACE FUNCTION public.can_upload_ecard_photo(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_folder TEXT := split_part(p_name, '/', 1);
  v_uid UUID := auth.uid();
  v_files INT;
BEGIN
  -- 檔名一定要是 <卡片 id>/<亂數 id>.jpg
  IF p_name IS NULL OR p_name !~
    '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jpg$' THEN
    RETURN false;
  END IF;

  -- 全站照片到 700 MB 就暫停上傳（免費方案共 1 GB）
  IF (SELECT coalesce(sum((metadata ->> 'size')::bigint), 0) FROM storage.objects
      WHERE bucket_id = 'ecard-photos') >= 700 * 1024 * 1024::bigint THEN
    RETURN false;
  END IF;

  SELECT count(*) INTO v_files FROM storage.objects
  WHERE bucket_id = 'ecard-photos' AND name LIKE v_folder || '/%';

  -- 卡片已存在：每張卡片最多 40 個檔案（30 張留言照片＋封面＋換照片時的空間）
  IF EXISTS (SELECT 1 FROM public.ecard_cards WHERE id = v_folder::uuid) THEN
    RETURN v_files < 40;
  END IF;

  -- 卡片還沒建立（建卡時先傳封面）：要登入、每張新卡只能傳 1 張、每個帳號 24 小時內 20 張。
  -- 只算「比卡片早上傳」的檔案，登入後在卡片上留言的照片不會佔用這個次數
  RETURN v_uid IS NOT NULL AND v_files = 0 AND (
    SELECT count(*) FROM storage.objects o
    LEFT JOIN public.ecard_cards c ON c.id::text = split_part(o.name, '/', 1)
    WHERE o.bucket_id = 'ecard-photos' AND o.owner_id = v_uid::text
      AND o.created_at > now() - interval '24 hours'
      AND (c.id IS NULL OR o.created_at < c.created_at)) < 20;
END; $$;
REVOKE ALL ON FUNCTION public.can_upload_ecard_photo(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_upload_ecard_photo(TEXT) TO anon, authenticated;

-- 只允許一般上傳。「預先簽發上傳網址」和「從別的 bucket 複製」會繞過張數限制，網站也沒用到，一併擋掉
DROP POLICY IF EXISTS "任何人可上傳 ecard 照片" ON storage.objects;
DROP POLICY IF EXISTS "依限制上傳 ecard 照片" ON storage.objects;
CREATE POLICY "依限制上傳 ecard 照片" ON storage.objects FOR INSERT TO anon, authenticated
  WITH CHECK (bucket_id = 'ecard-photos'
              AND storage.allow_only_operation('storage.object.upload')
              AND public.can_upload_ecard_photo(name));

-- 把 p_since 之後上傳、超過 24 小時仍沒有任何卡片或留言使用的照片放進待刪清單，
-- 由 R13 的機制刪除檔案。p_since 之前的舊檔案一律不處理
CREATE OR REPLACE FUNCTION public.queue_unused_ecard_photos(p_since TIMESTAMPTZ)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_paths TEXT[];
BEGIN
  SELECT array_agg(o.name) INTO v_paths FROM storage.objects o
  WHERE o.bucket_id = 'ecard-photos'
    AND o.name ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jpg$'
    AND o.created_at >= p_since
    AND o.created_at < now() - interval '24 hours'
    AND NOT EXISTS (SELECT 1 FROM public.ecard_messages m WHERE public.ecard_photo_path(m.photo_url) = o.name)
    AND NOT EXISTS (SELECT 1 FROM public.ecard_cards c WHERE public.ecard_photo_path(c.cover_photo_url) = o.name)
    AND NOT EXISTS (SELECT 1 FROM public.ecard_photo_deletions d WHERE d.path = o.name);
  -- 沒有東西就不要寫入，避免每小時白白呼叫一次 Edge Function
  IF v_paths IS NULL THEN RETURN 0; END IF;
  INSERT INTO public.ecard_photo_deletions (path, reason)
  SELECT p, 'unused upload' FROM unnest(v_paths) p ON CONFLICT (path) DO NOTHING;
  RETURN cardinality(v_paths);
END; $$;
REVOKE ALL ON FUNCTION public.queue_unused_ecard_photos(TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;

-- 每小時第 47 分檢查。起算時間就是第一次執行這份 SQL 的時間，重複執行不會改變
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'ecard-unused-photo-cleanup') THEN
    PERFORM cron.schedule('ecard-unused-photo-cleanup', '47 * * * *',
      format('SELECT public.queue_unused_ecard_photos(%L)', now()));
  END IF;
END; $$;

COMMIT;

-- 執行後檢查：bucket 上限 1048576 和 image/jpeg、ecard-photos 只有 1 條規則、排程 1 個
SELECT 'bucket' AS 項目, file_size_limit || ' ' || allowed_mime_types::text AS 內容
FROM storage.buckets WHERE id = 'ecard-photos'
UNION ALL
SELECT '規則', policyname || ' ' || cmd FROM pg_policies
WHERE schemaname = 'storage' AND coalesce(qual, '') || coalesce(with_check, '') LIKE '%ecard-photos%'
UNION ALL
SELECT '排程 ' || schedule, command FROM cron.job WHERE jobname = 'ecard-unused-photo-cleanup';
