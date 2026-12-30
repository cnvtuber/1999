import Foundation
import SwiftUI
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
        didSet { UserDefaults.standard.set(desktopMode, forKey: "desktopMode"); applyDesktopMode() }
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
    @Published var isTranslating = false
    @Published var aiTestStatus = ""
    @Published var aiTesting = false
    private var aiTestGeneration = 0
    @Published var aiModels: [String] = []
    @Published var aiModelsLoading = false
    @Published var aiModelsStatus = ""
    private var msToken = ""
    private var msTokenExpiry = Date.distantPast
    private var lastGoogleAt = Date.distantPast
    private var googleRateLimited = false
    private var translateFallbackUsed = false
    @Published var extInstallMessage = ""
    @Published var extInstalling = false
    // iOS 18.4+ WKWebExtension 真跑的扩展 packageDir 集合；命中的扩展不再走兼容层注入/DNR 翻译，避免双跑
    @Published var nativeExtKeys: Set<String> = []
    @Published var nativeLoadErrors: [String: String] = [:]
    // 兼容层规则已编译并挂载的扩展 key（extID 或 uuid），列表状态明示用
    @Published var compiledRuleKeys: Set<String> = []
    @Published var extMigrationMessage = ""
    private var appliedRulesSignature = ""
    private var migrationStarted = false
    var webExtHost: AnyObject?
    func syncNativeExtensions() {
        if #available(iOS 18.4, *) {
            let host = (webExtHost as? OrangeWebExtensionHost) ?? OrangeWebExtensionHost()
            host.store = self; webExtHost = host; host.sync()
        }
    }
    func nativeHost() -> AnyObject? { syncNativeExtensions(); return webExtHost }
    // 已系统框架真跑的扩展：走 performAction 真弹窗，返回 false 时界面走兼容层弹窗兜底
    func performNativeExtensionAction(_ ext: BrowserExtension) -> Bool {
        guard #available(iOS 18.4, *), nativeExtKeys.contains(ext.packageDir),
              let host = nativeHost() as? OrangeWebExtensionHost else { return false }
        return host.performAction(packageDir: ext.packageDir)
    }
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
        // 桌面版必须在建 WebView 前就设桌面内容模式，光换 UA 字符串站点仍按手机视口排版
        cfg.defaultWebpagePreferences.preferredContentMode = desktopMode ? .desktop : .mobile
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
        applyUA()
        // 新建常驻 WebView 先同步挂已编译规则，再 load，避免首屏广告漏拦
        attachCompiledRules(to: wv)
        refreshContentRules()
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
        let signature = exts.map { ($0.extID.isEmpty ? $0.id.uuidString : $0.extID) + ":" + String($0.blockRuleCount) }
            .sorted().joined(separator: ",")
        rulesTask = Task { @MainActor in
            var lists: [WKContentRuleList] = []
            var doneKeys: Set<String> = []
            for ext in exts {
                if Task.isCancelled || gen != rulesGeneration { return }
                let key = ext.extID.isEmpty ? ext.id.uuidString : ext.extID
                if let cached = compiledRuleLists[key] { lists.append(cached); doneKeys.insert(key); continue }
                // identifier 带规则内容哈希，避免 WKContentRuleListStore 按旧 identifier 返回过期规则表
                var hash: UInt64 = 1469598103934665603
                for b in ext.blockRulesJSON.utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
                if let list = await Self.compileRules(identifier: "orange-ext-" + key + "-" + String(hash, radix: 16),
                                                      json: ext.blockRulesJSON) {
                    if Task.isCancelled || gen != rulesGeneration { return }
                    compiledRuleLists[key] = list; lists.append(list); doneKeys.insert(key)
                }
            }
            guard gen == rulesGeneration else { return }
            compiledRuleKeys = doneKeys
            for wv in tabWebViews.values {
                let cc = wv.configuration.userContentController
                cc.removeAllContentRuleLists()
                for l in lists { cc.add(l) }
            }
            // 规则是异步编译的，首屏可能在挂载前已加载完：规则集合变化时刷新当前页一次让拦截真生效
            if signature != appliedRulesSignature {
                appliedRulesSignature = signature
                if !lists.isEmpty, let wv = webView, let u = wv.url,
                   u.scheme == "http" || u.scheme == "https", !wv.isLoading {
                    wv.reload()
                }
            }
        }
    }
    func attachCompiledRules(to wv: WKWebView) {
        let cc = wv.configuration.userContentController
        cc.removeAllContentRuleLists()
        for ext in data.extensions where ext.enabled && !nativeExtKeys.contains(ext.packageDir) {
            let key = ext.extID.isEmpty ? ext.id.uuidString : ext.extID
            if let list = compiledRuleLists[key] { cc.add(list) }
        }
    }
    // 旧版已装扩展迁移：packageDir 为空（没落盘包，系统框架跑不了）或没翻译出规则的，
    // 按 extID 自动重装一次（每扩展每版本只试一次，避免每次启动重复下载大包）。
    func migrateOldExtensions() {
        guard !migrationStarted else { return }
        migrationStarted = true
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        var attempted = Set(UserDefaults.standard.stringArray(forKey: "extMigrationAttempted") ?? [])
        let storeID = { (id: String) in id.count == 32 && id.allSatisfy { ("a"..."p").contains($0) } }
        let stale = data.extensions.filter { ext in
            ext.enabled && storeID(ext.extID) && !attempted.contains(ext.extID + "@" + version)
                && (ExtensionInstaller.packageURL(ext.packageDir) == nil
                    || (ext.blockRulesJSON.isEmpty && ext.contentJS.isEmpty))
        }
        guard !stale.isEmpty else { return }
        Task { @MainActor in
            for ext in stale {
                extMigrationMessage = "正在自动迁移旧扩展：\(ext.name)…"
                attempted.insert(ext.extID + "@" + version)
                UserDefaults.standard.set(Array(attempted), forKey: "extMigrationAttempted")
                await installExtensionFromStore(id: ext.extID)
            }
            extMigrationMessage = extInstallMessage
            refreshInjections()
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
        refreshContentRules()
        migrateOldExtensions()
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
        // 只编码一次：搜索词在 SearchEngine.url 里已编码，这里若再全量编码会把 % 变 %25 双重编码（汉字变 %E6%BD%98 乱码）。
        // 保留已有的 % 转义，只编码裸汉字/空格等非法字符；地址栏直输中文网址同样只编码一次。
        let allowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%"))
        guard let url = URL(string: t.addingPercentEncoding(withAllowedCharacters: allowed) ?? t) else { return }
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
        let dirs = data.extensions.filter { ids.contains($0.id) }.map(\.packageDir)
        data.extensions.removeAll { ids.contains($0.id) }
        // 先同步卸载 context 再删落盘包，旧版先删文件 controller 还握着已删包
        syncNativeExtensions()
        for dir in dirs { ExtensionInstaller.removePackage(dir) }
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
        withAnimation(.orangeSpring) {
            data.tabs.append(TabState(url: url, isPrivate: isPrivate))
            data.activeTab = data.tabs.count - 1
        }
        save()
        address = displayAddress; pageTitle = ""; faviconURL = nil; videos = []
        if !url.isEmpty { navigate(url) }
    }
    // 长按图片：JS touchstart/contextmenu 一触发就回传图片地址缓存到原生，
    // 原生 context menu 同步取用，不再靠菜单弹出后异步 evaluateJavaScript 竞态回读。
    var contextImageURL = ""
    var contextImageAt = Date.distantPast
    var nativeContextMenuAt = Date.distantPast
    var customImageMenuAt = Date.distantPast
    func noteContextImage(_ url: String) {
        contextImageURL = url.hasPrefix("http") ? url : ""
        contextImageAt = Date()
    }
    var freshContextImage: String? {
        guard !contextImageURL.isEmpty, Date().timeIntervalSince(contextImageAt) < 15 else { return nil }
        return contextImageURL
    }
    static func googleImageSearchURL(_ img: String) -> String {
        let enc = img.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? img
        return "https://www.google.com/searchbyimage?image_url=\(enc)"
    }
    // 站点禁用 -webkit-touch-callout 时 WKWebView 原生菜单根本不弹，
    // JS 长按计时器回传后原生自己弹搜图菜单兜底；原生菜单刚弹过则不重复弹。
    func presentImageSearchMenuIfNeeded(_ url: String) {
        noteContextImage(url)
        guard url.hasPrefix("http") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            guard Date().timeIntervalSince(self.nativeContextMenuAt) > 1.2,
                  Date().timeIntervalSince(self.customImageMenuAt) > 1.2 else { return }
            self.customImageMenuAt = Date()
            let priv = self.activeTab?.isPrivate ?? false
            let alert = UIAlertController(title: "谷歌搜图", message: url, preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "谷歌搜图", style: .default) { _ in
                Task { @MainActor in self.newTab(Self.googleImageSearchURL(url), isPrivate: priv) }
            })
            alert.addAction(UIAlertAction(title: "在新标签打开图片", style: .default) { _ in
                Task { @MainActor in self.newTab(url, isPrivate: priv) }
            })
            alert.addAction(UIAlertAction(title: "复制图片地址", style: .default) { _ in
                UIPasteboard.general.string = url
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            guard let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene }).first,
                  let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
                    ?? scene.windows.first?.rootViewController else { return }
            var top = root
            while let presented = top.presentedViewController { top = presented }
            if let pop = alert.popoverPresentationController {
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            top.present(alert, animated: true)
        }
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
        withAnimation(.orangeSpring) { data.activeTab = i }
        save()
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
        withAnimation(.orangeSpring) { data.tabs.remove(at: i) }
        if data.tabs.isEmpty {
            // 没有其他标签：自动新建起始页并设为当前页，界面随即进入起始页。
            data.tabs = [TabState()]; data.activeTab = 0
            address = ""; pageTitle = ""; faviconURL = nil; videos = []
            canBack = false; canForward = false; isLoading = false; progress = 0
            isTranslated = false; translateStatus = ""
        }
        else if i < data.activeTab { withAnimation(.orangeSpring) { data.activeTab -= 1 } }
        else { withAnimation(.orangeSpring) { data.activeTab = min(data.activeTab, data.tabs.count - 1) } }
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
    // 真桌面 UA（Mac Safari，无 Mobile 标记）。WKWebView 是 WebKit 引擎，
    // 不发送 Sec-CH-UA 客户端提示头，站点只能靠 UA 判断；JS 侧 userAgentData 由注入脚本伪造。
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
    // m./mobile. 跳 www 失败时回退原地址，避免 www 不存在的站打不开
    var desktopFallback: [UUID: URL] = [:]
    func applyUA() {
        for wv in tabWebViews.values {
            wv.customUserAgent = desktopMode ? Self.desktopUA : nil
            wv.configuration.defaultWebpagePreferences.preferredContentMode = desktopMode ? .desktop : .mobile
        }
    }
    // 切换桌面/手机版：换 UA+内容模式、清 HTTP 缓存（不清 Cookie/登录态）、
    // 从源站重载。旧版只换 UA 再普通 reload，缓存里的手机版 HTML 和
    // viewport=device-width 响应式布局让很多站开了桌面版还是手机版。
    func applyDesktopMode() {
        applyUA()
        injectionRevision += 1 // 让脚本缓存失效，下次导航带上/去掉桌面伪造脚本
        guard let wv = webView, let tab = activeTab else { return }
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        var stores = [WKWebsiteDataStore.default()]
        for v in tabWebViews.values {
            let s = v.configuration.websiteDataStore
            if !stores.contains(where: { $0 === s }) { stores.append(s) }
        }
        URLCache.shared.removeAllCachedResponses()
        let group = DispatchGroup()
        for s in stores { group.enter(); s.removeData(ofTypes: types, modifiedSince: .distantPast) { group.leave() } }
        group.notify(queue: .main) { [weak self] in
            guard let self, self.webView === wv else { return }
            // 桌面版且当前在 m./mobile. 子域名：直接去 www. 桌面站，失败由导航回调回退
            if self.desktopMode, let u = wv.url, let host = u.host,
               host.hasPrefix("m.") || host.hasPrefix("mobile."),
               var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
                c.host = "www." + String(host.drop(while: { $0 != "." }).dropFirst())
                if let target = c.url, target != u {
                    self.desktopFallback[tab.id] = u
                    ScriptEngine.install(into: wv, url: target, store: self)
                    wv.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData))
                    return
                }
            }
            if let u = wv.url, u.scheme == "http" || u.scheme == "https" {
                ScriptEngine.install(into: wv, url: u, store: self)
                wv.reloadFromOrigin()
            }
        }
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
        guard !isTranslating else { return }
        // AI 没填密钥：明确提示，不静默失败
        if translateEngine == "ai" && aiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            translateStatus = "AI 翻译还没填密钥：去「···菜单 → 设置 → 翻译」填 API 密钥，或在地址栏翻译按钮换谷歌/微软"
            return
        }
        Task { @MainActor in await runTranslate() }
    }
    func translateWith(engine: String) {
        if isTranslated && translateEngine == engine { translatePage(); return }
        if isTranslated { // 先恢复原文再换引擎重翻
            webView?.evaluateJavaScript("window.__luluRestore&&window.__luluRestore()", completionHandler: nil)
            isTranslated = false
        }
        translateEngine = engine
        translatePage()
    }
    private func runTranslate() async {
        guard let wv = webView else { translateStatus = "翻译失败：页面还没加载好"; return }
        isTranslating = true
        defer { isTranslating = false }
        googleRateLimited = false; translateFallbackUsed = false
        translateStatus = "翻译中（\(engineName)）…"
        let collect = """
        (function(){var nodes=[];var w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);var n;
        while(n=w.nextNode()){var t=n.nodeValue.trim();
        if(t.length>1&&/[A-Za-z\\u3040-\\u30ff\\u3400-\\u9fff\\uac00-\\ud7af]/.test(t)&&n.parentElement&&!/SCRIPT|STYLE|TEXTAREA|INPUT|CODE|PRE|NOSCRIPT/.test(n.parentElement.tagName))nodes.push(n);}
        nodes=nodes.slice(0,400);window.__luluNodes=nodes;
        window.__luluOrig=nodes.map(function(x){return x.nodeValue});
        window.__luluRestore=function(){if(window.__luluNodes)window.__luluNodes.forEach(function(x,i){x.nodeValue=window.__luluOrig[i]})};
        return JSON.stringify(nodes.map(function(x){return x.nodeValue.trim()}));})()
        """
        guard let raw = try? await wv.evaluateJavaScript(collect) as? String,
              let texts = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)), !texts.isEmpty else {
            translateStatus = "本页没有可翻译文本"; return
        }
        // 已是目标语言的段落不送翻（中文页翻中文模型只能原样返回，看起来像没生效）
        let todo = texts.indices.filter { needsTranslation(texts[$0]) }
        guard !todo.isEmpty else {
            let langName = ["zh-CN": "简体中文", "zh-TW": "繁體中文", "en": "English", "ja": "日本語", "ko": "한국어"][translateLang] ?? translateLang
            translateStatus = "本页已经是\(langName)，不用翻译；想翻成其他语言去「设置 → 翻译」改目标语言"
            return
        }
        var results = texts
        var failed = 0
        var done = 0
        var i = 0
        // 谷歌免费接口易 429：分段减小到 350 字，请求间隔在 googleTranslate 内控制
        let batchLimit = translateEngine == "ai" ? 600 : (translateEngine == "google" ? 350 : 900)
        while i < todo.count {
            var batchIdx: [Int] = []; var len = 0
            while i < todo.count && (batchIdx.isEmpty || len + texts[todo[i]].count < batchLimit) {
                batchIdx.append(todo[i]); len += texts[todo[i]].count + 4; i += 1
            }
            let batch = batchIdx.map { texts[$0] }
            translateStatus = "翻译中（\(engineName)）\(done)/\(todo.count)…"
            var parts: [String]? = nil
            if translateEngine == "ai" {
                parts = await aiTranslateBatch(batch) // JSON 数组协议，长度/顺序对齐，不靠 @@@ 分隔符
            } else if let out = await translateText(batch.joined(separator: "\n@@@\n")) {
                let split = out.components(separatedBy: "@@@").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if split.count == batch.count { parts = split }
            }
            if parts == nil && batch.count > 1 {
                // 整批解析对不齐：逐条重翻，保证不错位
                var singles: [String] = []
                for t in batch { singles.append(await translateText(t) ?? t) }
                parts = singles
            }
            guard let parts else {
                failed += batch.count; done += batch.count
                if done == batch.count { break } // 第一批就全失败：直接报错，不装成功
                continue
            }
            for (j, idx) in batchIdx.enumerated() {
                var out = parts[j].trimmingCharacters(in: .whitespacesAndNewlines)
                if out == texts[idx] {
                    // 模型原样返回外文：单条强提示重试一次
                    if let retry = await translateText(texts[idx]),
                       retry.trimmingCharacters(in: .whitespacesAndNewlines) != texts[idx] {
                        out = retry.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else { failed += 1 }
                }
                if !out.isEmpty { results[idx] = out }
            }
            done += batch.count
        }
        if failed >= todo.count {
            isTranslated = false
            if translateStatus.hasPrefix("翻译中") { translateStatus = "翻译失败（\(engineName)）：模型返回原文或接口没回应，换个模型/引擎试试" }
            return
        }
        if let data = try? JSONEncoder().encode(results), let json = String(data: data, encoding: .utf8) {
            let applied = try? await wv.evaluateJavaScript(
                "(function(a){var c=0;if(window.__luluNodes)window.__luluNodes.forEach(function(x,i){if(a[i]&&a[i]!==x.nodeValue.trim()){var o=x.nodeValue;x.nodeValue=(o.match(/^\\s*/)[0])+a[i]+(o.match(/\\s*$/)[0]);c++}});return c})(\(json))") as? Int
            if let applied, applied > 0 {
                isTranslated = true
                let fb = translateFallbackUsed ? "，已自动切兜底引擎" : ""
                translateStatus = failed > 0 ? "已翻译 \(applied) 处（\(engineName)\(fb)，\(failed) 处失败）" : "已翻译 \(applied) 处（\(engineName)\(fb)）"
            } else {
                isTranslated = false
                translateStatus = "翻译没生效：译文和原文一样或页面已变化，换个引擎试试"
            }
        }
    }
    // 判断一段文本是否需要翻译：已是目标语言的跳过
    func needsTranslation(_ t: String) -> Bool {
        var latin = 0, cjk = 0, kana = 0, hangul = 0
        for scalar in t.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: latin += 1
            case 0x3400...0x9FFF, 0xF900...0xFAFF: cjk += 1
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            default: break
            }
        }
        switch translateLang {
        case "zh-CN", "zh-TW": return kana > 0 || hangul > 0 || (latin >= 2 && latin >= cjk)
        case "en": return cjk > 0 || kana > 0 || hangul > 0
        case "ja": return hangul > 0 || latin >= 2 || (cjk > 0 && kana == 0)
        case "ko": return kana > 0 || latin >= 2 || cjk > 0
        default: return latin + cjk + kana + hangul > 0
        }
    }
    var engineName: String {
        switch translateEngine { case "microsoft": return "微软翻译"; case "ai": return "AI 翻译"; default: return "谷歌翻译" }
    }
    // 返回 nil 表示失败，translateStatus 已写明原因；绝不拿原文冒充译文
    private func translateText(_ q: String) async -> String? {
        switch translateEngine {
        case "microsoft": return await microsoftTranslate(q)
        case "ai": return await aiTranslate(q)
        default: return await googleTranslate(q)
        }
    }
    // AI 兜底：谷歌/微软失败时自动切 AI（需已填密钥），不让整页翻译直接死掉
    private func aiFallback(_ q: String, reason: String) async -> String? {
        guard !aiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            translateStatus = "\(reason)；AI 兜底需先在「设置 → 翻译」填密钥"
            return nil
        }
        translateFallbackUsed = true
        if let out = await aiTranslate(q) { return out }
        let aiReason = translateStatus
        translateStatus = "\(reason)；AI 兜底也失败：\(aiReason)"
        return nil
    }
    private func googleTranslate(_ q: String) async -> String? {
        // 已被 429 限流：本轮剩余批次直接走微软，不再撞谷歌
        if googleRateLimited {
            translateFallbackUsed = true
            return await microsoftTranslate(q)
        }
        // 请求间隔：距上次谷歌请求至少 450ms，降低 429 概率
        let wait = 0.45 - Date().timeIntervalSince(lastGoogleAt)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastGoogleAt = Date()
        var c = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        c.queryItems = [URLQueryItem(name: "client", value: "gtx"), URLQueryItem(name: "sl", value: "auto"),
                        URLQueryItem(name: "tl", value: translateLang), URLQueryItem(name: "dt", value: "t")]
        guard let url = c.url else { return await microsoftFallback(q, reason: "谷歌翻译地址不对") }
        var req = URLRequest(url: url, timeoutInterval: 20); req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        var qc = URLComponents(); qc.queryItems = [URLQueryItem(name: "q", value: q)]
        req.httpBody = qc.percentEncodedQuery?.data(using: .utf8)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                if code == 429 { googleRateLimited = true }
                return await microsoftFallback(q, reason: code == 429 ? "谷歌翻译被限流（429）" : "谷歌翻译失败（HTTP \(code)）")
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let segs = obj.first as? [[Any]] else {
                return await microsoftFallback(q, reason: "谷歌翻译返回格式不对")
            }
            let out = segs.compactMap { $0.first as? String }.joined()
            if out.isEmpty { return await microsoftFallback(q, reason: "谷歌翻译返回空译文") }
            return out
        } catch {
            return await microsoftFallback(q, reason: "谷歌翻译连不上：\(error.localizedDescription)")
        }
    }
    // 谷歌失败自动切微软兜底（微软再失败由其内部切 AI）
    private func microsoftFallback(_ q: String, reason: String) async -> String? {
        translateFallbackUsed = true
        if let out = await microsoftTranslate(q) { return out }
        let msReason = translateStatus
        translateStatus = "\(reason)；微软兜底也失败：\(msReason)"
        return nil
    }
    private func microsoftToken() async -> String? {
        if !msToken.isEmpty && Date() < msTokenExpiry { return msToken }
        guard let url = URL(string: "https://edge.microsoft.com/translate/auth") else { return nil }
        // 补齐 Edge 浏览器头：只带 UA 时部分地区/风控下取不到令牌
        let uas = [
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0",
        ]
        for ua in uas {
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            req.setValue("https://www.bing.com/translator", forHTTPHeaderField: "Referer")
            req.setValue("https://www.bing.com", forHTTPHeaderField: "Origin")
            req.setValue("\"Microsoft Edge\";v=\"131\", \"Chromium\";v=\"131\", \"Not_A Brand\";v=\"24\"", forHTTPHeaderField: "sec-ch-ua")
            req.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
            req.setValue("\"Windows\"", forHTTPHeaderField: "sec-ch-ua-platform")
            req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            req.setValue("cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let tok = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  tok.split(separator: ".").count == 3 else { continue }
            msToken = tok; msTokenExpiry = Date().addingTimeInterval(480)
            return tok
        }
        return nil
    }
    private func microsoftTranslate(_ q: String) async -> String? {
        // 正确流程：先取 Edge 免费 JWT，再调 api-edge 认知翻译接口；取不到令牌自动切 AI 兜底
        guard let tok = await microsoftToken() else {
            return await aiFallback(q, reason: "微软翻译取不到令牌（网络/地区限制）")
        }
        let to = translateLang == "zh-CN" ? "zh-Hans" : (translateLang == "zh-TW" ? "zh-Hant" : translateLang)
        guard let url = URL(string: "https://api-edge.cognitive.microsofttranslator.com/translate?api-version=3.0&to=\(to)") else {
            return await aiFallback(q, reason: "微软翻译地址不对")
        }
        var req = URLRequest(url: url, timeoutInterval: 20); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [["Text": q]])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { msToken = ""; msTokenExpiry = .distantPast }
            guard code == 200 else { return await aiFallback(q, reason: "微软翻译失败（HTTP \(code)）") }
            guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let tr = arr.first?["translations"] as? [[String: Any]],
                  let text = tr.first?["text"] as? String, !text.isEmpty else {
                return await aiFallback(q, reason: "微软翻译返回格式不对")
            }
            return text
        } catch {
            return await aiFallback(q, reason: "微软翻译连不上：\(error.localizedDescription)")
        }
    }
    // 规范化 AI 接口地址：容忍没填 /v1、填了完整 /chat/completions、多余斜杠/空格
    func aiBaseNormalized() -> String {
        var base = aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base = String(base.dropLast()) }
        if base.isEmpty { base = "https://freeapi.dgbmc.top/v1" }
        if !base.contains("://") { base = "https://" + base }
        if base.hasSuffix("/chat/completions") { base = String(base.dropLast("/chat/completions".count)) }
        if base.hasSuffix("/models") { base = String(base.dropLast("/models".count)) }
        while base.hasSuffix("/") { base = String(base.dropLast()) }
        if URL(string: base)?.path.isEmpty ?? true { base += "/v1" }
        return base
    }
    func aiEndpoint() -> URL? { URL(string: aiBaseNormalized() + "/chat/completions") }
    func aiModelsEndpoint() -> URL? { URL(string: aiBaseNormalized() + "/models") }
    // 获取模型列表：填好 API 地址+密钥后拉 /v1/models 选择，不用手填模型名
    func fetchAIModels() {
        let key = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { aiModelsStatus = "先填 API 密钥，再点「获取模型」"; return }
        guard let url = aiModelsEndpoint() else { aiModelsStatus = "API 地址不对，检查后再获取模型"; return }
        aiModelsLoading = true
        aiModelsStatus = "正在获取模型…"
        Task { @MainActor in
            defer { aiModelsLoading = false }
            var req = URLRequest(url: url, timeoutInterval: 30); req.httpMethod = "GET"
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let obj = try? JSONSerialization.jsonObject(with: data)
                guard code == 200 else {
                    let dict = obj as? [String: Any]
                    let msg = ((dict?["error"] as? [String: Any])?["message"] as? String)
                        ?? (dict?["message"] as? String)
                        ?? String(data: data, encoding: .utf8)?.prefix(120).description ?? ""
                    aiModelsStatus = code == 401 || code == 403
                        ? "获取模型失败：密钥不对（HTTP \(code)），检查 API 密钥"
                        : "获取模型失败（HTTP \(code)）\(msg.isEmpty ? "" : "：\(msg)")"
                    return
                }
                var ids: [String] = []
                func collect(_ items: [Any]) {
                    for item in items {
                        if let s = item as? String, !s.isEmpty { ids.append(s) }
                        else if let d = item as? [String: Any],
                                let id = (d["id"] as? String) ?? (d["name"] as? String), !id.isEmpty { ids.append(id) }
                    }
                }
                if let dict = obj as? [String: Any] {
                    if let arr = dict["data"] as? [Any] { collect(arr) }
                    else if let arr = dict["models"] as? [Any] { collect(arr) }
                } else if let arr = obj as? [Any] { collect(arr) }
                var seen = Set<String>()
                ids = ids.filter { seen.insert($0).inserted }
                guard !ids.isEmpty else { aiModelsStatus = "接口没返回模型列表，模型名先手填"; return }
                aiModels = ids
                if aiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !ids.contains(aiModel) {
                    aiModel = ids[0]
                    aiModelsStatus = "获取到 \(ids.count) 个模型，已自动选第一个，点「选择模型」可换"
                } else {
                    aiModelsStatus = "获取到 \(ids.count) 个模型，点「选择模型」切换"
                }
            } catch {
                aiModelsStatus = "获取模型连不上接口：\(error.localizedDescription)"
            }
        }
    }
    var aiLangName: String {
        ["zh-CN": "简体中文", "zh-TW": "繁體中文", "en": "English", "ja": "日本語", "ko": "한국어"][translateLang] ?? translateLang
    }
    private func aiChat(system: String, user: String, timeout: TimeInterval) async -> String? {
        let key = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = aiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            translateStatus = "AI 翻译还没填密钥：去「···菜单 → 设置 → 翻译」填 API 密钥"
            return nil
        }
        guard !model.isEmpty, let url = aiEndpoint() else {
            translateStatus = "AI 翻译配置不对：检查设置里的 API 地址和模型"
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: timeout); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        // 最小化请求体兼容各家代理：只发 model+messages，不带 temperature/stream，
        // system 指令合并进单条 user（部分 Grok 代理不支持 system role 或额外参数会挂起/报错）
        let prompt = system.isEmpty ? user : system + "\n\n" + user
        let body: [String: Any] = ["model": model, "messages": [["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout // 硬上限：响应再慢/再滴流，到点必断，不会一直挂着
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard code == 200 else {
                let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? String(data: data, encoding: .utf8)?.prefix(120).description ?? ""
                translateStatus = code == 401 || code == 403
                    ? "AI 翻译密钥不对（HTTP \(code)）：去设置检查 API 密钥"
                    : "AI 翻译失败（HTTP \(code)）\(msg.isEmpty ? "" : "：\(msg)")"
                return nil
            }
            // 兼容多种返回：标准 message.content / 分段数组 / choices.text / delta.content / SSE 流式文本
            if let choices = obj?["choices"] as? [[String: Any]], let first = choices.first {
                if let msg = first["message"] as? [String: Any] {
                    if let text = msg["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
                    if let parts = msg["content"] as? [[String: Any]] {
                        let text = parts.compactMap { $0["text"] as? String }.joined()
                        if !text.isEmpty { return text }
                    }
                }
                if let text = first["text"] as? String, !text.isEmpty { return text }
                if let delta = first["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty { return text }
            }
            if let raw = String(data: data, encoding: .utf8), raw.contains("data:") { // 接口擅自流式返回时拼 SSE
                var pieces: [String] = []
                for line in raw.components(separatedBy: "\n") where line.hasPrefix("data:") {
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" || payload.isEmpty { continue }
                    if let d = payload.data(using: .utf8),
                       let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                       let ch = (o["choices"] as? [[String: Any]])?.first {
                        if let delta = ch["delta"] as? [String: Any], let t = delta["content"] as? String { pieces.append(t) }
                        else if let msg = ch["message"] as? [String: Any], let t = msg["content"] as? String { pieces.append(t) }
                        else if let t = ch["text"] as? String { pieces.append(t) }
                    }
                }
                let joined = pieces.joined()
                if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return joined }
            }
            if obj?["choices"] == nil {
                translateStatus = "AI 翻译返回格式不对，检查模型是否支持聊天接口"; return nil
            }
            translateStatus = "AI 翻译返回空译文，换个模型试试"
            return nil
        } catch let e as URLError where e.code == .timedOut {
            translateStatus = "AI 接口超时（\(Int(timeout)) 秒没回应）：检查网络、API 地址和模型"
            return nil
        } catch {
            translateStatus = "AI 翻译连不上接口：\(error.localizedDescription)"
            return nil
        }
    }
    private func aiTranslate(_ q: String, timeout: TimeInterval = 60) async -> String? {
        let system = "你是专业翻译引擎。把用户文本翻译为\(aiLangName)。只输出译文，不要解释、不要加引号、不要编号。原文不是\(aiLangName)时绝不能原样返回原文，即使原文很短也要翻译；专有名词、数字、链接可保留。"
        return await aiChat(system: system, user: q, timeout: timeout)
    }
    // 批量翻译：JSON 数组进、JSON 数组出，长度顺序严格对齐；解析失败返回 nil 由上层逐条重翻
    private func aiTranslateBatch(_ batch: [String]) async -> [String]? {
        guard let input = try? JSONEncoder().encode(batch),
              let inputStr = String(data: input, encoding: .utf8) else { return nil }
        let system = "你是专业翻译引擎。用户给你一个 JSON 字符串数组，把每条逐条翻译为\(aiLangName)。只输出一个 JSON 字符串数组，长度和顺序与输入完全一致，不要解释、不要 markdown 代码块、不要编号。原文不是\(aiLangName)时绝不能原样返回原文，即使原文很短也要翻译；已是\(aiLangName)的原样保留；专有名词、数字、链接可保留。"
        guard let out = await aiChat(system: system, user: inputStr, timeout: 60) else { return nil }
        return Self.parseTranslatedArray(out, expected: batch.count)
    }
    static func parseTranslatedArray(_ out: String, expected: Int) -> [String]? {
        var text = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") { // 去掉 markdown 代码块围栏
            text = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let lo = text.firstIndex(of: "["), let hi = text.lastIndex(of: "]"), lo < hi {
            let json = String(text[lo...hi])
            if let arr = try? JSONDecoder().decode([String].self, from: Data(json.utf8)), arr.count == expected {
                return arr
            }
        }
        if text.contains("@@@") { // 旧分隔符兜底
            let split = text.components(separatedBy: "@@@").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if split.count == expected { return split }
        }
        return nil
    }
    func testAI() {
        guard !aiTesting else { return } // 防重复点叠任务
        aiTestGeneration += 1
        let gen = aiTestGeneration
        aiTesting = true
        aiTestStatus = "测试中…（最多等 60 秒，慢模型耐心等）"
        // 看门狗：65 秒还没结果就强制复位并明示，绝不一直「测试中」
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 65_000_000_000)
            if gen == aiTestGeneration && aiTesting {
                aiTesting = false
                aiTestStatus = "测试超时（60 秒没回应）：检查网络、API 地址和模型，再点一次"
            }
        }
        Task { @MainActor in
            let saved = translateStatus
            let out = await aiTranslate("Hello, world", timeout: 60)
            guard gen == aiTestGeneration, aiTesting else { return } // 已被看门狗判超时，迟到结果不覆盖
            aiTesting = false // 状态必复位
            if let out, out.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello, world" {
                aiTestStatus = "接口通了但模型返回原文没翻译，换个模型试试"
            } else if let out {
                aiTestStatus = "接口通了，译文：\(out.prefix(40))"
            } else {
                aiTestStatus = translateStatus.isEmpty ? "测试失败：接口没返回结果，检查 API 地址、密钥和模型" : translateStatus
            }
            translateStatus = saved
        }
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
