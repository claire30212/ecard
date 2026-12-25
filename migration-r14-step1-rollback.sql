-- 還原 R14 第 1 步：取消 30 張上限和照片網址檢查。不影響任何留言和照片
BEGIN;
DROP TRIGGER IF EXISTS ecard_message_photo_check ON public.ecard_messages;
DROP FUNCTION IF EXISTS public.check_ecard_message_photo();
COMMIT;
