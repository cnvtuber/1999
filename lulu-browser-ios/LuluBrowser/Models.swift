import Foundation

struct Bookmark: Codable, Identifiable { var id = UUID(); var title: String; var url: String; var folder: String? = nil }
struct TabState: Codable, Identifiable { var id = UUID(); var url: String; var title: String = "" }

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
    var tabs: [TabState] = [TabState(url: "https://haijiao.com/home")]
    var activeTab: Int = 0
    var bookmarks: [Bookmark] = [Bookmark(title: "海角", url: "https://haijiao.com/home")]
    var scripts: [UserScript] = []
    var gmValues: [String: String] = [:]
}
