import SwiftUI
import WebKit

struct WebView: UIViewRepresentable {
    @ObservedObject var store: Store
    func makeCoordinator() -> Coordinator { Coordinator(store: store) }
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        if store.isPrivate { cfg.websiteDataStore = .nonPersistent() }
        let handler = GMHandler(); handler.store = store
        cfg.userContentController.add(handler, name: "gm")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        wv.scrollView.backgroundColor = .systemBackground
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.pullRefresh(_:)), for: .valueChanged)
        wv.scrollView.refreshControl = refresh
        context.coordinator.observe(wv)
        store.webView = wv
        store.refreshContentRules()
        store.applyUA()
        if let u = store.activeURL { store.load(u) }
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let store: Store
        private var obs: [NSKeyValueObservation] = []
        private var lastFaviconHost = ""
        init(store: Store) { self.store = store }
        @objc func pullRefresh(_ r: UIRefreshControl) {
            store.webView?.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { r.endRefreshing() }
        }
        func observe(_ wv: WKWebView) {
            obs.append(wv.observe(\.estimatedProgress) { [weak self] w, _ in
                let p = w.estimatedProgress; let loading = w.isLoading
                Task { @MainActor in
                    guard let store = self?.store else { return }
                    if abs(store.progress - p) > 0.02 || p >= 1 { store.progress = p }
                    if store.isLoading != loading { store.isLoading = loading }
                }
            })
            obs.append(wv.observe(\.isLoading) { [weak self] w, _ in
                Task { @MainActor in self?.store.isLoading = w.isLoading }
            })
            obs.append(wv.observe(\.title) { [weak self] w, _ in
                let t = w.title ?? ""
                Task { @MainActor in if self?.store.pageTitle != t { self?.store.pageTitle = t } }
            })
        }
        func sync(_ wv: WKWebView, record: Bool) {
            Task { @MainActor in
                store.canBack = wv.canGoBack; store.canForward = wv.canGoForward
                store.isLoading = wv.isLoading; store.pageTitle = wv.title ?? ""
                if let u = wv.url, u.scheme == "http" || u.scheme == "https" {
                    if store.data.tabs.indices.contains(store.data.activeTab) {
                        store.data.tabs[store.data.activeTab].url = u.absoluteString
                        store.data.tabs[store.data.activeTab].title = wv.title ?? ""
                    }
                    let host = u.host ?? u.absoluteString
                    if store.address != host { store.address = host }
                    if record { store.recordHistory(title: wv.title ?? "", url: u) } else { store.save() }
                    if lastFaviconHost != host { lastFaviconHost = host; fetchFavicon(wv, page: u) }
                }
            }
        }
        func fetchFavicon(_ wv: WKWebView, page: URL) {
            let js = "(function(){var l=document.querySelector('link[rel~=\"icon\"]');return l?l.href:''})()"
            wv.evaluateJavaScript(js) { [weak self] v, _ in
                Task { @MainActor in
                    if let s = v as? String, !s.isEmpty { self?.store.faviconURL = s }
                    else if let host = page.host { self?.store.faviconURL = "https://\(host)/favicon.ico" }
                }
            }
        }
        func webView(_ wv: WKWebView, didFinish n: WKNavigation!) {
            sync(wv, record: true); store.applyFont(); store.captureSnapshot()
        }
        func webView(_ wv: WKWebView, didCommit n: WKNavigation!) { sync(wv, record: false) }
        func webView(_ wv: WKWebView, didFail n: WKNavigation!, withError e: Error) { sync(wv, record: false) }
        func webView(_ wv: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame == nil, let u = action.request.url,
               u.scheme == "http" || u.scheme == "https" {
                Task { @MainActor in store.newTab(u.absoluteString, isPrivate: store.isPrivate) }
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
            guard let link = elementInfo.linkURL else { completionHandler(nil); return }
            let store = self.store
            let cfg = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                let open = UIAction(title: "在新标签页打开", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    Task { @MainActor in store.newTab(link.absoluteString, isPrivate: store.isPrivate) }
                }
                let copy = UIAction(title: "复制链接", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = link.absoluteString
                }
                let dl = UIAction(title: "下载链接", image: UIImage(systemName: "arrow.down.circle")) { _ in
                    Task { @MainActor in store.startDownload(link) }
                }
                let share = UIAction(title: "分享链接", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    let vc = UIActivityViewController(activityItems: [link], applicationActivities: nil)
                    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                        .first?.windows.first?.rootViewController?.present(vc, animated: true)
                }
                return UIMenu(title: link.absoluteString, children: [open, copy, dl, share])
            }
            completionHandler(cfg)
        }
        func webView(_ wv: WKWebView, runJavaScriptAlertPanelWithMessage m: String,
                     initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
        func webView(_ wv: WKWebView, runJavaScriptConfirmPanelWithMessage m: String,
                     initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { completionHandler(true) }
    }
}
