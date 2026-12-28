-- 還原 R15：取消建卡上限和全站每天 300 個檔案的上限，上傳規則回到 R14
-- 卡片、留言、照片都不會變。計數表會刪除（裡面只有帳號 id 和時間）
BEGIN;
DROP TRIGGER IF EXISTS ecard_card_limit_check ON public.ecard_cards;
DROP FUNCTION IF EXISTS public.check_ecard_card_limit();
DROP TABLE IF EXISTS public.ecard_card_log;

-- 以下和 migration-r14-step2.sql 的函式完全相同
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
COMMIT;
