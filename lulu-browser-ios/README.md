# 噜噜浏览器 🍊
原生 SwiftUI + WKWebView iOS 浏览器，支持油猴脚本（新建/粘贴/导入 .user.js/链接安装，@match/@include/@exclude，GM_getValue/setValue/addStyle/xmlhttpRequest/registerMenuCommand）。
GitHub Actions 自动编译未签名 IPA（artifact 下载），用 ESign 等签名安装。


## 谷歌收藏夹同步
收藏夹页有同步开关与状态。真同步：Google Cloud Console 建 iOS 类型 OAuth 客户端（Bundle ID `com.lulu.browser`），把 Client ID 粘进 App 一次，登录后收藏夹+脚本同步到 Drive appDataFolder（lulu-sync.json），改动自动同步。免登录：Chrome 收藏 HTML/JSON 导入导出。
