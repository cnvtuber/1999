import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

// Google 收藏夹/脚本同步：OAuth 2.0 (PKCE) + Drive appDataFolder。
// 真同步需要用户自己的 Google OAuth iOS Client ID（在 Google Cloud Console 建 iOS 类型，
// Bundle ID 填 com.lulu.browser），在收藏夹页「谷歌同步」里粘贴一次即可；未填时可用
// Chrome 收藏 HTML/JSON 导入导出免登录同步。令牌只存本机钥匙串，不写进代码。

struct SyncPayload: Codable {
    var bookmarks: [Bookmark] = []
    var scripts: [UserScript] = []
    var updatedAt: Double = 0
}

@MainActor final class GoogleSync: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "googleSyncEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "googleSyncEnabled") }
    }
    @Published var clientID: String = UserDefaults.standard.string(forKey: "googleClientID") ?? "" {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespaces), forKey: "googleClientID") }
    }
    @Published var status = "未同步"
    @Published var accountEmail = UserDefaults.standard.string(forKey: "googleEmail") ?? ""
    @Published var busy = false
    var signedIn: Bool { Keychain.get("googleRefreshToken") != nil }
    private var session: ASWebAuthenticationSession?
    private var pending: Task<Void, Never>?
    private var suppressAuto = false

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    private var redirectScheme: String {
        // 123-abc.apps.googleusercontent.com -> com.googleusercontent.apps.123-abc
        let id = clientID.trimmingCharacters(in: .whitespaces)
        let head = id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps." + head
    }

    func signIn(store: Store) {
        let id = clientID.trimmingCharacters(in: .whitespaces)
        guard id.hasSuffix(".apps.googleusercontent.com") else {
            status = "先粘贴 Google OAuth iOS Client ID（…apps.googleusercontent.com）"; return
        }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: id),
            .init(name: "redirect_uri", value: redirectScheme + ":/oauth2redirect"),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email https://www.googleapis.com/auth/drive.appdata"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: redirectScheme) { [weak self] url, _ in
            guard let self else { return }
            guard let url, let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value else {
                Task { @MainActor in self.status = "谷歌登录已取消或失败" }; return
            }
            Task { @MainActor in await self.exchange(code: code, verifier: verifier, store: store) }
        }
        s.presentationContextProvider = self
        session = s; s.start()
    }

    func signOut() {
        Keychain.delete("googleRefreshToken"); Keychain.delete("googleAccessToken")
        accountEmail = ""; UserDefaults.standard.removeObject(forKey: "googleEmail")
        status = "已退出谷歌账号"
    }

    private func exchange(code: String, verifier: String, store: Store) async {
        busy = true; defer { busy = false }
        do {
            let tok = try await tokenRequest([
                "code": code, "client_id": clientID.trimmingCharacters(in: .whitespaces),
                "redirect_uri": redirectScheme + ":/oauth2redirect",
                "grant_type": "authorization_code", "code_verifier": verifier])
            if let r = tok["refresh_token"] as? String { Keychain.set(r, for: "googleRefreshToken") }
            if let a = tok["access_token"] as? String { Keychain.set(a, for: "googleAccessToken") }
            await fetchEmail()
            status = "谷歌登录成功，正在同步…"
            await syncNow(store: store)
        } catch { status = "登录失败：\(error.localizedDescription)" }
    }

    private func fetchEmail() async {
        guard let a = Keychain.get("googleAccessToken"),
              let url = URL(string: "https://openidconnect.googleapis.com/v1/userinfo") else { return }
        var req = URLRequest(url: url); req.setValue("Bearer \(a)", forHTTPHeaderField: "Authorization")
        if let (d, _) = try? await URLSession.shared.data(for: req),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let email = j["email"] as? String {
            accountEmail = email; UserDefaults.standard.set(email, forKey: "googleEmail")
        }
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
            .joined(separator: "&").data(using: .utf8)
        let (d, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            throw NSError(domain: "GoogleSync", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(data: d, encoding: .utf8) ?? "token 请求失败"])
        }
        return j
    }

    private func accessToken() async throws -> String {
        if let a = Keychain.get("googleAccessToken") { return a }
        guard let r = Keychain.get("googleRefreshToken") else {
            throw NSError(domain: "GoogleSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "未登录谷歌"])
        }
        let tok = try await tokenRequest([
            "refresh_token": r, "client_id": clientID.trimmingCharacters(in: .whitespaces),
            "grant_type": "refresh_token"])
        guard let a = tok["access_token"] as? String else {
            throw NSError(domain: "GoogleSync", code: 3, userInfo: [NSLocalizedDescriptionKey: "刷新令牌失败"])
        }
        Keychain.set(a, for: "googleAccessToken"); return a
    }

    /// 拉云端 -> 合并（按网址/脚本名去重）-> 推回云端。
    func syncNow(store: Store) async {
        guard enabled else { status = "同步开关未打开"; return }
        guard signedIn else { status = "先登录谷歌账号"; return }
        busy = true; defer { busy = false }
        do {
            let token = try await accessToken()
            let fileID = try await findFile(token: token)
            if let fileID, let remote = try await download(fileID: fileID, token: token) {
                merge(remote, into: store)
            }
            let payload = SyncPayload(bookmarks: store.data.bookmarks, scripts: store.data.scripts,
                                      updatedAt: Date().timeIntervalSince1970)
            let data = try JSONEncoder().encode(payload)
            try await upload(data: data, fileID: fileID, token: token)
            suppressAuto = true; store.save(); suppressAuto = false
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            status = "已同步 \(f.string(from: Date())) · 收藏 \(store.data.bookmarks.count) · 脚本 \(store.data.scripts.count)"
        } catch {
            if (error as NSError).code == 401 { Keychain.delete("googleAccessToken") }
            status = "同步失败：\(error.localizedDescription)"
        }
    }

    func scheduleAutoSync(store: Store) {
        guard enabled, signedIn, !suppressAuto else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { await self?.syncNow(store: store) }
        }
    }

    private func merge(_ remote: SyncPayload, into store: Store) {
        for b in remote.bookmarks where !store.data.bookmarks.contains(where: { $0.url == b.url }) {
            store.data.bookmarks.append(b)
        }
        for s in remote.scripts where !store.data.scripts.contains(where: { $0.name == s.name }) {
            store.data.scripts.append(s)
        }
    }

    private func drive(_ path: String, token: String, method: String = "GET", body: Data? = nil,
                       contentType: String? = nil) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/" + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let (d, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "GoogleSync", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "Drive 返回 \(code)"])
        }
        return d
    }

    private func findFile(token: String) async throws -> String? {
        let q = "name='lulu-sync.json'".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let d = try await drive("drive/v3/files?spaces=appDataFolder&q=\(q)&fields=files(id)", token: token)
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (j?["files"] as? [[String: Any]])?.first?["id"] as? String
    }

    private func download(fileID: String, token: String) async throws -> SyncPayload? {
        let d = try await drive("drive/v3/files/\(fileID)?alt=media", token: token)
        return try? JSONDecoder().decode(SyncPayload.self, from: d)
    }

    private func upload(data: Data, fileID: String?, token: String) async throws {
        if let fileID {
            _ = try await drive("upload/drive/v3/files/\(fileID)?uploadType=media", token: token,
                                method: "PATCH", body: data, contentType: "application/json")
        } else {
            let boundary = "lulu-\(UUID().uuidString)"
            var body = Data()
            body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
            body.append("{\"name\":\"lulu-sync.json\",\"parents\":[\"appDataFolder\"]}".data(using: .utf8)!)
            body.append("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n--\(boundary)--".data(using: .utf8)!)
            _ = try await drive("upload/drive/v3/files?uploadType=multipart", token: token,
                                method: "POST", body: body,
                                contentType: "multipart/related; boundary=\(boundary)")
        }
    }

    static func randomString(_ n: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

enum Keychain {
    static func set(_ value: String, for key: String) {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: key,
                                kSecValueData as String: Data(value.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrAccount as String: key] as CFDictionary)
    }
}

// MARK: - Chrome 收藏 HTML / JSON 导入导出（免登录同步路径）

enum BookmarkIO {
    static func exportHTML(_ bookmarks: [Bookmark]) -> String {
        var lines = ["<!DOCTYPE NETSCAPE-Bookmark-file-1>",
                     "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
                     "<TITLE>Bookmarks</TITLE><H1>Bookmarks</H1><DL><p>"]
        var currentFolder: String? = nil
        for b in bookmarks.sorted(by: { ($0.folder ?? "") < ($1.folder ?? "") }) {
            if b.folder != currentFolder {
                if currentFolder != nil { lines.append("</DL><p>") }
                currentFolder = b.folder
                if let f = b.folder { lines.append("<DT><H3>\(escape(f))</H3><DL><p>") }
            }
            lines.append("<DT><A HREF=\"\(escape(b.url))\">\(escape(b.title))</A>")
        }
        if currentFolder != nil { lines.append("</DL><p>") }
        lines.append("</DL>")
        return lines.joined(separator: "\n")
    }

    static func importAny(_ data: Data) -> [Bookmark] {
        if let list = try? JSONDecoder().decode([Bookmark].self, from: data) { return list }
        if let payload = try? JSONDecoder().decode(SyncPayload.self, from: data) { return payload.bookmarks }
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        return importHTML(html)
    }

    static func importHTML(_ html: String) -> [Bookmark] {
        var result: [Bookmark] = []
        var folder: String? = nil
        let pattern = "<H3[^>]*>([^<]+)</H3>|<A\\s+[^>]*HREF=\"([^\"]+)\"[^>]*>([^<]*)</A>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.range(at: 1).location != NSNotFound {
                folder = unescape(ns.substring(with: m.range(at: 1)))
            } else if m.range(at: 2).location != NSNotFound {
                let url = unescape(ns.substring(with: m.range(at: 2)))
                let title = unescape(ns.substring(with: m.range(at: 3)))
                if url.hasPrefix("http") {
                    result.append(Bookmark(title: title.isEmpty ? url : title, url: url, folder: folder))
                }
            }
        }
        return result
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespaces)
    }
}
