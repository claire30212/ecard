-- R15：建卡數量上限，以及全站每天的上傳上限
--   建卡：每個帳號 24 小時 10 張、全站 24 小時 100 張
--   上傳：全站 24 小時 300 個檔案（原有的每卡 40 個、700 MB 等限制都保留）
-- 可以重複執行。不影響現有卡片、留言和照片。還原：migration-r15-rollback.sql

BEGIN;

-- 建卡計數。獨立一張表，刪掉卡片也不會把次數還回去。只記帳號 id 和時間，超過 2 天自動清掉
CREATE TABLE IF NOT EXISTS public.ecard_card_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ecard_card_log_created_idx ON public.ecard_card_log (created_at);
-- 沒有任何規則，也不給權限：網站完全碰不到這張表，只有下面的函式能用
ALTER TABLE public.ecard_card_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ecard_card_log FROM PUBLIC, anon, authenticated;

-- 第一次執行時，把最近 24 小時已建立的卡片算進去
INSERT INTO public.ecard_card_log (user_id, created_at)
SELECT creator_id, created_at FROM public.ecard_cards
WHERE created_at > now() - interval '24 hours'
  AND NOT EXISTS (SELECT 1 FROM public.ecard_card_log);

CREATE OR REPLACE FUNCTION public.check_ecard_card_limit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  -- 只限制網站的訪客和登入者；備份還原和後台操作不受限
  IF current_setting('role', true) NOT IN ('anon', 'authenticated') THEN RETURN NEW; END IF;
  -- 沒登入的人由原本的權限規則擋下
  IF v_uid IS NULL THEN RETURN NEW; END IF;

  -- 建立時間一律由資料庫決定，不接受網頁傳來的時間
  NEW.created_at := now();

  -- 一次只處理一張，多人同時建卡也不會超過
  PERFORM pg_advisory_xact_lock(hashtext('ecard_card_limit'));
  DELETE FROM public.ecard_card_log WHERE created_at < now() - interval '2 days';

  IF (SELECT count(*) FROM public.ecard_card_log
      WHERE user_id = v_uid AND created_at > now() - interval '24 hours') >= 10 THEN
    RAISE EXCEPTION 'ecard_card_limit_account';
  END IF;
  IF (SELECT count(*) FROM public.ecard_card_log
      WHERE created_at > now() - interval '24 hours') >= 100 THEN
    RAISE EXCEPTION 'ecard_card_limit_site';
  END IF;

  -- 卡片如果沒有建立成功，這筆計數會跟著取消
  INSERT INTO public.ecard_card_log (user_id) VALUES (v_uid);
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.check_ecard_card_limit() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ecard_card_limit_check ON public.ecard_cards;
CREATE TRIGGER ecard_card_limit_check BEFORE INSERT ON public.ecard_cards
  FOR EACH ROW EXECUTE FUNCTION public.check_ecard_card_limit();

-- 能不能上傳這個檔案。和 R14 相同，只多了「全站 24 小時 300 個檔案」這一段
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

  -- R15 新增：全站 24 小時內最多 300 個檔案
  IF (SELECT count(*) FROM storage.objects
      WHERE bucket_id = 'ecard-photos' AND created_at > now() - interval '24 hours') >= 300 THEN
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

-- 執行後檢查：觸發器 1 個、計數表權限 false、上傳函式含 300 的限制 true
SELECT '觸發器' AS 項目, tgname::text AS 內容 FROM pg_trigger WHERE tgname = 'ecard_card_limit_check'
UNION ALL
SELECT '網站能碰計數表 ' || r, has_table_privilege(r, 'public.ecard_card_log', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')::text
FROM unnest(ARRAY['anon', 'authenticated']) r
UNION ALL
SELECT '上傳函式含每日 300', (prosrc LIKE '%>= 300 THEN%')::text FROM pg_proc WHERE proname = 'can_upload_ecard_photo'
ORDER BY 1;
