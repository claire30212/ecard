-- R13（刪除時一起刪照片）第 2 步：建立觸發器與每小時補刪排程，正式啟用
-- 必須等第 1 步和第 1b 步 SQL、Edge Function、新版前端都上線後才能執行。可以重複執行
--
-- 只有資料真的被刪除或更換時才會觸發，而那些動作本身已經驗證過 admin_key
-- 或登入身分；和資料異動在同一筆交易裡，兩者會一起成功或一起取消

BEGIN;

-- 呼叫失敗時只會留下警告，所以先在這裡確認前面的步驟都做完了
DO $$
BEGIN
  IF to_regprocedure('public.ecard_cleanup_signature(text)') IS NULL THEN
    RAISE EXCEPTION '請先執行 migration-r13-step1.sql 和 migration-r13-step1b.sql';
  END IF;
  IF public.ecard_cleanup_signature('0') IS NULL THEN
    RAISE EXCEPTION 'Vault 裡找不到 ecard_cleanup_secret，請重新執行 migration-r13-step1.sql 和 step1b';
  END IF;
END; $$;

-- 參數 1：照片網址欄位；參數 2：卡片 id 欄位
CREATE OR REPLACE FUNCTION public.queue_ecard_photo_deletion()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_path TEXT := public.ecard_photo_path(to_jsonb(OLD) ->> TG_ARGV[0]);
BEGIN
  -- 只收「這張卡片自己資料夾」裡的照片：任何人新增留言時都能填別張卡片的照片網址，
  -- 沒有這個限制就能藉由刪除自己的留言，刪掉別人的照片
  IF split_part(v_path, '/', 1) = (to_jsonb(OLD) ->> TG_ARGV[1]) THEN
    INSERT INTO public.ecard_photo_deletions (path, reason)
    VALUES (v_path, TG_TABLE_NAME || ' ' || TG_OP)
    ON CONFLICT (path) DO NOTHING;
  END IF;
  RETURN NULL;
END; $$;
REVOKE ALL ON FUNCTION public.queue_ecard_photo_deletion() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ecard_message_photo_deleted ON public.ecard_messages;
CREATE TRIGGER ecard_message_photo_deleted AFTER DELETE ON public.ecard_messages
  FOR EACH ROW EXECUTE FUNCTION public.queue_ecard_photo_deletion('photo_url', 'card_id');

DROP TRIGGER IF EXISTS ecard_message_photo_changed ON public.ecard_messages;
CREATE TRIGGER ecard_message_photo_changed AFTER UPDATE OF photo_url ON public.ecard_messages
  FOR EACH ROW WHEN (OLD.photo_url IS DISTINCT FROM NEW.photo_url)
  EXECUTE FUNCTION public.queue_ecard_photo_deletion('photo_url', 'card_id');

DROP TRIGGER IF EXISTS ecard_card_cover_deleted ON public.ecard_cards;
CREATE TRIGGER ecard_card_cover_deleted AFTER DELETE ON public.ecard_cards
  FOR EACH ROW EXECUTE FUNCTION public.queue_ecard_photo_deletion('cover_photo_url', 'id');

DROP TRIGGER IF EXISTS ecard_card_cover_changed ON public.ecard_cards;
CREATE TRIGGER ecard_card_cover_changed AFTER UPDATE OF cover_photo_url ON public.ecard_cards
  FOR EACH ROW WHEN (OLD.cover_photo_url IS DISTINCT FROM NEW.cover_photo_url)
  EXECUTE FUNCTION public.queue_ecard_photo_deletion('cover_photo_url', 'id');

-- 帶著 5 分鐘內有效的簽章呼叫 Edge Function（密鑰不會離開資料庫）。pg_net 會等交易完成後才在背景送出，
-- 不會拖慢刪除；呼叫失敗只留下警告，不影響刪除，照片會留在清單等排程補刪
CREATE OR REPLACE FUNCTION public.request_ecard_photo_cleanup()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_time TEXT := floor(extract(epoch FROM clock_timestamp()))::bigint::text;
  v_signature TEXT := public.ecard_cleanup_signature(v_time);
BEGIN
  IF v_signature IS NULL THEN
    RAISE WARNING 'ecard_cleanup_secret not found';
    RETURN;
  END IF;
  PERFORM net.http_post(
    url := 'https://tpvhouihekekcgybnzgb.supabase.co/functions/v1/ecard-photo-cleanup',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-cleanup-time', v_time, 'x-cleanup-signature', v_signature),
    timeout_milliseconds := 30000);
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'ecard photo cleanup request failed: %', SQLERRM;
END; $$;
REVOKE ALL ON FUNCTION public.request_ecard_photo_cleanup() FROM PUBLIC, anon, authenticated;

-- 清單有新照片就呼叫。刪一張卡片會連帶刪很多留言，用交易編號確保同一次操作只呼叫一次
CREATE OR REPLACE FUNCTION public.notify_ecard_photo_cleanup()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_xid TEXT := pg_current_xact_id()::text;
BEGIN
  IF current_setting('ecard.cleanup_xid', true) IS DISTINCT FROM v_xid THEN
    PERFORM set_config('ecard.cleanup_xid', v_xid, true);
    PERFORM public.request_ecard_photo_cleanup();
  END IF;
  RETURN NULL;
END; $$;
REVOKE ALL ON FUNCTION public.notify_ecard_photo_cleanup() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS ecard_photo_deletion_queued ON public.ecard_photo_deletions;
CREATE TRIGGER ecard_photo_deletion_queued AFTER INSERT ON public.ecard_photo_deletions
  FOR EACH STATEMENT EXECUTE FUNCTION public.notify_ecard_photo_cleanup();

-- 每小時第 17 分檢查一次，清單有東西才呼叫。同名排程會直接覆蓋，不會重複
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
SELECT cron.schedule('ecard-photo-cleanup-retry', '17 * * * *', $$
  SELECT public.request_ecard_photo_cleanup()
  WHERE EXISTS (SELECT 1 FROM public.ecard_photo_deletions)
$$);

COMMIT;

-- 執行後檢查：應列出 5 個觸發器和 1 個排程
SELECT tgrelid::regclass::text AS 資料表, tgname AS 名稱
FROM pg_trigger
WHERE NOT tgisinternal AND tgrelid IN ('public.ecard_cards'::regclass, 'public.ecard_messages'::regclass,
                                       'public.ecard_photo_deletions'::regclass)
UNION ALL
SELECT '排程 ' || schedule, jobname FROM cron.job WHERE jobname = 'ecard-photo-cleanup-retry'
ORDER BY 1, 2;
