-- 第十二輪 第 3 步：關閉舊的讀取權限
-- ⚠ 要等網站已改用 get_ecard 並部署、三種連結都確認正常之後才能執行
-- 只改權限，不改任何卡片、留言、照片。要還原請執行 migration-r12-step3-rollback.sql

BEGIN;

-- 1. 公開視圖：不再讓任何人直接查詢
REVOKE SELECT, TRUNCATE, TRIGGER, REFERENCES ON public.ecard_cards_public FROM PUBLIC, anon, authenticated;

-- 2. 留言表：不再讓任何人直接讀取。INSERT 保留，親友才能留言
REVOKE SELECT, TRUNCATE, TRIGGER, REFERENCES ON public.ecard_messages FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS "任何人可讀取留言" ON public.ecard_messages;

-- 3. 卡片表：只收回用不到的權限。SELECT、INSERT、DELETE 不動（RLS 已限制只能操作自己的卡片）
REVOKE TRUNCATE, TRIGGER, REFERENCES ON public.ecard_cards FROM PUBLIC, anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- 檢查：預期結果
--   ecard_cards / anon             INSERT, SELECT
--   ecard_cards / authenticated    DELETE, INSERT, SELECT
--   ecard_messages / anon          INSERT
--   ecard_messages / authenticated INSERT
--   不應該出現 ecard_cards_public，也不應該出現「任何人可讀取留言」
SELECT '資料表權限' AS 類型, table_name || ' / ' || grantee AS 名稱,
       string_agg(privilege_type, ', ' ORDER BY privilege_type) AS 內容
FROM information_schema.role_table_grants
WHERE table_schema = 'public' AND table_name LIKE 'ecard%'
  AND grantee IN ('anon', 'authenticated', 'PUBLIC')
GROUP BY table_name, grantee
UNION ALL
SELECT '讀取規則', tablename || ' / ' || policyname, cmd
FROM pg_policies
WHERE schemaname = 'public' AND tablename LIKE 'ecard%'
ORDER BY 1, 2;
