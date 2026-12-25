-- 還原 R13 第 2 步：停止記錄待刪照片，也停止呼叫 Edge Function，網站其他功能不受影響
-- 清單裡還沒刪的照片會留著不刪；之後重新執行第 2 步，排程會繼續處理它們。
-- 不想再刪那些照片的話，請把最後的 DELETE 取消註解再執行。不會移除 pg_cron 擴充功能
BEGIN;
DROP TRIGGER IF EXISTS ecard_message_photo_deleted ON public.ecard_messages;
DROP TRIGGER IF EXISTS ecard_message_photo_changed ON public.ecard_messages;
DROP TRIGGER IF EXISTS ecard_card_cover_deleted ON public.ecard_cards;
DROP TRIGGER IF EXISTS ecard_card_cover_changed ON public.ecard_cards;
DROP TRIGGER IF EXISTS ecard_photo_deletion_queued ON public.ecard_photo_deletions;
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'ecard-photo-cleanup-retry';
DROP FUNCTION IF EXISTS public.queue_ecard_photo_deletion();
DROP FUNCTION IF EXISTS public.notify_ecard_photo_cleanup();
DROP FUNCTION IF EXISTS public.request_ecard_photo_cleanup();
-- DELETE FROM public.ecard_photo_deletions;
COMMIT;
