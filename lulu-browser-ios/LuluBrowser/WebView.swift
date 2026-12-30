import SwiftUI
import WebKit

struct WebView: UIViewRepresentable {
    @ObservedObject var store: Store
    func makeCoordinator() -> Coordinator { Coordinator(store: store) }
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let handler = GMHandler(); handler.store = store
        cfg.userContentController.add(handler, name: "gm")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        store.webView = wv
        if let u = store.activeURL { store.load(u) }
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let store: Store
        init(store: Store) { self.store = store }
        func sync(_ wv: WKWebView) {
            Task { @MainActor in
                store.canBack = wv.canGoBack; store.canForward = wv.canGoForward
                if let u = wv.url {
                    store.address = u.absoluteString
                    if store.data.tabs.indices.contains(store.data.activeTab) {
                        store.data.tabs[store.data.activeTab].url = u.absoluteString
                        store.data.tabs[store.data.activeTab].title = wv.title ?? ""
                        store.save()
                    }
                }
            }
        }
        func webView(_ wv: WKWebView, didFinish n: WKNavigation!) { sync(wv) }
        func webView(_ wv: WKWebView, didCommit n: WKNavigation!) { sync(wv) }
        func webView(_ wv: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame == nil, let u = action.request.url {
                Task { @MainActor in store.navigate(u.absoluteString) }
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
        func webView(_ wv: WKWebView, runJavaScriptAlertPanelWithMessage m: String,
                     initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
    }
}
