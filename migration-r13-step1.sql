-- R13（刪除時一起刪照片）第 1 步：待刪清單、呼叫密鑰、伺服器專用函式、「照片維持不變」
-- 執行後網站行為不變，也不會刪任何照片；第 2 步的觸發器建立後才會開始記錄待刪照片
-- 可以重複執行

BEGIN;

-- 讓資料庫能呼叫 Edge Function（第 2 步才會用到）
CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;

-- 資料庫呼叫 Edge Function 用的密鑰：隨機產生、只存在 Vault，不顯示也不寫進任何檔案。
-- 要更換密鑰時執行這一行即可，不用重新部署（不要把結果或密鑰貼到別的地方）：
--   SELECT vault.update_secret(id, replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
--   FROM vault.secrets WHERE name = 'ecard_cleanup_secret';
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'ecard_cleanup_secret') THEN
    PERFORM vault.create_secret(
      replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
      'ecard_cleanup_secret',
      'ecard: database -> Edge Function ecard-photo-cleanup');
  END IF;
END; $$;

-- 待刪清單。刪檔成功就移除該列，所以留在表裡的就是「還沒刪」或「刪除失敗」的檔案
CREATE TABLE IF NOT EXISTS public.ecard_photo_deletions (
  path TEXT PRIMARY KEY,                    -- ecard-photos 裡的路徑：<卡片 id>/<檔名>.jpg
  reason TEXT NOT NULL,                     -- 哪張表的什麼動作造成的，例如 ecard_messages DELETE
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  attempts INT NOT NULL DEFAULT 0,          -- 試過幾次
  last_attempt_at TIMESTAMPTZ,              -- 最近一次嘗試的時間
  last_error TEXT                           -- 最近一次的失敗原因
);
-- 開啟 RLS 又不建立任何規則，並收回權限：訪客和登入者都不能讀寫
ALTER TABLE public.ecard_photo_deletions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ecard_photo_deletions FROM PUBLIC, anon, authenticated;

-- 從照片網址取出檔案路徑；不是 ecard-photos 的照片（例如內建插畫）回傳 NULL
CREATE OR REPLACE FUNCTION public.ecard_photo_path(p_url TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT substring(p_url FROM
    '^https://[^/]+/storage/v1/object/public/ecard-photos/([0-9a-f-]{36}/[0-9a-f-]{36}\.jpg)(?:\?.*)?$');
$$;
REVOKE ALL ON FUNCTION public.ecard_photo_path(TEXT) FROM PUBLIC, anon, authenticated;

-- 核對呼叫密鑰（只給 Edge Function 用）。只回答對不對，不會回傳密鑰
CREATE OR REPLACE FUNCTION public.check_ecard_cleanup_secret(p_secret TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE(p_secret = (
    SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'ecard_cleanup_secret'), false);
$$;

-- 領取要刪的檔案（只給 Edge Function 用）。
-- 先取消「卡片上還在使用」的照片，再領取其餘的；失敗過的至少隔 1 分鐘才重試
CREATE OR REPLACE FUNCTION public.claim_ecard_photo_deletions(p_limit INT DEFAULT 50)
RETURNS SETOF TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  DELETE FROM public.ecard_photo_deletions d
  WHERE EXISTS (
      SELECT 1 FROM public.ecard_cards c
      WHERE c.id = split_part(d.path, '/', 1)::uuid
        AND public.ecard_photo_path(c.cover_photo_url) = d.path)
    OR EXISTS (
      SELECT 1 FROM public.ecard_messages m
      WHERE m.card_id = split_part(d.path, '/', 1)::uuid
        AND public.ecard_photo_path(m.photo_url) = d.path);

  RETURN QUERY
  UPDATE public.ecard_photo_deletions d
  SET attempts = d.attempts + 1, last_attempt_at = now()
  WHERE d.path IN (
    SELECT q.path FROM public.ecard_photo_deletions q
    WHERE q.last_attempt_at IS NULL OR q.last_attempt_at < now() - interval '1 minute'
    ORDER BY q.last_attempt_at NULLS FIRST, q.created_at
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED)
  RETURNING d.path;
END; $$;

-- 回報結果（只給 Edge Function 用）：p_error 是 NULL 代表刪除成功，否則記下原因
CREATE OR REPLACE FUNCTION public.finish_ecard_photo_deletion(p_path TEXT, p_error TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_error IS NULL THEN
    DELETE FROM public.ecard_photo_deletions WHERE path = p_path;
  ELSE
    UPDATE public.ecard_photo_deletions SET last_error = left(p_error, 500) WHERE path = p_path;
  END IF;
END; $$;

REVOKE ALL ON FUNCTION public.check_ecard_cleanup_secret(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.claim_ecard_photo_deletions(INT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finish_ecard_photo_deletion(TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_ecard_cleanup_secret(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_ecard_photo_deletions(INT) TO service_role;
GRANT EXECUTE ON FUNCTION public.finish_ecard_photo_deletion(TEXT, TEXT) TO service_role;

-- 以下兩支沿用原本的 admin_key 驗證，只多了一件事：照片欄位收到 '__keep__' 就維持原值。
-- 避免舊分頁把已經刪掉的照片網址寫回來。參數沒變，原本的執行權限會保留
CREATE OR REPLACE FUNCTION public.edit_message(
  p_message_id UUID, p_admin_key UUID, p_content TEXT, p_photo_url TEXT
) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE key_matches BOOLEAN;
BEGIN
  SELECT (c.admin_key = p_admin_key) INTO key_matches
  FROM public.ecard_messages m JOIN public.ecard_cards c ON c.id = m.card_id
  WHERE m.id = p_message_id;
  IF key_matches IS NOT TRUE THEN RETURN false; END IF;
  UPDATE public.ecard_messages SET
    content = p_content,
    photo_url = CASE WHEN p_photo_url = '__keep__' THEN photo_url ELSE p_photo_url END,
    updated_at = now()
  WHERE id = p_message_id;
  RETURN true;
END; $$;

CREATE OR REPLACE FUNCTION public.edit_card_settings(
  p_card_id UUID, p_admin_key UUID,
  p_style TEXT, p_cover_photo_url TEXT,
  p_blessing_message TEXT, p_show_blessing BOOLEAN,
  p_creator_signature TEXT, p_show_signature BOOLEAN,
  p_color_theme TEXT, p_color_adjust FLOAT, p_decorations JSONB,
  p_layout_style TEXT
) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE key_matches BOOLEAN;
BEGIN
  SELECT (admin_key = p_admin_key) INTO key_matches
  FROM public.ecard_cards WHERE id = p_card_id;
  IF key_matches IS NOT TRUE THEN RETURN false; END IF;

  UPDATE public.ecard_cards SET
    style = p_style,
    cover_photo_url = CASE WHEN p_cover_photo_url = '__keep__' THEN cover_photo_url ELSE p_cover_photo_url END,
    blessing_message = p_blessing_message, show_blessing = p_show_blessing,
    creator_signature = p_creator_signature, show_signature = p_show_signature,
    color_theme = p_color_theme, color_adjust = p_color_adjust, decorations = p_decorations,
    layout_style = p_layout_style
  WHERE id = p_card_id;
  RETURN true;
END; $$;

COMMIT;

-- 執行後檢查：edit_message、edit_card_settings 的 anon／authenticated 是 true，其餘都要是 false；待刪清單 0 筆、密鑰 1 組
SELECT p.proname AS 名稱,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated,
       has_function_privilege('service_role', p.oid, 'EXECUTE') AS service_role
FROM pg_proc p
WHERE p.pronamespace = 'public'::regnamespace
  AND p.proname IN ('ecard_photo_path', 'claim_ecard_photo_deletions', 'finish_ecard_photo_deletion', 'check_ecard_cleanup_secret',
                    'edit_message', 'edit_card_settings')
UNION ALL
SELECT '待刪清單可讀取（目前 ' || (SELECT count(*) FROM public.ecard_photo_deletions) || ' 筆，密鑰 '
         || (SELECT count(*) FROM vault.secrets WHERE name = 'ecard_cleanup_secret') || ' 組）',
       has_table_privilege('anon', 'public.ecard_photo_deletions', 'SELECT'),
       has_table_privilege('authenticated', 'public.ecard_photo_deletions', 'SELECT'),
       has_table_privilege('service_role', 'public.ecard_photo_deletions', 'SELECT');
