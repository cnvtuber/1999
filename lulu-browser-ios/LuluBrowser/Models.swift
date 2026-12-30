import Foundation

struct Bookmark: Codable, Identifiable { var id = UUID(); var title: String; var url: String; var folder: String? = nil }
struct TabState: Codable, Identifiable {
    var id = UUID(); var url: String = ""; var title: String = ""; var isPrivate: Bool = false
    init(id: UUID = UUID(), url: String = "", title: String = "", isPrivate: Bool = false) {
        self.id = id; self.url = url; self.title = title; self.isPrivate = isPrivate
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
    }
}
struct HistoryItem: Codable, Identifiable { var id = UUID(); var title: String; var url: String; var date: Date = Date() }
struct DownloadItem: Codable, Identifiable {
    var id = UUID(); var name: String; var url: String; var path: String = ""
    var size: Int64 = 0; var date: Date = Date(); var done: Bool = false
}
struct Shortcut: Codable, Identifiable { var id = UUID(); var title: String; var url: String }

struct UserScript: Codable, Identifiable {
    var id = UUID(); var name: String; var code: String; var enabled: Bool = true
    var matches: [String] { meta("match") }
    var includes: [String] { meta("include") }
    var excludes: [String] { meta("exclude") }
    var runAt: String { meta("run-at").first ?? "document-end" }
    func meta(_ key: String) -> [String] {
        code.components(separatedBy: .newlines).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("// @\(key)") else { return nil }
            return t.dropFirst(4 + key.count).trimmingCharacters(in: .whitespaces)
        }
    }
    func applies(to url: URL) -> Bool {
        let s = url.absoluteString
        if excludes.contains(where: { Self.glob($0, s) }) { return false }
        let pats = matches + includes
        if pats.isEmpty { return true }
        return pats.contains { Self.glob($0, s) }
    }
    static func glob(_ pattern: String, _ value: String) -> Bool {
        var p = pattern
        if p == "<all_urls>" { return true }
        // Convert match pattern scheme://host/path to regex
        var regex = "^"
        for ch in p {
            if ch == "*" { regex += ".*" }
            else if ".+?^$()[]{}|\\".contains(ch) { regex += "\\" + String(ch) }
            else { regex += String(ch) }
        }
        regex += "$"
        // *.example.com should also match example.com
        regex = regex.replacingOccurrences(of: "://.*\\.", with: "://(.*\\.)?")
        return value.range(of: regex, options: .regularExpression) != nil
    }
    static func parseName(_ code: String) -> String {
        for line in code.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("// @name") { return t.dropFirst(9).trimmingCharacters(in: .whitespaces) }
        }
        return "未命名脚本"
    }
}

struct Persisted: Codable {
    var tabs: [TabState] = [TabState()]
    var activeTab: Int = 0
    var bookmarks: [Bookmark] = []
    var scripts: [UserScript] = []
    var gmValues: [String: String] = [:]
    var history: [HistoryItem] = []
    var downloads: [DownloadItem] = []
    var shortcuts: [Shortcut] = []
    var extensions: [BrowserExtension] = []
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tabs = try c.decodeIfPresent([TabState].self, forKey: .tabs) ?? [TabState()]
        if tabs.isEmpty { tabs = [TabState()] }
        activeTab = max(0, min(try c.decodeIfPresent(Int.self, forKey: .activeTab) ?? 0, tabs.count - 1))
        bookmarks = try c.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
        scripts = try c.decodeIfPresent([UserScript].self, forKey: .scripts) ?? []
        gmValues = try c.decodeIfPresent([String: String].self, forKey: .gmValues) ?? [:]
        history = try c.decodeIfPresent([HistoryItem].self, forKey: .history) ?? []
        downloads = try c.decodeIfPresent([DownloadItem].self, forKey: .downloads) ?? []
        shortcuts = try c.decodeIfPresent([Shortcut].self, forKey: .shortcuts) ?? []
        extensions = try c.decodeIfPresent([BrowserExtension].self, forKey: .extensions) ?? []
        // 清理旧版本默认固定网页
        bookmarks.removeAll { $0.url.contains("haijiao.com") && $0.title == "海角" }
        for i in tabs.indices where tabs[i].url.contains("haijiao.com/home") { tabs[i].url = ""; tabs[i].title = "" }
    }
}
