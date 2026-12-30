import Foundation
import WebKit
import Combine
import UIKit

enum SearchEngine: String, CaseIterable, Identifiable {
    case google = "Google", bing = "Bing", duckduckgo = "DuckDuckGo", baidu = "百度"
    var id: String { rawValue }
    func url(_ q: String) -> String {
        let e = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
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
    @Published var searchEngine: SearchEngine = SearchEngine(rawValue: UserDefaults.standard.string(forKey: "searchEngine") ?? "") ?? .google {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: "searchEngine") }
    }
    @Published var googleSync = GoogleSync()
    @Published var findRequested = false
    @Published var isTranslated = false
    @Published var translateLang: String = UserDefaults.standard.string(forKey: "translateLang") ?? "zh-CN" {
        didSet { UserDefaults.standard.set(translateLang, forKey: "translateLang") }
    }
    weak var webView: WKWebView?
    private var cancellables: Set<AnyCancellable> = []
    private var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lulu.json")
    }
    init() {
        googleSync.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = displayAddress
    }
    func load() {
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = displayAddress
    }
    func save() {
        if let d = try? JSONEncoder().encode(data) { try? d.write(to: file) }
        googleSync.scheduleAutoSync(store: self)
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
        guard let url = URL(string: t) else { return }
        if data.tabs.indices.contains(data.activeTab) { data.tabs[data.activeTab].url = t }
        address = url.host ?? t; save(); load(url)
    }
    func load(_ url: URL) {
        guard let wv = webView else { return }
        ScriptEngine.install(into: wv, url: url, store: self)
        wv.load(URLRequest(url: url))
    }
    func newTab(_ url: String = "", isPrivate: Bool = false) {
        data.tabs.append(TabState(url: url, isPrivate: isPrivate))
        data.activeTab = data.tabs.count - 1; save()
        address = displayAddress; pageTitle = ""; faviconURL = nil; videos = []
        if !url.isEmpty { navigate(url) }
    }
    func switchTab(_ i: Int) {
        guard data.tabs.indices.contains(i) else { return }
        data.activeTab = i; save()
        address = displayAddress; pageTitle = activeTab?.title ?? ""; faviconURL = nil; videos = []
        if let u = activeURL { load(u) }
    }
    func closeTab(_ i: Int) {
        guard data.tabs.indices.contains(i) else { return }
        if data.tabs.count == 1 { data.tabs = [TabState()]; data.activeTab = 0 }
        else {
            data.tabs.remove(at: i)
            data.activeTab = min(data.activeTab, data.tabs.count - 1)
        }
        save(); address = displayAddress
        if let u = activeURL { load(u) }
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
        webView?.customUserAgent = desktopMode
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
            : nil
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
            isTranslated = false; return
        }
        let lang = translateLang
        let js = """
        (async function(){
          if(window.__luluOrig){ window.__luluRestore(); }
          var nodes=[]; var walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
          var n; while(n=walker.nextNode()){ var t=n.nodeValue.trim();
            if(t.length>1 && /[A-Za-z\u3040-\u30ff\uac00-\ud7af]/.test(t) && n.parentElement && !/SCRIPT|STYLE|TEXTAREA|INPUT/.test(n.parentElement.tagName)) nodes.push(n); }
          nodes=nodes.slice(0,300);
          window.__luluOrig=nodes.map(function(x){return x.nodeValue});
          window.__luluNodes=nodes;
          window.__luluRestore=function(){ if(window.__luluNodes){window.__luluNodes.forEach(function(x,i){x.nodeValue=window.__luluOrig[i]});} };
          var chunks=[]; var cur=[]; var len=0;
          nodes.forEach(function(x){ var v=x.nodeValue.trim();
            if(len+v.length>1200 && cur.length){chunks.push(cur);cur=[];len=0;}
            cur.push(x); len+=v.length+4; });
          if(cur.length) chunks.push(cur);
          for(var c=0;c<chunks.length;c++){
            var group=chunks[c];
            var q=group.map(function(x){return x.nodeValue.trim()}).join('\\n@@@\\n');
            try{
              var r=await fetch('https://api.mymemory.translated.net/get?q='+encodeURIComponent(q)+'&langpair=autodetect|__LANG__');
              var j=await r.json();
              var out=(j.responseData&&j.responseData.translatedText)||'';
              var parts=out.split(/\\s*@@@\\s*/);
              group.forEach(function(x,i){ if(parts[i]) x.nodeValue=parts[i]; });
            }catch(e){}
          }
        })()
        """.replacingOccurrences(of: "__LANG__", with: lang)
        webView?.evaluateJavaScript(js, completionHandler: nil)
        isTranslated = true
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
                let name = resp.suggestedFilename ?? item.name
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
