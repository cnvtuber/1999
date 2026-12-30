import Foundation
import WebKit
import Combine

@MainActor final class Store: ObservableObject {
    @Published var data = Persisted()
    @Published var address = ""
    @Published var progress: Double = 0
    @Published var canBack = false
    @Published var canForward = false
    @Published var menuCommands: [(script: String, title: String)] = []
    @Published var consoleLog: [String] = []
    @Published var videos: [FoundVideo] = []
    @Published var sniffEnabled: Bool = UserDefaults.standard.bool(forKey: "sniffEnabled") {
        didSet { UserDefaults.standard.set(sniffEnabled, forKey: "sniffEnabled") }
    }
    @Published var googleSync = GoogleSync()
    weak var webView: WKWebView?
    private var cancellables: Set<AnyCancellable> = []
    private var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lulu.json")
    }
    init() {
        googleSync.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = data.tabs[safe: data.activeTab]?.url ?? ""
    }
    func load() {
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Persisted.self, from: d) { data = p }
        address = data.tabs[safe: data.activeTab]?.url ?? ""
    }
    func save() {
        if let d = try? JSONEncoder().encode(data) { try? d.write(to: file) }
        googleSync.scheduleAutoSync(store: self)
    }
    var activeURL: URL? { URL(string: data.tabs[safe: data.activeTab]?.url ?? "") }
    func navigate(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if !t.contains("://") {
            t = t.contains(".") && !t.contains(" ") ? "https://" + t
                : "https://www.bing.com/search?q=" + (t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)
        }
        guard let url = URL(string: t) else { return }
        if data.tabs.indices.contains(data.activeTab) { data.tabs[data.activeTab].url = t }
        address = t; save(); load(url)
    }
    func load(_ url: URL) {
        guard let wv = webView else { return }
        ScriptEngine.install(into: wv, url: url, store: self)
        wv.load(URLRequest(url: url))
    }
    func newTab(_ url: String = "https://haijiao.com/home") {
        data.tabs.append(TabState(url: url)); data.activeTab = data.tabs.count - 1; save(); navigate(url)
    }
    func switchTab(_ i: Int) {
        data.activeTab = i; save()
        if let u = activeURL { address = u.absoluteString; load(u) }
    }
    func closeTab(_ i: Int) {
        guard data.tabs.count > 1 else { return }
        data.tabs.remove(at: i); data.activeTab = min(data.activeTab, data.tabs.count - 1); save(); switchTab(data.activeTab)
    }
    func toggleBookmark() {
        guard let u = activeURL else { return }
        if let i = data.bookmarks.firstIndex(where: { $0.url == u.absoluteString }) { data.bookmarks.remove(at: i) }
        else { data.bookmarks.append(Bookmark(title: webView?.title ?? u.host ?? u.absoluteString, url: u.absoluteString)) }
        save()
    }
    var isBookmarked: Bool { data.bookmarks.contains { $0.url == activeURL?.absoluteString } }
}
extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
