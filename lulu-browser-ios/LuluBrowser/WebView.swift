import SwiftUI
import WebKit

// 每个标签独立 WKWebView 常驻内存：切换只显示/隐藏，不销毁不重载，
// 视频播放、表单、滚动位置全部保留。仅关闭标签时销毁。
struct TabWebViews: UIViewRepresentable {
    @ObservedObject var store: Store
    final class Coord { var lastActiveID: UUID? }
    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.backgroundColor = .systemBackground; return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        let activeID = store.activeTab?.id
        for (id, wv) in store.tabWebViews where wv.superview !== v {
            wv.frame = v.bounds
            wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.addSubview(wv)
            if id != activeID { wv.isHidden = true }
        }
        let coord = context.coordinator
        guard coord.lastActiveID != activeID else {
            // 同一标签的常规刷新：只保证当前页可见，不打断进行中的过渡
            if let id = activeID, let wv = store.tabWebViews[id], wv.alpha >= 1 {
                wv.isHidden = false; v.bringSubviewToFront(wv)
            }
            return
        }
        let oldWV = coord.lastActiveID.flatMap { store.tabWebViews[$0] }
        coord.lastActiveID = activeID
        guard let id = activeID, let newWV = store.tabWebViews[id] else {
            // 切到起始页（无 WebView）：旧页柔和淡出，起始页由 SwiftUI 过渡接管
            if let oldWV, !oldWV.isHidden {
                UIView.animate(withDuration: 0.28, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState]) {
                    oldWV.alpha = 0
                } completion: { _ in
                    oldWV.isHidden = true; oldWV.alpha = 1; oldWV.transform = .identity
                }
            }
            return
        }
        // 标签切换：新页淡入+轻微放大回正，旧页淡出，spring 曲线不僵硬
        newWV.isHidden = false
        newWV.alpha = 0
        newWV.transform = CGAffineTransform(scaleX: 0.985, y: 0.985)
        v.bringSubviewToFront(newWV)
        UIView.animate(withDuration: 0.40, delay: 0,
                       usingSpringWithDamping: 0.86, initialSpringVelocity: 0.4,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            newWV.alpha = 1
            newWV.transform = .identity
            if let oldWV, oldWV !== newWV { oldWV.alpha = 0 }
        } completion: { _ in
            newWV.alpha = 1; newWV.transform = .identity
            if let oldWV, oldWV !== newWV {
                oldWV.isHidden = true; oldWV.alpha = 1; oldWV.transform = .identity
            }
            for (tid, wv) in store.tabWebViews where tid != id && wv !== oldWV {
                wv.isHidden = true
            }
        }
    }
}

final class TabCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    let store: Store
    let tabID: UUID
    private var obs: [NSKeyValueObservation] = []
    private var lastFaviconHost = ""
    private var lastSyncedURL = ""
    init(store: Store, tabID: UUID) { self.store = store; self.tabID = tabID }
    var isActive: Bool { store.activeTab?.id == tabID }
    @objc func pullRefresh(_ r: UIRefreshControl) {
        store.tabWebViews[tabID]?.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { r.endRefreshing() }
    }
    func observe(_ wv: WKWebView) {
        obs.append(wv.observe(\.estimatedProgress) { [weak self] w, _ in
            let p = w.estimatedProgress; let loading = w.isLoading
            Task { @MainActor in
                guard let self, self.isActive else { return }
                if abs(self.store.progress - p) > 0.02 || p >= 1 { self.store.progress = p }
                if self.store.isLoading != loading { self.store.isLoading = loading }
            }
        })
        obs.append(wv.observe(\.isLoading) { [weak self] w, _ in
            Task { @MainActor in if let self, self.isActive { self.store.isLoading = w.isLoading } }
        })
        // 商店等 SPA 站内跳转只改 history 不触发导航回调，必须监听 url 变化同步标签地址，
        // 否则 activeURL 停在首页，商店详情页安装按钮条件不成立、按钮消失。
        obs.append(wv.observe(\.url) { [weak self] w, _ in
            guard let self, let u = w.url, u.absoluteString != self.lastSyncedURL else { return }
            self.sync(w, record: false)
        })
        obs.append(wv.observe(\.title) { [weak self] w, _ in
            let t = w.title ?? ""
            Task { @MainActor in
                guard let self else { return }
                if let i = self.store.data.tabs.firstIndex(where: { $0.id == self.tabID }) {
                    self.store.data.tabs[i].title = t
                }
                if self.isActive, self.store.pageTitle != t { self.store.pageTitle = t }
            }
        })
    }
    func sync(_ wv: WKWebView, record: Bool) {
        Task { @MainActor in
            if let u = wv.url, u.scheme == "http" || u.scheme == "https" {
                lastSyncedURL = u.absoluteString
                if let i = store.data.tabs.firstIndex(where: { $0.id == tabID }) {
                    store.data.tabs[i].url = u.absoluteString
                    store.data.tabs[i].title = wv.title ?? ""
                }
                if record, !(store.data.tabs.first { $0.id == tabID }?.isPrivate ?? false) {
                    store.recordHistory(title: wv.title ?? "", url: u)
                } else { store.save() }
            }
            if #available(iOS 18.4, *), let host = store.webExtHost as? OrangeWebExtensionHost {
                host.didChangeTab(tabID)
            }
            guard isActive else { return }
            store.canBack = wv.canGoBack; store.canForward = wv.canGoForward
            store.isLoading = wv.isLoading; store.pageTitle = wv.title ?? ""
            if let u = wv.url, u.scheme == "http" || u.scheme == "https" {
                let host = u.host ?? u.absoluteString
                if store.address != host { store.address = host }
                if lastFaviconHost != host { lastFaviconHost = host; fetchFavicon(wv, page: u) }
            }
        }
    }
    func fetchFavicon(_ wv: WKWebView, page: URL) {
        let js = "(function(){var l=document.querySelector('link[rel~=\"icon\"]');return l?l.href:''})()"
        wv.evaluateJavaScript(js) { [weak self] v, _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                if let s = v as? String, !s.isEmpty { self.store.faviconURL = s }
                else if let host = page.host { self.store.faviconURL = "https://\(host)/favicon.ico" }
            }
        }
    }
    func webView(_ wv: WKWebView, didFinish n: WKNavigation!) {
        // 长按图片捕获钩子由 ScriptEngine 在 documentStart 常驻注入（所有 frame），
        // 不再 didFinish 后临时注入——SPA/iframe/未加载完时旧钩子根本不存在。
        sync(wv, record: true)
        if isActive { store.applyFont(); store.captureSnapshot() }
    }
    func webView(_ wv: WKWebView, didCommit n: WKNavigation!) { sync(wv, record: false) }
    func webView(_ wv: WKWebView, didFail n: WKNavigation!, withError e: Error) { sync(wv, record: false) }
    func webView(_ wv: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        // 桌面版 m.→www. 跳转失败（www 不存在）：回退原 m. 地址，桌面伪造脚本照样生效
        Task { @MainActor in
            if let orig = store.desktopFallback.removeValue(forKey: tabID) {
                ScriptEngine.install(into: wv, url: orig, store: store)
                wv.load(URLRequest(url: orig, cachePolicy: .reloadIgnoringLocalCacheData))
            } else { sync(wv, record: false) }
        }
    }
    func webView(_ wv: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame == nil, let u = action.request.url,
           u.scheme == "http" || u.scheme == "https" {
            let priv = store.data.tabs.first { $0.id == tabID }?.isPrivate ?? false
            Task { @MainActor in store.newTab(u.absoluteString, isPrivate: priv) }
            decisionHandler(.cancel); return
        }
        if action.targetFrame?.isMainFrame == true, let u = action.request.url,
           u.scheme == "http" || u.scheme == "https" {
            MainActor.assumeIsolated { ScriptEngine.install(into: wv, url: u, store: store) }
        }
        decisionHandler(.allow)
    }
    func webView(_ wv: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !response.canShowMIMEType, let u = response.response.url {
            Task { @MainActor in store.startDownload(u) }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ wv: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        let link = elementInfo.linkURL
        let priv = store.data.tabs.first { $0.id == tabID }?.isPrivate ?? false
        // 自定义兜底菜单刚弹过就不再叠原生菜单，避免双弹
        if Date().timeIntervalSince(store.customImageMenuAt) < 1.2 {
            completionHandler(nil); return
        }
        store.nativeContextMenuAt = Date()
        // 图片地址优先用 JS touchstart 回传的原生缓存，同步取用；
        // 旧版菜单弹出后才异步 evaluateJavaScript 回读，contextmenu 没触发/
        // 钩子没注入时读到空，图片又不是链接就 completion(nil) 走系统菜单没搜图。
        let linkImage = link.flatMap { u -> String? in
            ["jpg", "jpeg", "png", "gif", "webp", "bmp", "avif"].contains(u.pathExtension.lowercased())
                ? u.absoluteString : nil
        }
        if let img = store.freshContextImage ?? linkImage {
            completionHandler(makeContextMenu(img: img, link: link, priv: priv)); return
        }
        if link != nil {
            completionHandler(makeContextMenu(img: nil, link: link, priv: priv)); return
        }
        // 缓存没有再回读 JS（带时间戳防旧图），仍没有才走系统默认菜单
        wv.evaluateJavaScript("(window.__orangeCtxImg||'')+'|'+(window.__orangeCtxAt||0)") { [weak self] v, _ in
            guard let self else { completionHandler(nil); return }
            var img: String?
            if let s = v as? String, let bar = s.lastIndex(of: "|") {
                let url = String(s[..<bar])
                let at = Double(s[s.index(after: bar)...]) ?? 0
                if url.hasPrefix("http"), Date().timeIntervalSince1970 * 1000 - at < 15000 { img = url }
            }
            completionHandler(img.map { self.makeContextMenu(img: $0, link: link, priv: priv) })
        }
    }
    func makeContextMenu(img: String?, link: URL?, priv: Bool) -> UIContextMenuConfiguration {
        let store = self.store
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var items: [UIMenuElement] = []
            if let img {
                items.append(UIAction(title: "谷歌搜图", image: UIImage(systemName: "camera.viewfinder")) { _ in
                    Task { @MainActor in store.newTab(Store.googleImageSearchURL(img), isPrivate: priv) }
                })
                items.append(UIAction(title: "在新标签打开图片", image: UIImage(systemName: "photo")) { _ in
                    Task { @MainActor in store.newTab(img, isPrivate: priv) }
                })
                items.append(UIAction(title: "复制图片地址", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = img
                })
            }
            if let link {
                items.append(UIAction(title: "在新标签页打开", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    Task { @MainActor in store.newTab(link.absoluteString, isPrivate: priv) }
                })
                items.append(UIAction(title: "复制链接", image: UIImage(systemName: "link")) { _ in
                    UIPasteboard.general.string = link.absoluteString
                })
                items.append(UIAction(title: "下载链接", image: UIImage(systemName: "arrow.down.circle")) { _ in
                    Task { @MainActor in store.startDownload(link) }
                })
                items.append(UIAction(title: "分享链接", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    let vc = UIActivityViewController(activityItems: [link], applicationActivities: nil)
                    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                        .first?.windows.first?.rootViewController?.present(vc, animated: true)
                })
            }
            return UIMenu(title: img ?? link?.absoluteString ?? "", children: items)
        }
    }
    func webView(_ wv: WKWebView, runJavaScriptAlertPanelWithMessage m: String,
                 initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
    func webView(_ wv: WKWebView, runJavaScriptConfirmPanelWithMessage m: String,
                 initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { completionHandler(true) }
}
