-- 還原 R13 第 1 步和第 1b 步
-- 順序：先執行 step2-rollback，並把前端退回舊版，最後才能執行這份。
-- 新版前端會送出 '__keep__'，舊函式看不懂，會把它當成照片網址存進去
-- 待刪清單會一併移除；若裡面還有失敗紀錄，請先匯出
-- 不會移除 pg_net 擴充功能：留著沒有影響，也避免其他功能之後用到時被連帶移除
BEGIN;
DROP FUNCTION IF EXISTS public.check_ecard_cleanup_signature(TEXT, TEXT);
DROP FUNCTION IF EXISTS public.ecard_cleanup_signature(TEXT);
DROP FUNCTION IF EXISTS public.check_ecard_cleanup_secret(TEXT);
DELETE FROM vault.secrets WHERE name = 'ecard_cleanup_secret';
DROP FUNCTION IF EXISTS public.claim_ecard_photo_deletions(INT);
DROP FUNCTION IF EXISTS public.finish_ecard_photo_deletion(TEXT, TEXT);
DROP FUNCTION IF EXISTS public.ecard_photo_path(TEXT);
DROP TABLE IF EXISTS public.ecard_photo_deletions;

CREATE OR REPLACE FUNCTION edit_message(
  p_message_id UUID, p_admin_key UUID, p_content TEXT, p_photo_url TEXT
) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE key_matches BOOLEAN;
BEGIN
  SELECT (c.admin_key = p_admin_key) INTO key_matches
  FROM ecard_messages m JOIN ecard_cards c ON c.id = m.card_id
  WHERE m.id = p_message_id;
  IF key_matches IS NOT TRUE THEN RETURN false; END IF;
  UPDATE ecard_messages SET content = p_content, photo_url = p_photo_url, updated_at = now()
  WHERE id = p_message_id;
  RETURN true;
END; $$;

CREATE OR REPLACE FUNCTION edit_card_settings(
  p_card_id UUID, p_admin_key UUID,
  p_style TEXT, p_cover_photo_url TEXT,
  p_blessing_message TEXT, p_show_blessing BOOLEAN,
  p_creator_signature TEXT, p_show_signature BOOLEAN,
  p_color_theme TEXT, p_color_adjust FLOAT, p_decorations JSONB,
  p_layout_style TEXT
) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE key_matches BOOLEAN;
BEGIN
  SELECT (admin_key = p_admin_key) INTO key_matches
  FROM ecard_cards WHERE id = p_card_id;
  IF key_matches IS NOT TRUE THEN RETURN false; END IF;

  UPDATE ecard_cards SET
    style = p_style, cover_photo_url = p_cover_photo_url,
    blessing_message = p_blessing_message, show_blessing = p_show_blessing,
    creator_signature = p_creator_signature, show_signature = p_show_signature,
    color_theme = p_color_theme, color_adjust = p_color_adjust, decorations = p_decorations,
    layout_style = p_layout_style
  WHERE id = p_card_id;
  RETURN true;
END; $$;
COMMIT;
