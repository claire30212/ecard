-- 還原第 1 步：移除新增的 2 個函式，資料不受影響
-- 注意：網站改用新函式並部署之後，不能單獨執行這段，要先把網站退回舊版
DROP FUNCTION IF EXISTS public.get_ecard(UUID, TEXT);
DROP FUNCTION IF EXISTS public.get_my_ecard_message_counts();
NOTIFY pgrst, 'reload schema';
