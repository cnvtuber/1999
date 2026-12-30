import Foundation
import WebKit

enum ScriptEngine {
    static func shim(scriptName: String, values: [String: String]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: values)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let name = scriptName.replacingOccurrences(of: "'", with: "\\'")
        return """
        (function(){
          const __vals = \(json); const __name = '\(name)'; const __cb = {};
          window.__gmCallback = function(id, payload){ const f = __cb[id]; if(f){ delete __cb[id]; f(payload); } };
          window.GM_getValue = (k, d) => (k in __vals ? JSON.parse(__vals[k]) : d);
          window.GM_setValue = (k, v) => { __vals[k] = JSON.stringify(v);
            window.webkit.messageHandlers.gm.postMessage({type:'set', script:__name, key:k, value:JSON.stringify(v)}); };
          window.GM_deleteValue = (k) => { delete __vals[k];
            window.webkit.messageHandlers.gm.postMessage({type:'delete', script:__name, key:k}); };
          window.GM_listValues = () => Object.keys(__vals);
          window.GM_addStyle = (css) => { const s = document.createElement('style'); s.textContent = css;
            (document.head || document.documentElement).appendChild(s); return s; };
          window.GM_registerMenuCommand = (title, fn) => { const id = 'm' + Math.random().toString(36).slice(2);
            __cb[id] = fn; window.__gmMenu = window.__gmMenu || {}; window.__gmMenu[id] = fn;
            window.webkit.messageHandlers.gm.postMessage({type:'menu', script:__name, title:title, id:id}); };
          window.GM_xmlhttpRequest = (o) => { const id = 'x' + Math.random().toString(36).slice(2);
            __cb[id] = (p) => { const r = {status:p.status, responseText:p.body, response:p.body, finalUrl:p.url};
              if (p.status >= 200 && p.status < 400) { o.onload && o.onload(r); } else { o.onerror ? o.onerror(r) : (o.onload && o.onload(r)); } };
            window.webkit.messageHandlers.gm.postMessage({type:'xhr', id:id, url:o.url, method:o.method||'GET',
              headers:o.headers||{}, data:o.data||null}); };
          window.GM_log = (m) => window.webkit.messageHandlers.gm.postMessage({type:'log', script:__name, message:String(m)});
          window.unsafeWindow = window;
        })();
        """
    }
    @MainActor static func installAll(into wv: WKWebView, store: Store) {
        install(into: wv, url: wv.url ?? store.activeURL ?? URL(string: "about:blank")!, store: store)
    }
    // 注入脚本缓存：每次导航都重拼全部扩展 JS（可达 MB 级）是卡顿来源，
    // 按 revision+适用脚本集合缓存 WKUserScript 数组复用。
    @MainActor private static var cacheKey = ""
    @MainActor private static var cacheScripts: [WKUserScript] = []
    @MainActor static func install(into wv: WKWebView, url: URL, store: Store) {
        let applicable = store.data.scripts.filter { $0.enabled && $0.applies(to: url) }.map { $0.id.uuidString }
        let isStorePage = url.host == "chromewebstore.google.com"
        let key = "\(store.injectionRevision)|\(store.sniffEnabled)|\(applicable.joined(separator: ","))|\(isStorePage)"
        let cc = wv.configuration.userContentController
        cc.removeAllUserScripts()
        if key == cacheKey {
            for sc in cacheScripts { cc.addUserScript(sc) }
            store.menuCommands = []
            return
        }
        var built: [WKUserScript] = []
        func add(_ sc: WKUserScript) { built.append(sc); cc.addUserScript(sc) }
        if store.sniffEnabled { add(WKUserScript(source: VideoSniffer.js, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        store.menuCommands = []
        for s in store.data.scripts where s.enabled && s.applies(to: url) {
            let prefix = s.name + "::"
            let vals = Dictionary(uniqueKeysWithValues: store.data.gmValues.filter { $0.key.hasPrefix(prefix) }
                .map { (String($0.key.dropFirst(prefix.count)), $0.value) })
            let time: WKUserScriptInjectionTime = s.runAt.contains("start") ? .atDocumentStart : .atDocumentEnd
            add(WKUserScript(source: shim(scriptName: s.name, values: vals), injectionTime: .atDocumentStart, forMainFrameOnly: false))
            add(WKUserScript(source: s.code, injectionTime: time, forMainFrameOnly: false))
        }
        // 扩展：全部注入 + JS 运行时按 location 匹配守卫。
        // 这样站内跳转/刷新/重定向到新域名也生效，不再只认首次 load 的 URL。
        for ext in store.data.extensions where ext.enabled && !ext.contentJS.isEmpty {
            add(WKUserScript(source: ExtensionInstaller.chromeShim(extID: ext.extID),
                                          injectionTime: .atDocumentStart, forMainFrameOnly: false))
            add(WKUserScript(source: ExtensionInstaller.guardedJS(ext),
                                          injectionTime: ext.runAt.contains("start") ? .atDocumentStart : .atDocumentEnd,
                                          forMainFrameOnly: false))
        }
        if isStorePage {
            add(WKUserScript(source: ExtensionInstaller.storePageJS,
                             injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        cacheKey = key; cacheScripts = built
    }
}

final class GMHandler: NSObject, WKScriptMessageHandler {
    weak var store: Store?
    func userContentController(_ c: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let body = msg.body as? [String: Any], let type = body["type"] as? String else { return }
        Task { @MainActor in
            guard let store else { return }
            switch type {
            case "set":
                if let s = body["script"] as? String, let k = body["key"] as? String, let v = body["value"] as? String {
                    store.data.gmValues["\(s)::\(k)"] = v; store.save()
                }
            case "delete":
                if let s = body["script"] as? String, let k = body["key"] as? String {
                    store.data.gmValues.removeValue(forKey: "\(s)::\(k)"); store.save()
                }
            case "menu":
                if let s = body["script"] as? String, let t = body["title"] as? String {
                    store.menuCommands.append((s, t))
                }
            case "log":
                store.consoleLog.append("[\(body["script"] ?? "")] \(body["message"] ?? "")")
            case "video":
                if let u = body["url"] as? String, !store.videos.contains(where: { $0.url == u }) {
                    let v = FoundVideo(url: u, kind: body["kind"] as? String ?? "video", playing: body["playing"] as? Bool ?? false)
                    if v.playing { store.videos.insert(v, at: 0) } else { store.videos.append(v) }
                }
            case "installExt":
                if let id = body["id"] as? String { await store.installExtensionFromStore(id: id) }
            case "xhr":
                await xhr(body, store: store)
            default: break
            }
        }
    }
    @MainActor func xhr(_ body: [String: Any], store: Store) async {
        guard let id = body["id"] as? String, let urlStr = body["url"] as? String, let url = URL(string: urlStr) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = body["method"] as? String ?? "GET"
        if let h = body["headers"] as? [String: String] { for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) } }
        if let d = body["data"] as? String { req.httpBody = d.data(using: .utf8) }
        var status = 0; var text = ""
        if let (data, resp) = try? await URLSession.shared.data(for: req) {
            status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            text = String(data: data, encoding: .utf8) ?? ""
        }
        let payload: [String: Any] = ["status": status, "body": text, "url": urlStr]
        if let d = try? JSONSerialization.data(withJSONObject: payload), let j = String(data: d, encoding: .utf8) {
            _ = try? await store.webView?.evaluateJavaScript("window.__gmCallback('\(id)', \(j))")
        }
    }
}
