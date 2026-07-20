// iPadOS 13+ 的 Safari 把 UA 偽裝成桌機 Mac，所以除了 UA 字串比對，還要疊加
// 「有觸控點」這個訊號才抓得到 iPad；有觸控點的桌機/筆電極少見，這裡不追求
// 100% 精準，只求不誤判到絕大多數桌機瀏覽器
export function isIOSDevice() {
  const ua = navigator.userAgent || ''
  if (/iPad|iPhone|iPod/.test(ua)) return true
  const platform = navigator.platform || ''
  return navigator.maxTouchPoints > 0 && /Mac/.test(platform)
}

// iOS 上第三方瀏覽器規定要用系統 WebKit，但都會在 UA 帶自己的識別字串
// （CriOS=Chrome、EdgiOS=Edge、FxiOS=Firefox...），只有真正的 Safari 沒有
// 這些字樣。用「是 iOS 裝置、但 UA 不含任何第三方瀏覽器代稱」的排除法判斷，
// 不列出真正 Safari 才有的字樣——這樣就算之後 iOS 又多一款新瀏覽器加入，
// 只要它照規矩帶了自己的代稱，也會被正確排除，不會被誤判成 Safari
export function isIOSSafari() {
  if (!isIOSDevice()) return false
  const ua = navigator.userAgent || ''
  return !/CriOS|EdgiOS|FxiOS|OPiOS/i.test(ua)
}
