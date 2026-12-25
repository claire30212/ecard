-- R14（照片上傳限制）第 1 步：每張卡片最多 30 張留言照片，照片網址只能是這張卡片自己的照片
-- 只檢查新增或更換的照片，現有的留言不受影響。可以重複執行
-- 還原：migration-r14-step1-rollback.sql

BEGIN;

CREATE OR REPLACE FUNCTION public.check_ecard_message_photo()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_prefix CONSTANT TEXT := 'https://tpvhouihekekcgybnzgb.supabase.co/storage/v1/object/public/ecard-photos/';
BEGIN
  IF NEW.photo_url IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.photo_url IS NOT DISTINCT FROM OLD.photo_url THEN RETURN NEW; END IF;
  -- 只限制網站的訪客和登入者；備份還原和後台操作不受限
  IF current_setting('role', true) NOT IN ('anon', 'authenticated') THEN RETURN NEW; END IF;

  IF NOT starts_with(NEW.photo_url, v_prefix)
     OR split_part(public.ecard_photo_path(NEW.photo_url), '/', 1) IS DISTINCT FROM NEW.card_id::text THEN
    RAISE EXCEPTION 'ecard_photo_invalid';
  END IF;

  -- 原本就有照片、只是換一張：張數不變，不用檢查
  IF TG_OP = 'UPDATE' AND OLD.photo_url IS NOT NULL THEN RETURN NEW; END IF;

  -- 先鎖住卡片再數，多人同時送出也不會超過；文字留言不會被這個鎖擋住
  PERFORM 1 FROM public.ecard_cards WHERE id = NEW.card_id FOR NO KEY UPDATE;
  IF (SELECT count(*) FROM public.ecard_messages
      WHERE card_id = NEW.card_id AND photo_url IS NOT NULL) >= 30 THEN
    RAISE EXCEPTION 'ecard_photo_limit';
  END IF;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.check_ecard_message_photo() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ecard_message_photo_check ON public.ecard_messages;
CREATE TRIGGER ecard_message_photo_check BEFORE INSERT OR UPDATE OF photo_url ON public.ecard_messages
  FOR EACH ROW EXECUTE FUNCTION public.check_ecard_message_photo();

COMMIT;

-- 執行後檢查：應列出 1 個觸發器，照片最多的卡片要小於或等於 30
SELECT tgname AS 觸發器,
       (SELECT coalesce(max(n), 0) FROM (SELECT count(*) AS n FROM public.ecard_messages
          WHERE photo_url IS NOT NULL GROUP BY card_id) t) AS 單張卡片最多照片數
FROM pg_trigger WHERE tgname = 'ecard_message_photo_check';
