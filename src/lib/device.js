// iPadOS 13+ 的 Safari 把 UA 偽裝成桌機 Mac，所以除了 UA 字串比對，還要疊加
// 「有觸控點」這個訊號才抓得到 iPad；有觸控點的桌機/筆電極少見，這裡不追求
// 100% 精準，只求不誤判到絕大多數桌機瀏覽器
export function isIOSDevice() {
  const ua = navigator.userAgent || ''
  if (/iPad|iPhone|iPod/.test(ua)) return true
  const platform = navigator.platform || ''
  return navigator.maxTouchPoints > 0 && /Mac/.test(platform)
}
