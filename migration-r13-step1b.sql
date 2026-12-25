-- R13（刪除時一起刪照片）第 1b 步：呼叫 Edge Function 時改送「有時效的簽章」，不送密鑰
-- 原因：pg_net 的佇列在資料庫內部對所有身分開放，而且我們沒有權限關閉，所以密鑰不能放進去。
-- 簽章由 Vault 裡的密鑰算出來，無法反推密鑰，5 分鐘後失效
-- 要在第 1 步之後、部署 Edge Function 之前執行。網站行為不變，也不會刪任何照片。可以重複執行

BEGIN;

-- 用密鑰對時間（Unix 秒數）計算簽章。沒有開放給任何人，只供下面的核對函式和第 2 步的呼叫函式使用。
-- 密鑰不存在時回傳 NULL
CREATE OR REPLACE FUNCTION public.ecard_cleanup_signature(p_time TEXT)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT encode(extensions.hmac('ecard-photo-cleanup:' || p_time, decrypted_secret, 'sha256'), 'hex')
  FROM vault.decrypted_secrets WHERE name = 'ecard_cleanup_secret';
$$;

-- 核對簽章（只給 Edge Function 用）：時間要在 5 分鐘內，而且簽章相符
CREATE OR REPLACE FUNCTION public.check_ecard_cleanup_signature(p_time TEXT, p_signature TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_age NUMERIC;
BEGIN
  IF p_time IS NULL OR p_time !~ '^[0-9]{10}$' THEN RETURN false; END IF;
  v_age := extract(epoch FROM clock_timestamp()) - p_time::numeric;
  IF v_age < -5 OR v_age > 300 THEN RETURN false; END IF;
  RETURN COALESCE(p_signature = public.ecard_cleanup_signature(p_time), false);
END; $$;

-- 明確收回 service_role 的計算權限：後台金鑰只需要核對，不需要自己產生簽章
REVOKE ALL ON FUNCTION public.ecard_cleanup_signature(TEXT) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.check_ecard_cleanup_signature(TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_ecard_cleanup_signature(TEXT, TEXT) TO service_role;

-- 第 1 步建立的「直接核對密鑰」函式不再使用
DROP FUNCTION IF EXISTS public.check_ecard_cleanup_secret(TEXT);

COMMIT;

-- 執行後檢查：第 1 列只有 service_role 是 true，第 2 列全部是 false，第 3 列（舊函式）不存在
SELECT f.name AS 名稱,
       has_function_privilege('anon', to_regprocedure(f.name)::oid, 'EXECUTE') AS anon,
       has_function_privilege('authenticated', to_regprocedure(f.name)::oid, 'EXECUTE') AS authenticated,
       has_function_privilege('service_role', to_regprocedure(f.name)::oid, 'EXECUTE') AS service_role,
       CASE WHEN to_regprocedure(f.name) IS NULL THEN '不存在' ELSE '存在' END AS 狀態
FROM (VALUES (1, 'public.check_ecard_cleanup_signature(text,text)'),
             (2, 'public.ecard_cleanup_signature(text)'),
             (3, 'public.check_ecard_cleanup_secret(text)')) AS f(n, name)
ORDER BY f.n;
