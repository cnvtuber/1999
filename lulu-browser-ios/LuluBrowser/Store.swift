import Foundation
import WebKit
import Combine
import UIKit

enum SearchEngine: String, CaseIterable, Identifiable {
    case google = "Google", bing = "Bing", duckduckgo = "DuckDuckGo", baidu = "百度"
    var id: String { rawValue }
    func url(_ q: String) -> String {
        let e = q.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+#="))) ?? q
        switch self {
        case .google: return "https://www.google.com/search?q=\(e)"
        case .bing: return "https://www.bing.com/search?q=\(e)"
        case .duckduckgo: return "https://duckduckgo.com/?q=\(e)"
        case .baidu: return "https://www.baidu.com/s?wd=\(e)"
        }
    }
}

@MainActor final class Store: ObservableObject {
    @Published var data = Persisted()
    @Published var address = ""
    @Published var pageTitle = ""
    @Published var faviconURL: String?
    @Published var progress: Double = 0
    @Published var isLoading = false
    @Published var canBack = false
    @Published var canForward = false
    @Published var menuCommands: [(script: String, title: String)] = []
    @Published var consoleLog: [String] = []
    @Published var videos: [FoundVideo] = []
    @Published var sniffEnabled: Bool = UserDefaults.standard.bool(forKey: "sniffEnabled") {
        didSet { UserDefaults.standard.set(sniffEnabled, forKey: "sniffEnabled") }
    }
    @Published var desktopMode: Bool = UserDefaults.standard.bool(forKey: "desktopMode") {
        didSet { UserDefaults.standard.set(desktopMode, forKey: "desktopMode"); applyUA(); webView?.reload() }
    }
    @Published var fontScale: Double = UserDefaults.standard.object(forKey: "fontScale") as? Double ?? 1.0 {
        didSet { UserDefaults.standard.set(fontScale, forKey: "fontScale"); applyFont() }
    }
    @Published var appearance: String = UserDefaults.standard.string(forKey: "appearance") ?? "system" {
        didSet { UserDefaults.standard.set(appearance, forKey: "appearance") }
    }
    @Published var searchEngine: SearchEngine = SearchEngine(rawValue: UserDefaults.standard.string(forKey: "searchEngine") ?? "") ?? .google {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: "searchEngine") }
    }
    @Published var googleSync = GoogleSync()
    @Published var findRequested = false
    @Published var playingURL: URL?
    @Published var snapshots: [String: Data] = [:]
    @Published var isTranslated = false
    @Published var translateLang: String = UserDefaults.standard.string(forKey: "translateLang") ?? "zh-CN" {
        didSet { UserDefaults.standard.set(translateLang, forKey: "translateLang") }
    }
    @Published var translateEngine: String = UserDefaults.standard.string(forKey: "translateEngine") ?? "google" {
        didSet { UserDefaults.standard.set(translateEngine, forKey: "translateEngine") }
    }
    @Published var aiBaseURL: String = UserDefaults.standard.string(forKey: "aiBaseURL") ?? "https://freeapi.dgbmc.top/v1" {
        didSet { UserDefaults.standard.set(aiBaseURL, forKey: "aiBaseURL") }
    }
    @Published var aiModel: String = UserDefaults.standard.string(forKey: "aiModel") ?? "grok-4.7" {
        didSet { UserDefaults.standard.set(aiModel, forKey: "aiModel") }
    }
    @Published var aiKey: String = Keychain.get("aiTranslateKey") ?? "" {
        didSet { Keychain.set(aiKey, for: "aiTranslateKey") }
    }
    @Published var translateStatus = ""
    @Published var extInstallMessage = ""
    @Published var extInstalling = false
    // iOS 18.4+ WKWebExtension 真跑的扩展 packageDir 集合；命中的扩展不再走兼容层注入/DNR 翻译，避免双跑
    @Published var nativeExtKeys: Set<String> = []
    var webExtHost: AnyObject?
    func syncNativeExtensions() {
        if #available(iOS 18.4, *) {
            let host = (webExtHost as? OrangeWebExtensionHost) ?? OrangeWebExtensionHost()
            host.store = self; webExtHost = host; host.sync()
        }
    }
    func nativeHost() -> AnyObject? { syncNativeExtensions(); return webExtHost }
    var injectionRevision = 0
    private var saveWork: DispatchWorkItem?
    private var rulesTask: Task<Void, Never>?
    private var rulesGeneration = 0
    private var lastSnapshotAt: [String: Date] = [:]
    // 每标签一个常驻 WKWebView，切换不销毁不重载
    var tabWebViews: [UUID: WKWebView] = [:]
    var tabCoordinators: [UUID: TabCoordinator] = [:]
    var webView: WKWebView? { activeTab.flatMap { tabWebViews[$0.id] } }
    @MainActor func webViewForActiveTab() -> WKWebView? {
        guard let tab = activeTab else { return nil }
        if let wv = tabWebViews[tab.id] { return wv }
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        if tab.isPrivate { cfg.websiteDataStore = .nonPersistent() }
        else if #available(iOS 18.4, *), let host = nativeHost() as? OrangeWebExtensionHost {
            cfg.webExtensionController = host.controller
        }
        let handler = GMHandler(); handler.store = self
        cfg.userContentController.add(handler, name: "gm")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        let coord = TabCoordinator(store: self, tabID: tab.id)
        wv.navigationDelegate = coord; wv.uiDelegate = coord
        wv.allowsBackForwardNavigationGestures = true
        wv.scrollView.backgroundColor = .systemBackground
        let refresh = UIRefreshControl()
        refresh.addTarget(coord, action: #selector(TabCoordinator.pullRefresh(_:)), for: .valueChanged)
        wv.scrollView.refreshControl = refresh
        coord.observe(wv)
        tabWebViews[tab.id] = wv; tabCoordinators[tab.id] = coord
        if #available(iOS 18.4, *), let host = webExtHost as? OrangeWebExtensionHost {
            host.didOpenTab(tab.id); host.didActivateTab(tab.id)
        }
        applyUA(); refreshContentRules()
        objectWillChange.send()
        return wv
    }
    // 已编译的扩展网络拦截规则（WKContentRuleList），key=扩展 id
    var compiledRuleLists: [String: WKContentRuleList] = [:]
    // 把已启用扩展的 DNR 翻译规则编译并挂到 WebView；开关/删除后重挂。
    // 编译失败时二分丢弃坏规则，避免一条坏正则拖死整表。
    func refreshContentRules() {
        rulesGeneration += 1
        let gen = rulesGeneration
        rulesTask?.cancel()
        // 删除的扩展清掉编译缓存，避免残留规则与内存占用
        let liveKeys = Set(data.extensions.map { $0.extID.isEmpty ? $0.id.uuidString : $0.extID })
        compiledRuleLists = compiledRuleLists.filter { liveKeys.contains($0.key) }
        let exts = data.extensions.filter { $0.enabled && !$0.blockRulesJSON.isEmpty && !nativeExtKeys.contains($0.packageDir) }
        rulesTask = Task { @MainActor in
            var lists: [WKContentRuleList] = []
            for ext in exts {
                if Task.isCancelled || gen != rulesGeneration { return }
                let key = ext.extID.isEmpty ? ext.id.uuidString : ext.extID
                if let cached = compiledRuleLists[key] { lists.append(cached); continue }
                if let list = await Self.compileRules(identifier: "orange-ext-" + key,
                                                      json: ext.blockRulesJSON) {
                    if Task.isCancelled || gen != rulesGeneration { return }
                    compiledRuleLists[key] = list; lists.append(list)
                }
            }
            guard gen == rulesGeneration else { return }
            for wv in tabWebViews.values {
                let cc = wv.configuration.userContentController
                cc.removeAllContentRuleLists()
                for l in lists { cc.add(l) }
            }
        }
    }
    static func compileRules(identifier: String, json: String) async -> WKContentRuleList? {
        let store = WKContentRuleListStore.default()!
        if let list = try? await store.compileContentRuleList(forIdentifier: identifier,
                                                               encodedContentRuleList: json) {
            return list
        }
        // 整表编译失败：拆半递归，丢掉坏规则保留其余
        guard let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any],
              arr.count > 1 else { return nil }
        var kept: [Any] = []
        func collect(_ part: [Any]) async {
            guard !part.isEmpty,
                  let d = try? JSONSerialization.data(withJSONObject: part),
                  let j = String(data: d, encoding: .utf8) else { return }
            if (try? await store.compileContentRuleList(forIdentifier: identifier + "-probe",
                                                         encodedContentRuleList: j)) != nil {
                kept += part; return
            }
            if part.count == 1 { return }
            let mid = part.count / 2
            await collect(Array(part[..<mid])); await collect(Array(part[mid...]))
        }
        await collect(arr)
        guard !kept.isEmpty,
              let d = try? JSONSerialization.data(withJSONObject: kept),
              let j = String(data: d, encoding: .utf8) else { return nil }
        return try? await store.compileContentRuleList(forIdentifier: identifier,
                                                       encodedContentRuleList: j)
    }
    private var cancellables: Set<AnyCancellable> = []
    private var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lulu.json")
    }
    init() {
        googleSync.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = displayAddress
        syncNativeExtensions()
    }
    func load() {
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = displayAddress
    }
    func save() {
        googleSync.scheduleAutoSync(store: self)
        saveWork?.cancel()
        let snapshot = data; let file = self.file
        let work = DispatchWorkItem {
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: file, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    func saveNow() {
        saveWork?.cancel()
        let snapshot = data; let file = self.file
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: file, options: .atomic) }
        }
    }
    var activeTab: TabState? { data.tabs[safe: data.activeTab] }
    var isPrivate: Bool { activeTab?.isPrivate ?? false }
    var isNewTabPage: Bool { (activeTab?.url ?? "").isEmpty }
    var activeURL: URL? {
        guard let s = activeTab?.url, !s.isEmpty else { return nil }
        return URL(string: s)
    }
    var displayAddress: String {
        guard let u = activeURL else { return "" }
        return u.host ?? u.absoluteString
    }
    func navigate(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return }
        if !t.contains("://") {
            let looksURL = !t.contains(" ") && (t.contains(".") || t.hasPrefix("localhost"))
            t = looksURL ? "https://" + t : searchEngine.url(t)
        }
        guard let url = URL(string: t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t) else { return }
        if url.path.lowercased().hasSuffix(".m3u8") { playingURL = url; return }
        if data.tabs.indices.contains(data.activeTab) { data.tabs[data.activeTab].url = t }
        address = url.host ?? t; save(); load(url)
    }
    // 扩展/脚本安装、开关、删除后立即重注入并刷新当前页（旧版只在地址栏跳转时注入，刷新不生效）
    func refreshInjections() {
        syncNativeExtensions()
        injectionRevision += 1
        save()
        refreshContentRules()
        for wv in tabWebViews.values { ScriptEngine.installAll(into: wv, store: self) }
        if let wv = webView, let u = wv.url, u.scheme == "http" || u.scheme == "https" { wv.reload() }
    }
    // 删除扩展/脚本：按 id 删并延后重注入，等 List 删除动画结束，
    // 避免绑定数组在删除瞬间访问已移除元素闪退。
    func deleteExtensions(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for ext in data.extensions where ids.contains(ext.id) {
            ExtensionInstaller.removePackage(ext.packageDir)
        }
        data.extensions.removeAll { ids.contains($0.id) }
        saveNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshInjections()
        }
    }
    func deleteScripts(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        data.scripts.removeAll { ids.contains($0.id) }
        saveNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshInjections()
        }
    }
    func load(_ url: URL) {
        guard let wv = webViewForActiveTab() else { return }
        ScriptEngine.install(into: wv, url: url, store: self)
        wv.load(URLRequest(url: url))
    }
    func newTab(_ url: String = "", isPrivate: Bool = false) {
        data.tabs.append(TabState(url: url, isPrivate: isPrivate))
        data.activeTab = data.tabs.count - 1; save()
        address = displayAddress; pageTitle = ""; faviconURL = nil; videos = []
        if !url.isEmpty { navigate(url) }
    }
    func captureSnapshot() {
        guard let wv = webView, let tab = activeTab, !tab.url.isEmpty else { return }
        let key = tab.id.uuidString
        if let last = lastSnapshotAt[key], Date().timeIntervalSince(last) < 3 { return }
        lastSnapshotAt[key] = Date()
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = 240
        wv.takeSnapshot(with: cfg) { [weak self] img, _ in
            guard let img else { return }
            DispatchQueue.global(qos: .utility).async {
                guard let d = img.jpegData(compressionQuality: 0.5) else { return }
                Task { @MainActor in self?.snapshots[key] = d }
            }
        }
    }
    func switchTab(_ i: Int) {
        captureSnapshot()
        guard data.tabs.indices.contains(i) else { return }
        data.activeTab = i; save()
        if #available(iOS 18.4, *), let host = webExtHost as? OrangeWebExtensionHost, let t = activeTab {
            host.didActivateTab(t.id)
        }
        address = displayAddress; pageTitle = activeTab?.title ?? ""; faviconURL = nil; videos = []
        // 常驻：已有 WebView 直接显示不重载；没有才创建并加载
        if let wv = webView {
            canBack = wv.canGoBack; canForward = wv.canGoForward; isLoading = wv.isLoading
            progress = wv.estimatedProgress
            if let host = wv.url?.host { faviconURL = "https://\(host)/favicon.ico" }
        } else if let u = activeURL { load(u) }
    }
    func closeTab(_ i: Int) {
        guard data.tabs.indices.contains(i) else { return }
        let wasActive = i == data.activeTab
        let closedID = data.tabs[i].id
        snapshots.removeValue(forKey: closedID.uuidString)
        if let wv = tabWebViews.removeValue(forKey: closedID) {
            wv.stopLoading(); wv.removeFromSuperview()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "gm")
        }
        tabCoordinators.removeValue(forKey: closedID)
        if #available(iOS 18.4, *), let host = webExtHost as? OrangeWebExtensionHost {
            host.didCloseTab(closedID)
        }
        data.tabs.remove(at: i)
        if data.tabs.isEmpty {
            // 没有其他标签：自动新建起始页并设为当前页，界面随即进入起始页。
            data.tabs = [TabState()]; data.activeTab = 0
            address = ""; pageTitle = ""; faviconURL = nil; videos = []
            canBack = false; canForward = false; isLoading = false; progress = 0
            isTranslated = false; translateStatus = ""
        }
        else if i < data.activeTab { data.activeTab -= 1 }
        else { data.activeTab = min(data.activeTab, data.tabs.count - 1) }
        save(); address = displayAddress
        if wasActive {
            pageTitle = activeTab?.title ?? ""; faviconURL = nil; videos = []
            if webView == nil, let u = activeURL { load(u) }
        }
    }
    func toggleBookmark() {
        guard let u = activeURL else { return }
        if let i = data.bookmarks.firstIndex(where: { $0.url == u.absoluteString }) { data.bookmarks.remove(at: i) }
        else { data.bookmarks.append(Bookmark(title: pageTitle.isEmpty ? (u.host ?? u.absoluteString) : pageTitle, url: u.absoluteString)) }
        save()
    }
    var isBookmarked: Bool { data.bookmarks.contains { $0.url == activeURL?.absoluteString } }
    func recordHistory(title: String, url: URL) {
        guard !isPrivate, url.scheme == "http" || url.scheme == "https" else { return }
        data.history.removeAll { $0.url == url.absoluteString }
        data.history.insert(HistoryItem(title: title.isEmpty ? (url.host ?? url.absoluteString) : title, url: url.absoluteString), at: 0)
        if data.history.count > 500 { data.history = Array(data.history.prefix(500)) }
        save()
    }
    func suggestions(_ q: String) -> [(title: String, url: String, icon: String)] {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return [] }
        var out: [(String, String, String)] = []
        for b in data.bookmarks where b.title.lowercased().contains(t) || b.url.lowercased().contains(t) {
            out.append((b.title, b.url, "star.fill"))
        }
        for h in data.history where (h.title.lowercased().contains(t) || h.url.lowercased().contains(t))
            && !out.contains(where: { $0.1 == h.url }) {
            out.append((h.title, h.url, "clock.arrow.circlepath"))
        }
        return Array(out.prefix(6)).map { (title: $0.0, url: $0.1, icon: $0.2) }
    }
    func applyUA() {
        for wv in tabWebViews.values { wv.customUserAgent = desktopMode
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
            : nil }
    }
    func applyFont() {
        let pct = Int(fontScale * 100)
        webView?.evaluateJavaScript("document.documentElement.style.webkitTextSizeAdjust='\(pct)%'", completionHandler: nil)
    }
    func findInPage(_ text: String, forward: Bool = true) {
        guard !text.isEmpty else { return }
        let cfg = WKFindConfiguration(); cfg.backwards = !forward; cfg.wraps = true; cfg.caseSensitive = false
        webView?.find(text, configuration: cfg) { _ in }
    }
    func readerMode() {
        let js = """
        (function(){var a=document.querySelector('article')||document.querySelector('main')||document.body;
        var t=document.title;var h=a?a.innerText:'';
        document.documentElement.innerHTML='<head><meta name=viewport content="width=device-width,initial-scale=1"><style>body{font-family:-apple-system,sans-serif;line-height:1.7;padding:20px;font-size:18px;max-width:680px;margin:auto}h1{font-size:26px;line-height:1.3}pre{white-space:pre-wrap}</style></head><body><h1></h1><pre></pre></body>';
        document.querySelector('h1').textContent=t;document.querySelector('pre').textContent=h;})()
        """
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }
    func translatePage() {
        if isTranslated {
            webView?.evaluateJavaScript("window.__luluRestore&&window.__luluRestore()", completionHandler: nil)
            isTranslated = false; translateStatus = ""; return
        }
        Task { @MainActor in await runTranslate() }
    }
    private func runTranslate() async {
        guard let wv = webView else { return }
        translateStatus = "翻译中…"
        let collect = """
        (function(){var nodes=[];var w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);var n;
        while(n=w.nextNode()){var t=n.nodeValue.trim();
        if(t.length>1&&/[A-Za-z\\u3040-\\u30ff\\uac00-\\ud7af]/.test(t)&&n.parentElement&&!/SCRIPT|STYLE|TEXTAREA|INPUT/.test(n.parentElement.tagName))nodes.push(n);}
        nodes=nodes.slice(0,300);window.__luluNodes=nodes;
        window.__luluOrig=nodes.map(function(x){return x.nodeValue});
        window.__luluRestore=function(){if(window.__luluNodes)window.__luluNodes.forEach(function(x,i){x.nodeValue=window.__luluOrig[i]})};
        return JSON.stringify(nodes.map(function(x){return x.nodeValue.trim()}));})()
        """
        guard let raw = try? await wv.evaluateJavaScript(collect) as? String,
              let texts = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)), !texts.isEmpty else {
            translateStatus = "本页没有可翻译文本"; return
        }
        var results: [String] = []
        var i = 0
        while i < texts.count {
            var batch: [String] = []; var len = 0
            while i < texts.count && (batch.isEmpty || len + texts[i].count < 1500) { batch.append(texts[i]); len += texts[i].count + 4; i += 1 }
            let joined = batch.joined(separator: "\n@@@\n")
            let out = await translateText(joined)
            var parts = out.components(separatedBy: "@@@").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            while parts.count < batch.count { parts.append(batch[parts.count]) }
            results += Array(parts.prefix(batch.count))
        }
        if let data = try? JSONEncoder().encode(results), let json = String(data: data, encoding: .utf8) {
            _ = try? await wv.evaluateJavaScript(
                "(function(a){if(window.__luluNodes)window.__luluNodes.forEach(function(x,i){if(a[i])x.nodeValue=a[i]})})(\(json))")
            isTranslated = true; translateStatus = "已翻译（\(engineName)）"
        }
    }
    var engineName: String {
        switch translateEngine { case "microsoft": return "微软翻译"; case "ai": return "AI 翻译"; default: return "谷歌翻译" }
    }
    private func translateText(_ q: String) async -> String {
        switch translateEngine {
        case "microsoft": return await microsoftTranslate(q)
        case "ai": return await aiTranslate(q)
        default: return await googleTranslate(q)
        }
    }
    private func googleTranslate(_ q: String) async -> String {
        let tl = translateLang == "zh-CN" ? "zh-CN" : translateLang
        var c = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        c.queryItems = [URLQueryItem(name: "client", value: "gtx"), URLQueryItem(name: "sl", value: "auto"),
                        URLQueryItem(name: "tl", value: tl), URLQueryItem(name: "dt", value: "t"),
                        URLQueryItem(name: "q", value: q)]
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segs = obj.first as? [[Any]] else { return q }
        return segs.compactMap { $0.first as? String }.joined()
    }
    private func microsoftTranslate(_ q: String) async -> String {
        let to = translateLang == "zh-CN" ? "zh-Hans" : (translateLang == "zh-TW" ? "zh-Hant" : translateLang)
        guard let url = URL(string: "https://edge.microsoft.com/translate/translatetext?api-version=3.0&to=\(to)") else { return q }
        var req = URLRequest(url: url); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [["Text": q]])
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let tr = arr.first?["translations"] as? [[String: Any]],
              let text = tr.first?["text"] as? String else { return q }
        return text
    }
    private func aiTranslate(_ q: String) async -> String {
        let base = aiBaseURL.hasSuffix("/") ? String(aiBaseURL.dropLast()) : aiBaseURL
        guard !aiKey.isEmpty, let url = URL(string: base + "/chat/completions") else {
            translateStatus = "AI 翻译需在设置填 API 密钥"; return q
        }
        var req = URLRequest(url: url); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(aiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = ["model": aiModel, "temperature": 0.2, "messages": [
            ["role": "system", "content": "你是翻译引擎。把用户文本翻译为\(translateLang)，只输出译文，保留 @@@ 分隔符原样，不要解释。"],
            ["role": "user", "content": q]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let text = msg["content"] as? String else { return q }
        return text
    }
    func clearBrowsingData() {
        data.history = []; save()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {}
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        URLCache.shared.removeAllCachedResponses()
    }
    func startDownload(_ url: URL) {
        Task { @MainActor in
            var item = DownloadItem(name: url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent, url: url.absoluteString)
            data.downloads.insert(item, at: 0); save()
            do {
                let (tmp, resp) = try await URLSession.shared.download(from: url)
                let name = (resp.suggestedFilename ?? item.name).components(separatedBy: "/").last ?? "download"
                let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                item.name = name; item.path = dest.path; item.done = true
                item.size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
            } catch { item.done = false }
            if let i = data.downloads.firstIndex(where: { $0.id == item.id }) { data.downloads[i] = item }
            save()
        }
    }
}
extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
