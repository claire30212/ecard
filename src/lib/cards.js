import { supabase } from './supabase'

// 照片欄位送這個值，資料庫函式會維持原本的照片（見 migration-r13-step1.sql）。
// 換掉或刪掉的照片檔案由資料庫自動通知伺服器清除，前端不用處理
const KEEP_PHOTO = '__keep__'

// 三種連結（訪客／收件人／管理）開卡都走這支函式：一定要有卡片 id 才讀得到
// 那一張卡片跟它的留言，不再直接查詢視圖或留言表。收件人金鑰在資料庫裡比對，
// 只回傳 view_mode（guest／recipient），前端拿不到 recipient_key 原始值。
// 找不到卡片時回傳 null
export async function fetchCard({ cardId, recipientKey }) {
  const { data, error } = await supabase.rpc('get_ecard', {
    p_card_id: cardId,
    p_recipient_key: recipientKey || null,
  })
  if (error) throw error
  if (!data) return null
  return { card: data.card, messages: data.messages, isRecipient: data.view_mode === 'recipient' }
}

// 管理連結驗證改走 SECURITY DEFINER 函式比對 admin_key，比對成功才回傳卡片資料，
// 前端不再直接查表撈 admin_key
export async function verifyAdminKey({ cardId, adminKey }) {
  const { data, error } = await supabase
    .rpc('verify_admin_key', { p_card_id: cardId, p_admin_key: adminKey })
    .maybeSingle()
  if (error) throw error
  return data || null
}

export async function createCard(payload) {
  const { data, error } = await supabase
    .from('ecard_cards')
    .insert(payload)
    .select('id, admin_key, recipient_key')
    .single()
  if (error) throw error
  return data
}

// 資料庫因為建卡數量已達上限而拒絕時，回傳可以直接顯示的說明；其他錯誤回傳 null
export function cardLimitText(err) {
  if (err?.message?.includes('ecard_card_limit_account')) return '你在 24 小時內已經建立 10 張卡片，達到上限了，請明天再試'
  if (err?.message?.includes('ecard_card_limit_site')) return '今天建立卡片的人太多，已達全站上限，請明天再試'
  return null
}

// 「我的卡片」列表：RLS 已限定只能查到 creator_id = auth.uid() 的卡片。
// 留言表不開放直接讀取，留言數另外用函式取得（函式只會算登入者自己的卡片）
export async function fetchMyCards() {
  const [cardsResult, countsResult] = await Promise.all([
    supabase
      .from('ecard_cards')
      .select('id, category, style, recipient_name, admin_key, recipient_key, created_at')
      .order('created_at', { ascending: false }),
    supabase.rpc('get_my_ecard_message_counts'),
  ])
  if (cardsResult.error) throw cardsResult.error
  if (countsResult.error) throw countsResult.error
  const counts = new Map(countsResult.data.map((row) => [row.card_id, row.message_count]))
  return cardsResult.data.map((row) => ({ ...row, messageCount: counts.get(row.id) ?? 0 }))
}

// 「我的卡片」列表用登入身份刪除自己的卡片：RLS 直接用 auth.uid() = creator_id
// 判斷權限（R10 新增的 policy），不用像留言刪除那樣額外走 admin_key。
// ecard_messages 對 ecard_cards 的外鍵是 ON DELETE CASCADE，刪卡片時底下的
// 留言會由資料庫自動一併清除
export async function deleteCard(cardId) {
  // 特地帶 .select('id') 確認真的刪到列：純 .delete() 在 RLS 擋下、0 筆符合
  // 條件時不會回傳錯誤，會誤以為刪除成功，帶 select 才能看到實際刪了幾筆
  const { data, error } = await supabase.from('ecard_cards').delete().eq('id', cardId).select('id')
  if (error) throw error
  if (!data || data.length === 0) throw new Error('刪除失敗，請確認這張卡片是否為你本人建立')
}

// 資料庫因為照片已達上限而拒絕（可能是別人剛好先送出最後一張）
export function isPhotoLimitError(err) {
  return Boolean(err?.message?.includes('ecard_photo_limit'))
}

// 留言表只開放新增、不開放讀取，所以不能用 .select() 把剛新增的那一列讀回來。
// id 和 layout_seed 由前端產生再寫入，畫面直接用同一份資料顯示，
// 重新整理後排列位置才會一致
export async function addMessage({ cardId, authorName, content, photoUrl, stickerId, stickerColor }) {
  const now = new Date().toISOString()
  const row = {
    id: crypto.randomUUID(),
    card_id: cardId,
    author_name: authorName,
    content,
    photo_url: photoUrl,
    layout_seed: Math.random(),
    sticker_id: stickerId || null,
    sticker_color: stickerId ? stickerColor || null : null,
  }
  const { error } = await supabase.from('ecard_messages').insert(row)
  if (error) throw error
  return { ...row, created_at: now, updated_at: now }
}

// 管理模式「裝飾卡片」／「編輯卡片設定」都走這支 SECURITY DEFINER 函式，
// 兩個 Modal 各自只改自己負責的欄位，其餘欄位用卡片目前的值原樣帶入送出。
// 封面例外：沒有更換就不要傳 coverPhotoUrl，避免舊分頁把已刪除的照片網址寫回去
export async function editCardSettings({
  cardId,
  adminKey,
  style,
  coverPhotoUrl,
  blessingMessage,
  showBlessing,
  creatorSignature,
  showSignature,
  colorTheme,
  colorAdjust,
  decorations,
  layoutStyle,
}) {
  const { data, error } = await supabase.rpc('edit_card_settings', {
    p_card_id: cardId,
    p_admin_key: adminKey,
    p_style: style,
    p_cover_photo_url: coverPhotoUrl === undefined ? KEEP_PHOTO : coverPhotoUrl,
    p_blessing_message: blessingMessage,
    p_show_blessing: showBlessing,
    p_creator_signature: creatorSignature,
    p_show_signature: showSignature,
    p_color_theme: colorTheme,
    p_color_adjust: colorAdjust,
    p_decorations: decorations,
    p_layout_style: layoutStyle,
  })
  if (error) throw error
  return data === true
}

// photoUrl 不傳代表照片維持不變，null 代表移除照片
export async function editMessage({ messageId, adminKey, content, photoUrl }) {
  const { data, error } = await supabase.rpc('edit_message', {
    p_message_id: messageId,
    p_admin_key: adminKey,
    p_content: content,
    p_photo_url: photoUrl === undefined ? KEEP_PHOTO : photoUrl,
  })
  if (error) throw error
  return data === true
}

export async function deleteMessage({ messageId, adminKey }) {
  const { data, error } = await supabase.rpc('delete_message', {
    p_message_id: messageId,
    p_admin_key: adminKey,
  })
  if (error) throw error
  return data === true
}
