// 刪除「待刪清單」裡的照片檔案，只給資料庫呼叫（見 migration-r13-step2.sql）。
// 呼叫時要帶時間和簽章，由資料庫用 Vault 裡的密鑰核對；不符或超過 5 分鐘就回 401，
// 什麼都不做。密鑰不會送到這裡。
// 部署時 Supabase 內建的 JWT 驗證要關閉，因為這裡用的是自己的簽章，不是 JWT。
// 不接受檔名：只處理資料庫已驗證過 admin_key 或登入身分後寫進清單的檔案。
// 金鑰由 Supabase 自動提供，不寫在程式裡
const BUCKET = 'ecard-photos'
const BATCH = 50
const MAX_BATCHES = 6

function secretKey(): string {
  const keys = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}')
  const key = keys.default || Object.values(keys)[0] || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!key) throw new Error('missing secret key')
  return key as string
}

async function call(method: string, path: string, body: unknown) {
  const key = secretKey()
  const headers: Record<string, string> = { apikey: key, 'Content-Type': 'application/json' }
  // 舊式金鑰是 JWT，要另外放在 Authorization；新式 sb_secret_ 只能放 apikey
  if (!key.startsWith('sb_')) headers.Authorization = `Bearer ${key}`
  const res = await fetch(`${Deno.env.get('SUPABASE_URL')}${path}`, {
    method,
    headers,
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  })
  const text = await res.text()
  if (!res.ok) throw new Error(`HTTP ${res.status} ${text.slice(0, 300)}`)
  return text ? JSON.parse(text) : null
}

async function isAuthorized(req: Request): Promise<boolean> {
  const time = req.headers.get('x-cleanup-time') || ''
  const signature = req.headers.get('x-cleanup-signature') || ''
  // 格式不對就直接拒絕，不用為了亂猜的請求查資料庫
  if (!/^[0-9]{10}$/.test(time) || !/^[0-9a-f]{64}$/.test(signature)) return false
  const body = { p_time: time, p_signature: signature }
  return (await call('POST', '/rest/v1/rpc/check_ecard_cleanup_signature', body)) === true
}

async function removeFile(path: string) {
  const removed = await call('DELETE', `/storage/v1/object/${BUCKET}`, { prefixes: [path] })
  if (removed.some((o: { name: string }) => o.name === path)) return
  // Storage 找不到檔案時也會回報成功，只是清單是空的，所以再確認一次檔案真的不在
  const [folder, name] = path.split('/')
  const found = await call('POST', `/storage/v1/object/list/${BUCKET}`, { prefix: folder, search: name, limit: 1 })
  if (found.length > 0) throw new Error('Storage 回報成功，但檔案還在')
}

async function processOne(path: string): Promise<boolean> {
  let error: string | null = null
  try {
    await removeFile(path)
  } catch (err) {
    error = String((err as Error)?.message || err)
    console.error('photo delete failed', path, error)
  }
  await call('POST', '/rest/v1/rpc/finish_ecard_photo_deletion', { p_path: path, p_error: error })
  return error === null
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') return Response.json({ error: 'method not allowed' }, { status: 405 })
  let deleted = 0
  let failed = 0
  try {
    if (!(await isAuthorized(req))) return Response.json({ error: 'unauthorized' }, { status: 401 })
    for (let i = 0; i < MAX_BATCHES; i++) {
      const paths: string[] = await call('POST', '/rest/v1/rpc/claim_ecard_photo_deletions', { p_limit: BATCH })
      for (let j = 0; j < paths.length; j += 10) {
        // 個別檔案回報結果失敗時不影響其他檔案；沒回報的會留在清單，下次重試
        const results = await Promise.allSettled(paths.slice(j, j + 10).map(processOne))
        for (const r of results) {
          if (r.status === 'fulfilled' && r.value) deleted++
          else failed++
        }
      }
      if (paths.length < BATCH) break
    }
    return Response.json({ deleted, failed })
  } catch (err) {
    console.error('photo cleanup error', err)
    return Response.json({ error: 'cleanup failed' }, { status: 500 })
  }
})
