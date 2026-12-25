-- 還原第 3 步：把舊的讀取權限開回來，資料不受影響
-- ⚠ 執行後，任何人又能一次列出全部卡片和留言，只在卡片打不開時暫時使用
-- TRUNCATE、TRIGGER、REFERENCES 網站從來沒用到，刻意不還原

BEGIN;

GRANT SELECT ON public.ecard_cards_public TO anon, authenticated;
GRANT SELECT ON public.ecard_messages TO anon, authenticated;
DROP POLICY IF EXISTS "任何人可讀取留言" ON public.ecard_messages;
CREATE POLICY "任何人可讀取留言" ON public.ecard_messages FOR SELECT USING (true);

COMMIT;

NOTIFY pgrst, 'reload schema';
