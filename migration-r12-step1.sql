-- 第十二輪 第 1 步：新增「用卡片 id 讀取單張卡片」的函式
-- 請到 Supabase SQL Editor 貼上整段執行一次
-- 這一步只新增 2 個函式，不改任何資料、不關閉任何現有權限，線上網站不受影響

BEGIN;

-- 函式 1：開啟卡片用（訪客、收件人、管理三種連結共用）
-- 一定要提供卡片 id，只回傳那一張卡片和它的留言；id 不存在就回傳 NULL。
-- 收件人金鑰只在這裡面比對，回傳 view_mode = 'recipient' 或 'guest'，
-- 不會回傳 recipient_key、admin_key、creator_id。
-- p_recipient_key 用 TEXT：網址上的金鑰格式不對時，仍以訪客模式開卡，不會整頁打不開
CREATE OR REPLACE FUNCTION public.get_ecard(
  p_card_id UUID,
  p_recipient_key TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'view_mode', CASE WHEN c.recipient_key::text = p_recipient_key
                      THEN 'recipient' ELSE 'guest' END,
    'card', jsonb_build_object(
      'id', c.id,
      'category', c.category,
      'style', c.style,
      'recipient_name', c.recipient_name,
      'cover_photo_url', c.cover_photo_url,
      'blessing_message', c.blessing_message,
      'show_blessing', c.show_blessing,
      'creator_signature', c.creator_signature,
      'show_signature', c.show_signature,
      'created_at', c.created_at,
      'color_theme', c.color_theme,
      'color_adjust', c.color_adjust,
      'decorations', c.decorations,
      'layout_style', c.layout_style
    ),
    'messages', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', m.id,
        'card_id', m.card_id,
        'author_name', m.author_name,
        'content', m.content,
        'photo_url', m.photo_url,
        'layout_seed', m.layout_seed,
        'created_at', m.created_at,
        'updated_at', m.updated_at,
        'sticker_id', m.sticker_id,
        'sticker_color', m.sticker_color
      ) ORDER BY m.created_at, m.id)
      FROM public.ecard_messages m
      WHERE m.card_id = c.id
    ), '[]'::jsonb)
  )
  FROM public.ecard_cards c
  WHERE c.id = p_card_id
$$;

-- 函式 2：「我的卡片」的留言數
-- 不接受任何參數，只回傳「目前登入者自己建立的卡片」各有幾則留言，不含留言內容
CREATE OR REPLACE FUNCTION public.get_my_ecard_message_counts()
RETURNS TABLE (card_id UUID, message_count BIGINT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT c.id, count(m.id)
  FROM public.ecard_cards c
  LEFT JOIN public.ecard_messages m ON m.card_id = c.id
  WHERE c.creator_id = auth.uid()
  GROUP BY c.id
$$;

-- 授權：先收回預設權限，再明確開給需要的身分
REVOKE ALL ON FUNCTION public.get_ecard(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_ecard(UUID, TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.get_my_ecard_message_counts() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_ecard_message_counts() TO authenticated;

COMMIT;

-- 讓 API 立刻認得新函式
NOTIFY pgrst, 'reload schema';

-- 檢查（只讀取設定，不含卡片內容）：請把下方結果表格截圖或複製給 Claude，
-- 第 3 步關閉舊權限時要依照線上實際的設定來寫
SELECT '1 函式' AS 類型, p.oid::regprocedure::text AS 名稱,
       'anon=' || has_function_privilege('anon', p.oid, 'EXECUTE')
       || ', authenticated=' || has_function_privilege('authenticated', p.oid, 'EXECUTE')
       || ', security_definer=' || p.prosecdef AS 內容
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND (p.prosrc ILIKE '%ecard_%' OR p.proname ILIKE '%ecard%')
UNION ALL
SELECT '2 讀取規則', tablename || ' / ' || policyname,
       cmd || ' / ' || roles::text || ' / USING ' || COALESCE(qual, '-')
       || ' / CHECK ' || COALESCE(with_check, '-')
FROM pg_policies
WHERE (schemaname = 'public' AND tablename LIKE 'ecard%')
   OR (schemaname = 'storage' AND tablename = 'objects')
UNION ALL
SELECT '3 資料表權限', table_name || ' / ' || grantee,
       string_agg(privilege_type, ', ' ORDER BY privilege_type)
FROM information_schema.role_table_grants
WHERE table_schema = 'public' AND table_name LIKE 'ecard%'
  AND grantee IN ('anon', 'authenticated', 'PUBLIC')
GROUP BY table_name, grantee
ORDER BY 1, 2;
