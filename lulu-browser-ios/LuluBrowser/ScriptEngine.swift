import Foundation
import WebKit

enum ScriptEngine {
    // 桌面版强制桌面布局：很多站不看 UA，只按 viewport 宽度/触摸/平台判断手机版。
    // 改 viewport meta 为 1280 让响应式站走桌面断点（innerWidth 随之变 1280），
    // 同时伪造 navigator/screen/touch/userAgentData，JS 探测也认桌面。
    // initial-scale 必须按屏宽/1280 缩放（约 0.30），写 1 会让 1280 宽页面
    // 以 1:1 显示、巨大裁切只露一角；缩放后整页宽度刚好贴满屏幕，可捏合放大。
    static let desktopJS = """
    (function(){if(window.__orangeDesktop)return;window.__orangeDesktop=1;
    var SW=screen.width||390,SH=screen.height||844;
    var UA='Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15';
    function def(o,k,v){try{Object.defineProperty(o,k,{get:function(){return v},configurable:true})}catch(e){}}
    def(navigator,'userAgent',UA);def(navigator,'appVersion',UA.slice(8));
    def(navigator,'platform','MacIntel');def(navigator,'vendor','Apple Computer, Inc.');
    def(navigator,'maxTouchPoints',0);
    try{delete window.ontouchstart}catch(e){}
    if(navigator.userAgentData){var uad={brands:[{brand:'Safari',version:'17'}],mobile:false,platform:'macOS',
      getHighEntropyValues:function(){return Promise.resolve({brands:this.brands,mobile:false,platform:'macOS',platformVersion:'14.4.0',architecture:'arm',bitness:'64',model:'',uaFullVersion:'17.4'})},
      toJSON:function(){return{brands:this.brands,mobile:false,platform:'macOS'}}};def(navigator,'userAgentData',uad);}
    def(screen,'width',1440);def(screen,'height',900);def(screen,'availWidth',1440);def(screen,'availHeight',860);
    var mm=window.matchMedia.bind(window);
    window.matchMedia=function(q){try{var s=String(q)
      .replace(/\\(pointer:\\s*coarse\\)/gi,'(pointer: coarse) and (pointer: fine)')
      .replace(/\\(hover:\\s*none\\)/gi,'(hover: none) and (hover: hover)');return mm(s)}catch(e){return mm(q)}};
    function fixViewport(){try{var m=document.querySelector('meta[name="viewport"]');
      if(!m){m=document.createElement('meta');m.name='viewport';(document.head||document.documentElement).appendChild(m)}
      var land=Math.abs(window.orientation||0)===90;
      var dw=land?Math.max(SW,SH):Math.min(SW,SH);
      var s=Math.round(dw/1280*10000)/10000;
      var c='width=1280, initial-scale='+s+', minimum-scale='+(Math.round(s*5000)/10000)+', maximum-scale=5, user-scalable=yes';
      if(m.getAttribute('content')!==c)m.setAttribute('content',c)}catch(e){}}
    fixViewport();
    var obs=null;try{obs=new MutationObserver(fixViewport);
      obs.observe(document.documentElement,{childList:true,subtree:true})}catch(e){}
    window.addEventListener('orientationchange',function(){setTimeout(fixViewport,300)});
    document.addEventListener('DOMContentLoaded',function(){fixViewport();
      setTimeout(function(){fixViewport();if(obs)obs.disconnect()},1500)});})();
    """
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
        let key = "\(store.injectionRevision)|\(store.sniffEnabled)|\(store.desktopMode)|\(applicable.joined(separator: ","))|\(isStorePage)|\(store.nativeExtKeys.sorted().joined(separator: ","))"
        let cc = wv.configuration.userContentController
        cc.removeAllUserScripts()
        if key == cacheKey {
            for sc in cacheScripts { cc.addUserScript(sc) }
            store.menuCommands = []
            return
        }
        var built: [WKUserScript] = []
        func add(_ sc: WKUserScript) { built.append(sc); cc.addUserScript(sc) }
        // 桌面版伪造脚本最先注入，用户脚本/扩展看到的也是桌面环境
        if store.desktopMode { add(WKUserScript(source: Self.desktopJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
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
        for ext in store.data.extensions where ext.enabled && !ext.contentJS.isEmpty && !store.nativeExtKeys.contains(ext.packageDir) {
            add(WKUserScript(source: ExtensionInstaller.chromeShim(extID: ext.extID),
                                          injectionTime: .atDocumentStart, forMainFrameOnly: false))
            add(WKUserScript(source: ExtensionInstaller.guardedJS(ext),
                                          injectionTime: ext.runAt.contains("start") ? .atDocumentStart : .atDocumentEnd,
                                          forMainFrameOnly: false))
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
