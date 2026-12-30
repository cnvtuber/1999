import SwiftUI
import WebKit
import Compression
import UniformTypeIdentifiers

struct BrowserExtension: Codable, Identifiable {
    var id = UUID()
    var extID: String = ""
    var name: String
    var desc: String = ""
    var version: String = "1.0"
    var enabled: Bool = true
    var matches: [String] = ["*://*/*"]
    var category: String = "工具"; var icon: String = "puzzlepiece.extension.fill"; var contentJS: String = ""
    var popupHTML: String = ""
    var runAt: String = "document_end"
    var excludeMatches: [String] = []
    // declarativeNetRequest 静态规则翻译成的 WKContentRuleList JSON（去广告扩展核心）
    var blockRulesJSON: String = ""
    var blockRuleCount: Int = 0
    // 解包落盘目录名（Documents/Extensions/<packageDir>），iOS 18.4+ 交给 WKWebExtension 真跑
    var packageDir: String = ""
    init(id: UUID = UUID(), extID: String = "", name: String, desc: String = "", version: String = "1.0",
         enabled: Bool = true, matches: [String] = ["*://*/*"], category: String = "工具",
         icon: String = "puzzlepiece.extension.fill", contentJS: String = "", popupHTML: String = "",
         runAt: String = "document_end", excludeMatches: [String] = []) {
        self.id = id; self.extID = extID; self.name = name; self.desc = desc; self.version = version
        self.enabled = enabled; self.matches = matches; self.category = category; self.icon = icon
        self.contentJS = contentJS; self.popupHTML = popupHTML; self.runAt = runAt
        self.excludeMatches = excludeMatches
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        extID = try c.decodeIfPresent(String.self, forKey: .extID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "扩展"
        desc = try c.decodeIfPresent(String.self, forKey: .desc) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        matches = try c.decodeIfPresent([String].self, forKey: .matches) ?? ["*://*/*"]
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "工具"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "puzzlepiece.extension.fill"
        contentJS = try c.decodeIfPresent(String.self, forKey: .contentJS) ?? ""
        popupHTML = try c.decodeIfPresent(String.self, forKey: .popupHTML) ?? ""
        runAt = try c.decodeIfPresent(String.self, forKey: .runAt) ?? "document_end"
        excludeMatches = try c.decodeIfPresent([String].self, forKey: .excludeMatches) ?? []
        blockRulesJSON = try c.decodeIfPresent(String.self, forKey: .blockRulesJSON) ?? ""
        blockRuleCount = try c.decodeIfPresent(Int.self, forKey: .blockRuleCount) ?? 0
        packageDir = try c.decodeIfPresent(String.self, forKey: .packageDir) ?? ""
    }
}

enum ExtensionInstaller {
    // 解析 zip/crx（stored + deflate），返回文件名->数据
    // 路径规范化：manifest 里规则/脚本路径常带前导 "/"（uBOL Chrome 版 /rulesets/...），
    // 包内实际键无斜杠，不规范化查找落空、规则变 0 条。
    static func normalizePath(_ p: String) -> String {
        var t = p
        while t.hasPrefix("/") { t = String(t.dropFirst()) }
        if t.hasPrefix("./") { t = String(t.dropFirst(2)) }
        return t
    }
    static func lookup(_ files: [String: Data], prefix: String, _ path: String) -> Data? {
        let p = normalizePath(path)
        if let d = files[prefix + p] ?? files[p] { return d }
        return files.first { normalizePath($0.key).hasSuffix("/" + p) }?.value
    }
    // 剥 CRX 头返回 zip 部分。CRX3: Cr24+version(3)+headerLen；CRX2: Cr24+version(2)+pubKeyLen+sigLen。
    static func zipPart(_ data: Data) -> Data {
        guard data.count > 12, data[0] == 0x43, data[1] == 0x72, data[2] == 0x32, data[3] == 0x34 else { return data }
        func u32(_ o: Int) -> Int { Int(data[o]) | Int(data[o+1]) << 8 | Int(data[o+2]) << 16 | Int(data[o+3]) << 24 }
        let version = u32(4)
        let off: Int
        if version == 3 { off = 12 + u32(8) }
        else if version == 2, data.count > 16 { off = 16 + u32(8) + u32(12) }
        else { return data }
        guard off > 0, off < data.count else { return data }
        return data.subdata(in: off..<data.count)
    }
    // manifest 键选择：basename 必须是 manifest.json，取路径最浅的（子目录包也认，不误认 foo-manifest.json）
    static func manifestKey(in files: [String: Data]) -> String? {
        files.keys.filter { ($0 as NSString).lastPathComponent == "manifest.json" }
            .sorted { $0.components(separatedBy: "/").count < $1.components(separatedBy: "/").count }
            .first
    }
    static func unzip(_ data: Data, wanted: ((String) -> Bool)? = nil) -> [String: Data] {
        let d = zipPart(data)
        var out: [String: Data] = [:]
        // 先走中央目录（很多 zip 本地头 compSize=0 用 data descriptor，旧解析直接失败）；
        // 中央目录没拿到 manifest 时再走本地头补齐，避免过滤/单条失败整包误报无 manifest。
        if let cd = unzipCentral(d, wanted: wanted), !cd.isEmpty {
            if wanted == nil || manifestKey(in: cd) != nil || !cd.isEmpty && wanted!("manifest.json") == false { return cd }
            out = cd
        }
        var i = 0
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 | Int(d[o+2]) << 16 | Int(d[o+3]) << 24 }
        while i + 30 < d.count {
            guard d[i] == 0x50, d[i+1] == 0x4B, d[i+2] == 0x03, d[i+3] == 0x04 else { break }
            let method = u16(i + 8)
            let compSize = u32(i + 18)
            let nameLen = u16(i + 26)
            let extraLen = u16(i + 28)
            let nameStart = i + 30
            guard nameStart + nameLen <= d.count,
                  let name = String(data: d.subdata(in: nameStart..<nameStart+nameLen), encoding: .utf8) else { break }
            let dataStart = nameStart + nameLen + extraLen
            guard dataStart + compSize <= d.count else { break }
            if (wanted == nil || wanted!(name)), out[name] == nil {
                let comp = d.subdata(in: dataStart..<dataStart+compSize)
                if method == 0 { out[name] = comp }
                else if method == 8, let dec = inflate(comp) { out[name] = dec }
            }
            i = dataStart + compSize
        }
        return out
    }
    static func unzipCentral(_ d: Data, wanted: ((String) -> Bool)? = nil) -> [String: Data]? {
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 | Int(d[o+2]) << 16 | Int(d[o+3]) << 24 }
        var eocd = -1
        var j = d.count - 22
        while j >= 0 {
            if d[j] == 0x50, d[j+1] == 0x4B, d[j+2] == 0x05, d[j+3] == 0x06 { eocd = j; break }
            j -= 1
        }
        guard eocd >= 0 else { return nil }
        var i = u32(eocd + 16)
        var out: [String: Data] = [:]
        while i + 46 <= d.count, d[i] == 0x50, d[i+1] == 0x4B, d[i+2] == 0x01, d[i+3] == 0x02 {
            let method = u16(i + 10)
            var compSize = u32(i + 20)
            let nameLen = u16(i + 28); let extraLen = u16(i + 30); let commentLen = u16(i + 32)
            var localOff = u32(i + 42)
            var uncompSize64 = u32(i + 24)
            // ZIP64 extra (0x0001)：字段为 0xFFFFFFFF 时真值按 uncomp/comp/localOff 顺序存在 extra 里
            var ex = i + 46 + nameLen
            let exEnd = min(ex + extraLen, d.count)
            while ex + 4 <= exEnd {
                let tag = u16(ex); let len = u16(ex + 2)
                if tag == 0x0001 {
                    var q = ex + 4
                    func u64() -> Int { defer { q += 8 }
                        return (0..<8).reduce(0) { $0 | Int(d[q + $1]) << (8 * $1) } }
                    if uncompSize64 == 0xFFFFFFFF, q + 8 <= exEnd { uncompSize64 = u64() }
                    if compSize == 0xFFFFFFFF, q + 8 <= exEnd { compSize = u64() }
                    if localOff == 0xFFFFFFFF, q + 8 <= exEnd { localOff = u64() }
                }
                ex += 4 + len
            }
            guard i + 46 + nameLen <= d.count,
                  let name = String(data: d.subdata(in: i+46..<i+46+nameLen), encoding: .utf8) else { break }
            if (wanted == nil || wanted!(name)), uncompSize64 <= 48 * 1024 * 1024,
               localOff + 30 <= d.count, d[localOff] == 0x50, d[localOff+1] == 0x4B {
                let ln = u16(localOff + 26); let le = u16(localOff + 28)
                let start = localOff + 30 + ln + le
                if start + compSize <= d.count {
                    let comp = d.subdata(in: start..<start+compSize)
                    if method == 0 { out[name] = comp }
                    else if method == 8, let dec = inflate(comp) { out[name] = dec }
                }
            }
            i += 46 + nameLen + extraLen + commentLen
        }
        return out
    }
    static func inflate(_ raw: Data) -> Data? {
        // Apple Compression 的 COMPRESSION_ZLIB 是 raw deflate（无 zlib 头尾），
        // zip 条目正是 raw deflate，直接解。旧版包 78 9C 头 + 假 adler 尾，
        // 解码直接失败返回 0，所有 deflate 条目（含 manifest.json）全丢——
        // 这就是装 AdGuard 报「包里没有 manifest.json」的根因。
        var cap = max(raw.count * 8, 65536)
        while cap <= 64 * 1024 * 1024 {
            var dst = Data(count: cap)
            let n = dst.withUnsafeMutableBytes { dp in
                raw.withUnsafeBytes { sp in
                    compression_decode_buffer(dp.baseAddress!.assumingMemoryBound(to: UInt8.self), cap,
                                              sp.baseAddress!.assumingMemoryBound(to: UInt8.self), raw.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 && n < cap { return dst.prefix(n) }
            if n == 0 { return nil }
            cap *= 2 // 输出可能被截断（大规则文件压缩比高），扩容重试
        }
        return nil
    }
    // 流式解包落盘：逐条解压逐条写文件，不把整包塞内存（AdGuard 解压后 157MB）。
    // 落盘目录供 iOS 18.4+ WKWebExtension(resourceBaseURL:) 真跑；manifest 在子目录时剥前缀。
    // 返回目录名（Documents/Extensions/<name>），失败返回空串走兼容层兜底。
    static func extractPackage(_ data: Data, key: String) -> String {
        let safeKey = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safeKey.isEmpty else { return "" }
        let head = unzip(data, wanted: { ($0 as NSString).lastPathComponent == "manifest.json" })
        guard let mk = manifestKey(in: head) else { return "" }
        let prefix = String(mk.dropLast("manifest.json".count))
        let fm = FileManager.default
        let base = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true)
        let dest = base.appendingPathComponent(safeKey, isDirectory: true)
        let tmp = base.appendingPathComponent(".tmp-" + safeKey, isDirectory: true)
        try? fm.removeItem(at: tmp)
        do { try fm.createDirectory(at: tmp, withIntermediateDirectories: true) } catch { return "" }
        let d = zipPart(data)
        var wroteManifest = false
        var total = 0
        // 复用中央目录逐条取（wanted 全取会全量进内存，这里按条目名单逐个解）
        let names = centralNames(d)
        guard !names.isEmpty else { try? fm.removeItem(at: tmp); return "" }
        for name in names {
            guard name.hasPrefix(prefix) else { continue }
            let rel = String(name.dropFirst(prefix.count))
            if rel.isEmpty || rel.hasSuffix("/") { continue }
            // 防路径穿越
            if rel.contains("..") || rel.hasPrefix("/") { continue }
            let files = unzip(data, wanted: { $0 == name })
            guard let content = files[name] else { continue }
            total += content.count
            if total > 640 * 1024 * 1024 { try? fm.removeItem(at: tmp); return "" }
            let out = tmp.appendingPathComponent(rel)
            do {
                try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: out, options: .atomic)
            } catch { try? fm.removeItem(at: tmp); return "" }
            if rel == "manifest.json" { wroteManifest = true }
        }
        guard wroteManifest else { try? fm.removeItem(at: tmp); return "" }
        patchForWebKit(dir: tmp)
        try? fm.removeItem(at: dest)
        do { try fm.moveItem(at: tmp, to: dest) } catch { try? fm.removeItem(at: tmp); return "" }
        return safeKey
    }
    static func centralNames(_ d: Data) -> [String] {
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 | Int(d[o+2]) << 16 | Int(d[o+3]) << 24 }
        var eocd = -1; var j = d.count - 22
        while j >= 0 {
            if d[j] == 0x50, d[j+1] == 0x4B, d[j+2] == 0x05, d[j+3] == 0x06 { eocd = j; break }
            j -= 1
        }
        guard eocd >= 0 else { return [] }
        var i = u32(eocd + 16); var names: [String] = []
        while i + 46 <= d.count, d[i] == 0x50, d[i+1] == 0x4B, d[i+2] == 0x01, d[i+3] == 0x02 {
            let nameLen = u16(i + 28); let extraLen = u16(i + 30); let commentLen = u16(i + 32)
            guard i + 46 + nameLen <= d.count,
                  let name = String(data: d.subdata(in: i+46..<i+46+nameLen), encoding: .utf8) else { break }
            names.append(name)
            i += 46 + nameLen + extraLen + commentLen
        }
        return names
    }
    static func packageURL(_ dirName: String) -> URL? {
        guard !dirName.isEmpty else { return nil }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true)
            .appendingPathComponent(dirName, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) ? url : nil
    }
// 落盘包 manifest 里读弹窗路径（action/browser_action.default_popup）
    static func popupPath(in dir: URL) -> String? {
        guard let d = FileManager.default.contents(atPath: dir.appendingPathComponent("manifest.json").path),
              let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        let action = (m["action"] as? [String: Any]) ?? (m["browser_action"] as? [String: Any])
        guard let pop = action?["default_popup"] as? String, !pop.isEmpty else { return nil }
        return normalizePath(pop)
    }
    static func removePackage(_ dirName: String) {
        guard !dirName.isEmpty else { return }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true).appendingPathComponent(dirName)
        try? FileManager.default.removeItem(at: url)
    }
    // WebKit 缺失 API 垫片（参考 athasdev/browser 的做法）：background/content script 前先跑垫片，
    // 缺失的 chrome.* 命名空间给无害替身，避免扩展启动时碰到 undefined 直接停。
    static let compatScriptName = "__orange_compat.js"
    static let compatScript = #"""
    (()=>{const ns=[globalThis.chrome,globalThis.browser].filter(Boolean);if(!ns.length)return;
    const ev=()=>{const s=new Set();return{addListener:f=>s.add(f),removeListener:f=>s.delete(f),hasListener:f=>s.has(f),hasListeners:()=>s.size>0}};
    const ans=(v,cb)=>{if(typeof cb==="function"){setTimeout(()=>cb(v));return undefined}return Promise.resolve(v)};
    const last=a=>a.length&&typeof a[a.length-1]==="function"?a[a.length-1]:undefined;
    const def=(n,v)=>{for(const x of ns){if(x[n]!==undefined)continue;try{Object.defineProperty(x,n,{value:v,configurable:true,enumerable:true})}catch(e){}}};
    let nid=0;
    def("notifications",{create:(...a)=>ans(typeof a[0]==="string"?a[0]:"n"+(++nid),last(a)),update:(...a)=>ans(false,last(a)),clear:(...a)=>ans(false,last(a)),getAll:(...a)=>ans({},last(a)),getPermissionLevel:(...a)=>ans("denied",last(a)),onClicked:ev(),onClosed:ev(),onButtonClicked:ev(),onShowSettings:ev(),onPermissionLevelChanged:ev()});
    def("idle",{queryState:(...a)=>ans("active",last(a)),setDetectionInterval:()=>{},getAutoLockDelay:(...a)=>ans(0,last(a)),onStateChanged:ev()});
    def("offscreen",{createDocument:(...a)=>ans(undefined,last(a)),closeDocument:(...a)=>ans(undefined,last(a)),hasDocument:(...a)=>ans(false,last(a)),Reason:{}});})();
    """#
    static func patchForWebKit(dir: URL) {
        let fm = FileManager.default
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = fm.contents(atPath: manifestURL.path),
              var m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        try? Data(compatScript.utf8).write(to: dir.appendingPathComponent(compatScriptName), options: .atomic)
        var changed = false
        if var bg = m["background"] as? [String: Any] {
            if let worker = bg["service_worker"] as? String, worker != "__orange_background.js" {
                let isModule = bg["type"] as? String == "module"
                let path = "/" + normalizePath(worker)
                let wrapper = isModule ? "import \"/\(compatScriptName)\";\nimport \"\(path)\";\n"
                                       : "importScripts(\"/\(compatScriptName)\", \"\(path)\");\n"
                try? Data(wrapper.utf8).write(to: dir.appendingPathComponent("__orange_background.js"), options: .atomic)
                bg["service_worker"] = "__orange_background.js"; changed = true
            }
            if let scripts = bg["scripts"] as? [String], scripts.first != compatScriptName {
                bg["scripts"] = [compatScriptName] + scripts; changed = true
            }
            m["background"] = bg
        }
        if var cs = m["content_scripts"] as? [[String: Any]] {
            for i in cs.indices {
                guard var js = cs[i]["js"] as? [String], js.first != compatScriptName,
                      cs[i]["world"] as? String != "MAIN" else { continue }
                js.insert(compatScriptName, at: 0); cs[i]["js"] = js; changed = true
            }
            m["content_scripts"] = cs
        }
        if changed, let out = try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .withoutEscapingSlashes]) {
            try? out.write(to: manifestURL, options: .atomic)
        }
    }
    // 两遍解压：大包（AdGuard 33MB/ABP 84MB，解压后 149/356MB）全量解压会爆内存闪退。
    // 先只取 manifest+语言包，算出真正需要的文件（脚本/popup/DNR 规则），再只解压这些。
    static func parsePackage(_ data: Data, extID: String = "") -> BrowserExtension? {
        let head = unzip(data, wanted: { ($0 as NSString).lastPathComponent == "manifest.json" || $0.contains("_locales/") })
        guard let mk = manifestKey(in: head),
              let md = head[mk],
              let m = try? JSONSerialization.jsonObject(with: md) as? [String: Any] else { return nil }
        let prefix = String(mk.dropLast("manifest.json".count))
        var need = Set<String>()
        var popDir = ""
        if let scripts = m["content_scripts"] as? [[String: Any]] {
            for sc in scripts {
                for f in ((sc["js"] as? [String]) ?? []) + ((sc["css"] as? [String]) ?? []) {
                    need.insert(normalizePath(f))
                }
            }
        }
        let action = (m["action"] as? [String: Any]) ?? (m["browser_action"] as? [String: Any])
        if let pop = action?["default_popup"] as? String {
            need.insert(normalizePath(pop))
            popDir = (normalizePath(pop) as NSString).deletingLastPathComponent
        }
        if let dnr = m["declarative_net_request"] as? [String: Any],
           let rs = dnr["rule_resources"] as? [[String: Any]] {
            for r in rs {
                if let en = r["enabled"] as? Bool, !en { continue }
                if let path = r["path"] as? String { need.insert(normalizePath(path)) }
            }
        }
        var files = unzip(data, wanted: { name in
            let n = normalizePath(name)
            if (n as NSString).lastPathComponent == "manifest.json" || n.contains("_locales/") { return true }
            if need.contains(n) || need.contains(where: { n.hasSuffix("/" + $0) }) { return true }
            // popup 引用的 js/css/html（同目录小文件）
            if !popDir.isEmpty, n.hasPrefix(popDir + "/"),
               ["js", "css", "html", "htm"].contains((n as NSString).pathExtension.lowercased()) { return true }
            _ = prefix
            return false
        })
        for (k, v) in head where files[k] == nil { files[k] = v }
        return parse(files, extID: extID)
    }
    static func parse(_ files: [String: Data], extID: String = "") -> BrowserExtension? {
        guard let mk = manifestKey(in: files), let md = files[mk],
              let m = try? JSONSerialization.jsonObject(with: md) as? [String: Any] else { return nil }
        let prefix = String(mk.dropLast("manifest.json".count))
        func msg(_ v: String?) -> String {
            guard let v else { return "" }
            if v.hasPrefix("__MSG_"), v.hasSuffix("__") {
                let key = String(v.dropFirst(6).dropLast(2))
                for loc in ["zh_CN", "zh_TW", "en", "en_US"] {
                    if let d = lookup(files, prefix: prefix, "_locales/\(loc)/messages.json"),
                       let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                       let e = o[key] as? [String: Any], let t = e["message"] as? String { return t }
                }
            }
            return v
        }
        var ext = BrowserExtension(name: msg(m["name"] as? String).isEmpty ? "扩展" : msg(m["name"] as? String))
        ext.extID = extID
        ext.desc = msg(m["description"] as? String)
        ext.version = (m["version"] as? String) ?? "1.0"
        var jsParts: [String] = []
        var matches: [String] = []
        if let scripts = m["content_scripts"] as? [[String: Any]] {
            for s in scripts {
                matches += (s["matches"] as? [String]) ?? []
                ext.excludeMatches += (s["exclude_matches"] as? [String]) ?? []
                if let r = s["run_at"] as? String { ext.runAt = r }
                for f in (s["js"] as? [String]) ?? [] {
                    if let d = lookup(files, prefix: prefix, f), let code = String(data: d, encoding: .utf8) {
                        jsParts.append(code)
                    }
                }
                for f in (s["css"] as? [String]) ?? [] {
                    if let d = lookup(files, prefix: prefix, f), let css = String(data: d, encoding: .utf8) {
                        let esc = css.replacingOccurrences(of: "`", with: "\\`")
                        jsParts.append("var st=document.createElement('style');st.textContent=`\(esc)`;document.head.appendChild(st);")
                    }
                }
            }
        }
        ext.matches = matches.isEmpty ? ["*://*/*"] : matches
        ext.contentJS = jsParts.joined(separator: "\n;\n")
        let action = (m["action"] as? [String: Any]) ?? (m["browser_action"] as? [String: Any])
        if let pop = action?["default_popup"] as? String,
           let d = lookup(files, prefix: prefix, pop),
           var html = String(data: d, encoding: .utf8) {
            // 内联 popup 引用的外部 js/css（旧版只存 HTML，popup 打开是死的）
            let popDir = (pop as NSString).deletingLastPathComponent
            func resolve(_ ref: String) -> String? {
                let clean = ref.hasPrefix("/") ? String(ref.dropFirst()) : ref
                for cand in [clean, popDir + "/" + clean] {
                    if let fd = lookup(files, prefix: prefix, cand), let t = String(data: fd, encoding: .utf8) { return t }
                }
                return nil
            }
            for tag in ["script", "link"] {
                while let r = html.range(of: "<\(tag)[^>]*?(?:src|href)=\"([^\"]+)\"[^>]*>(?:</\(tag)>)?",
                                         options: .regularExpression) {
                    let m = String(html[r])
                    let ref = m.components(separatedBy: "\"").dropFirst().first ?? ""
                    let code = resolve(ref) ?? ""
                    html.replaceSubrange(r, with: tag == "script"
                        ? "<script>\(code.replacingOccurrences(of: "</script>", with: "<\\/script>"))</script>"
                        : "<style>\(code)</style>")
                }
            }
            ext.popupHTML = html
        }
        // declarativeNetRequest 静态规则集（uBlock Origin Lite / AdGuard MV3 核心）
        // 翻译为 WKContentRuleList 真拦截；service worker 动态规则与 webRequest 同步拦截 iOS 无等价 API，做不到。
        let dnr = DNRTranslator.translate(files: files, prefix: prefix, manifest: m)
        ext.blockRulesJSON = dnr.json
        ext.blockRuleCount = dnr.count
        if dnr.count > 0 {
            ext.desc += "（已启用网络拦截规则 \(dnr.count) 条" + (dnr.skipped > 0 ? "，\(dnr.skipped) 条重定向/改头规则不支持已跳过" : "") + "）"
        } else if ext.contentJS.isEmpty && ext.popupHTML.isEmpty {
            ext.desc += "（此扩展主要依赖后台脚本，兼容层暂不支持其核心功能）"
        }
        return ext
    }
    // 运行时匹配守卫：注入全部扩展，JS 里按当前 location 判断 matches/exclude
    static func guardedJS(_ ext: BrowserExtension) -> String {
        func json(_ a: [String]) -> String {
            (try? JSONSerialization.data(withJSONObject: a)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        let name = ext.name.replacingOccurrences(of: "'", with: "\\'")
        return #"""
        (function(){
          function glob(p,v){ if(p==='<all_urls>') return true;
            var re='^'+p.replace(/[.+?^${}()|[\]\\]/g,'\\$&').replace(/\*/g,'.*')+'$';
            re=re.replace('://.*\\.','://(.*\\.)?');
            try{return new RegExp(re).test(v);}catch(e){return false;} }
          var url=location.href;
          var inc=\#(json(ext.matches)), exc=\#(json(ext.excludeMatches));
          if(exc.some(function(p){return glob(p,url)})) return;
          if(inc.length && !inc.some(function(p){return glob(p,url)})) return;
          window.__orangeExt=window.__orangeExt||{};
          try{ (function(){ \#(ext.contentJS) })();
            window.__orangeExt['\#(name)']=true;
          }catch(e){ window.__orangeExt['\#(name)']='error: '+e.message; console.error('[橘子扩展 \#(name)]',e); }
        })();
        """#
    }
    // 从任意输入提取扩展 ID：商店链接 /detail/名称/<32位>、带参数链接、纯 ID 都认。
    // Chrome 扩展 ID 是 32 位 a-p 字母。
    static func extractExtID(_ input: String) -> String? {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "[a-p]{32}", options: .regularExpression) { return String(t[r]) }
        if let r = t.lowercased().range(of: "[a-z]{32}", options: .regularExpression) { return String(t.lowercased()[r]) }
        return nil
    }
    // 商店详情页注入一键安装按钮，点击把 ID 发回原生层安装
    static let storePageJS = """
    (function(){
      function extID(){ var m=location.pathname.match(/([a-p]{32})/); return m?m[1]:null; }
      function addBtn(){
        var id=extID(); var old=document.getElementById('orange-install-btn');
        if(!id){ if(old)old.remove(); return; }
        if(old){ old.dataset.id=id; return; }
        var b=document.createElement('button'); b.id='orange-install-btn'; b.dataset.id=id;
        b.textContent='🍊 安装到橘子浏览器';
        b.style.cssText='position:fixed;left:50%;transform:translateX(-50%);bottom:96px;z-index:99999;background:#f56b14;color:#fff;border:none;border-radius:999px;padding:13px 24px;font-size:16px;font-weight:600;box-shadow:0 6px 20px rgba(0,0,0,.3)';
        b.onclick=function(){ b.textContent='安装中…';
          window.webkit.messageHandlers.gm.postMessage({type:'installExt',id:b.dataset.id}); };
        document.body.appendChild(b);
      }
      addBtn(); setInterval(addBtn,1500);
    })();
    """
    static func chromeShim(extID: String) -> String {
        """
        (function(){
          var store={};
          window.chrome=window.chrome||{};
          chrome.storage={local:{
            get:function(k,cb){var r={};if(k==null){r=Object.assign({},store);}else if(typeof k==='object'&&!Array.isArray(k)){Object.keys(k).forEach(function(x){r[x]=store[x]!==undefined?store[x]:k[x]});}else{(Array.isArray(k)?k:[k]).forEach(function(x){if(store[x]!==undefined)r[x]=store[x]});}cb&&cb(r);return Promise.resolve(r);},
            set:function(o,cb){Object.assign(store,o);cb&&cb();return Promise.resolve();},
            remove:function(k,cb){delete store[k];cb&&cb();return Promise.resolve();}
          },sync:null};
          chrome.storage.sync=chrome.storage.local;
          chrome.runtime={id:'\(extID)',lastError:null,getURL:function(p){return p;},
            sendMessage:function(m,cb){cb&&cb();return Promise.resolve();},
            onMessage:{addListener:function(){}},getManifest:function(){return{};}};
          chrome.tabs={query:function(q,cb){var r=[{id:1,url:location.href,title:document.title,active:true}];cb&&cb(r);return Promise.resolve(r);},
            sendMessage:function(id,m,cb){cb&&cb();return Promise.resolve();}};
          chrome.i18n={getMessage:function(k){return k;}};
          chrome.storage.onChanged={addListener:function(){}};
          chrome.tabs.create=function(o){location.href=o.url;};
          chrome.action={onClicked:{addListener:function(){}},setBadgeText:function(){},setIcon:function(){}};
          chrome.browserAction=chrome.action;
          // MV3 去广告扩展常用 API 兼容桩：静态 DNR 规则已由原生层翻译拦截，
          // 动态规则/service worker/webRequest 同步拦截在 iOS 无等价能力，仅保证不崩。
          chrome.declarativeNetRequest={
            updateDynamicRules:function(o,cb){cb&&cb();return Promise.resolve();},
            getDynamicRules:function(cb){cb&&cb([]);return Promise.resolve([]);},
            updateSessionRules:function(o,cb){cb&&cb();return Promise.resolve();},
            getSessionRules:function(cb){cb&&cb([]);return Promise.resolve([]);},
            updateEnabledRulesets:function(o,cb){cb&&cb();return Promise.resolve();},
            getEnabledRulesets:function(cb){cb&&cb([]);return Promise.resolve([]);},
            getAvailableStaticRuleCount:function(cb){cb&&cb(0);return Promise.resolve(0);},
            onRuleMatchedDebug:{addListener:function(){}},
            MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES:5000};
          chrome.scripting={registerContentScripts:function(o,cb){cb&&cb();return Promise.resolve();},
            unregisterContentScripts:function(o,cb){cb&&cb();return Promise.resolve();},
            getRegisteredContentScripts:function(o,cb){cb&&cb([]);return Promise.resolve([]);},
            executeScript:function(o,cb){cb&&cb([]);return Promise.resolve([]);},
            insertCSS:function(o,cb){cb&&cb();return Promise.resolve();},
            removeCSS:function(o,cb){cb&&cb();return Promise.resolve();}};
          chrome.webRequest={onBeforeRequest:{addListener:function(){}},onHeadersReceived:{addListener:function(){}},
            onBeforeSendHeaders:{addListener:function(){}},onCompleted:{addListener:function(){}}};
          chrome.webNavigation={onCommitted:{addListener:function(){}},onCompleted:{addListener:function(){}}};
          chrome.cookies={getAll:function(o,cb){cb&&cb([]);return Promise.resolve([]);},
            remove:function(o,cb){cb&&cb();return Promise.resolve();}};
          chrome.alarms={create:function(){},onAlarm:{addListener:function(){}}};
          chrome.contextMenus={create:function(){},onClicked:{addListener:function(){}}};
          chrome.permissions={contains:function(o,cb){cb&&cb(true);return Promise.resolve(true);},
            request:function(o,cb){cb&&cb(true);return Promise.resolve(true);},
            getAll:function(cb){var r={permissions:[],origins:['<all_urls>']};cb&&cb(r);return Promise.resolve(r);}};
        })();
        """
    }
}


// MARK: - declarativeNetRequest -> WKContentRuleList 翻译
// uBlock Origin Lite / AdGuard 等 MV3 去广告扩展的核心是 manifest 里
// declarative_net_request.rule_resources 指向的静态规则 JSON。
// WebKit 的 WKContentRuleList 是等价的原生拦截引擎，这里逐条翻译。
// 做不到的：service worker 运行时动态规则、webRequest 同步拦截、
// redirect/modifyHeaders 动作（WK 无等价动作，跳过并计数）。
enum DNRTranslator {
    static func translate(files: [String: Data], prefix: String, manifest m: [String: Any])
        -> (json: String, count: Int, skipped: Int) {
        guard let dnr = m["declarative_net_request"] as? [String: Any],
              let resources = dnr["rule_resources"] as? [[String: Any]] else { return ("", 0, 0) }
        var raw: [[String: Any]] = []
        for r in resources {
            if let en = r["enabled"] as? Bool, !en { continue }
            guard let path = r["path"] as? String,
                  let d = ExtensionInstaller.lookup(files, prefix: prefix, path),
                  let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { continue }
            raw += arr
        }
        // DNR 优先级高者胜；WK 按顺序执行、ignore-previous-rules 取消前面的，
        // 所以按 priority 升序排，让高优先级 allow 排在 block 后面生效。
        var out: [[String: Any]] = []
        var skipped = 0
        // 超上限时先保 allow（白名单丢了会误杀）再填 block，最后按优先级排序输出
        if raw.count > 40000 {
            let allows = raw.filter { ["allow", "allowAllRequests"].contains(($0["action"] as? [String: Any])?["type"] as? String ?? "") }
            let blocks = raw.filter { !(($0["action"] as? [String: Any])?["type"] as? String ?? "").hasPrefix("allow") }
            skipped += raw.count - 40000
            raw = Array((allows + blocks).prefix(40000))
        }
        raw.sort { (($0["priority"] as? Int) ?? 1) < (($1["priority"] as? Int) ?? 1) }
        for rule in raw {
            if out.count >= 40000 { skipped += 1; continue }
            guard let action = rule["action"] as? [String: Any],
                  let type = action["type"] as? String,
                  let cond = rule["condition"] as? [String: Any] else { skipped += 1; continue }
            let wkAction: String
            switch type {
            case "block": wkAction = "block"
            case "allow", "allowAllRequests": wkAction = "ignore-previous-rules"
            default: skipped += 1; continue // redirect / modifyHeaders / upgradeScheme
            }
            let filters = urlFilters(cond)
            guard !filters.isEmpty else { skipped += 1; continue }
            for filter in filters {
            var trigger: [String: Any] = ["url-filter": filter, "url-filter-is-case-sensitive": false]
            if let types = cond["resourceTypes"] as? [String] {
                let mapped = Array(Set(types.compactMap(mapResourceType)))
                if !mapped.isEmpty { trigger["resource-type"] = mapped }
            }
            if let dt = cond["domainType"] as? String {
                trigger["load-type"] = [dt == "thirdParty" ? "third-party" : "first-party"]
            }
            if let inc = cond["initiatorDomains"] as? [String], !inc.isEmpty {
                trigger["if-domain"] = inc.map { "*" + $0 }
            }
            if let exc = cond["excludedInitiatorDomains"] as? [String], !exc.isEmpty {
                trigger["unless-domain"] = exc.map { "*" + $0 }
            }
            out.append(["trigger": trigger, "action": ["type": wkAction]])
            }
        }
        guard !out.isEmpty,
              let d = try? JSONSerialization.data(withJSONObject: out),
              let json = String(data: d, encoding: .utf8) else { return ("", 0, skipped) }
        return (json, out.count, skipped)
    }
    static func mapResourceType(_ t: String) -> String? {
        switch t {
        case "main_frame", "sub_frame": return "document"
        case "stylesheet": return "style-sheet"
        case "script": return "script"
        case "image": return "image"
        case "font": return "font"
        case "media": return "media"
        case "xmlhttprequest", "websocket", "other", "object", "csp_report": return "raw"
        case "ping": return "ping"
        case "popup": return "popup"
        case "svg": return "svg-document"
        default: return nil
        }
    }
    // DNR urlFilter 语法 -> 正则：||域名^ / |开头 / 结尾| / * 通配 / ^ 分隔符
    // requestDomains 可能上千个域名拼一条巨型正则，WK 编译会整条丢弃；按 100 个分片
    static func urlFilters(_ cond: [String: Any]) -> [String] {
        if let domains = cond["requestDomains"] as? [String], !domains.isEmpty,
           cond["regexFilter"] == nil, cond["urlFilter"] == nil {
            return stride(from: 0, to: domains.count, by: 100).map { i in
                let alts = domains[i..<min(i + 100, domains.count)].map { escapeRegex($0) }.joined(separator: "|")
                return "^https?://([^/]*\\.)?(" + alts + ")([:/?#]|$)"
            }
        }
        if let f = urlFilter(cond) { return [f] }
        return []
    }
    static func urlFilter(_ cond: [String: Any]) -> String? {
        if let re = cond["regexFilter"] as? String, !re.isEmpty {
            // WKContentRuleList 只支持简单正则，含反向引用/环视的丢弃
            if re.contains("(?") || re.contains("\\1") { return nil }
            return re
        }
        if let domains = cond["requestDomains"] as? [String], !domains.isEmpty {
            let alts = domains.map { escapeRegex($0) }.joined(separator: "|")
            return "^https?://([^/]*\\.)?(" + alts + ")([:/?#]|$)"
        }
        guard var f = cond["urlFilter"] as? String, !f.isEmpty else { return nil }
        var prefix = ""
        var suffix = ""
        if f.hasPrefix("||") { prefix = "^https?://([^/]*\\.)?"; f = String(f.dropFirst(2)) }
        else if f.hasPrefix("|") { prefix = "^"; f = String(f.dropFirst()) }
        if f.hasSuffix("|") { suffix = "$"; f = String(f.dropLast()) }
        var body = ""
        for ch in f {
            switch ch {
            case "*": body += ".*"
            case "^": body += "([^a-zA-Z0-9_.%-]|$)"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "|", "$", "\\":
                body += "\\" + String(ch)
            default: body += String(ch)
            }
        }
        return prefix + body + suffix
    }
    static func escapeRegex(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ".+?^$()[]{}|\\*".contains(ch) { out += "\\" + String(ch) } else { out += String(ch) }
        }
        return out
    }
}

struct MarketItem: Identifiable {
    var id: String; var name: String; var desc: String; var category: String; var icon: String
    var make: () -> BrowserExtension
}
enum MarketCatalog {
    static let items: [MarketItem] = [
        MarketItem(id: "dark", name: "夜间模式", desc: "给所有网页加上深色滤镜，护眼阅读", category: "外观", icon: "moon.fill") {
            BrowserExtension(extID: "dark", name: "夜间模式", desc: "网页深色模式", category: "外观", icon: "moon.fill",
                contentJS: "var s=document.createElement('style');s.textContent='html{filter:invert(0.92) hue-rotate(180deg);background:#111}img,video{filter:invert(1) hue-rotate(180deg)}';document.head.appendChild(s);")
        },
        MarketItem(id: "adhide", name: "广告净化", desc: "隐藏广告元素；真拦截请从 Chrome 应用店装 uBlock Origin Lite / AdGuard，兼容层会翻译其规则真拦", category: "工具", icon: "shield.fill") {
            BrowserExtension(extID: "adhide", name: "广告净化", desc: "隐藏广告元素", category: "工具", icon: "shield.fill",
                contentJS: "var s=document.createElement('style');s.textContent='[class*=ad-],[id*=ad-],[class*=banner-ad],ins.adsbygoogle{display:none!important}';document.head.appendChild(s);")
        },
        MarketItem(id: "reader", name: "阅读增强", desc: "放大正文字体、加宽行距", category: "阅读", icon: "text.book.closed.fill") {
            BrowserExtension(extID: "reader", name: "阅读增强", desc: "字体行距优化", category: "阅读", icon: "text.book.closed.fill",
                contentJS: "var s=document.createElement('style');s.textContent='body{font-size:18px!important;line-height:1.75!important}';document.head.appendChild(s);")
        },
        MarketItem(id: "copy", name: "解除复制限制", desc: "恢复网页文字选择与右键", category: "工具", icon: "doc.on.doc.fill") {
            BrowserExtension(extID: "copy", name: "解除复制限制", desc: "可选中复制", category: "工具", icon: "doc.on.doc.fill",
                contentJS: "var s=document.createElement('style');s.textContent='*{user-select:text!important;-webkit-user-select:text!important}';document.head.appendChild(s);document.addEventListener('contextmenu',function(e){e.stopPropagation()},true);")
        },
        MarketItem(id: "selftest", name: "扩展自检", desc: "装好后任意网页左下角出现绿色徽章，证明扩展真生效", category: "工具", icon: "checkmark.seal.fill") {
            BrowserExtension(extID: "selftest", name: "扩展自检", desc: "生效徽章", category: "工具", icon: "checkmark.seal.fill",
                contentJS: "var b=document.createElement('div');b.id='orange-ext-badge';b.textContent='🍊 扩展已生效';b.style.cssText='position:fixed;left:12px;bottom:90px;background:#16a34a;color:#fff;padding:6px 12px;border-radius:999px;font-size:13px;z-index:99999;box-shadow:0 4px 12px rgba(0,0,0,.25)';(document.body||document.documentElement).appendChild(b);")
        },
        MarketItem(id: "top", name: "回到顶部", desc: "页面右下角加回到顶部按钮", category: "工具", icon: "arrow.up.circle.fill") {
            BrowserExtension(extID: "top", name: "回到顶部", desc: "一键回顶", category: "工具", icon: "arrow.up.circle.fill",
                contentJS: "var b=document.createElement('button');b.textContent='↑';b.style.cssText='position:fixed;right:16px;bottom:90px;width:44px;height:44px;border-radius:50%;border:none;background:#f56b14;color:#fff;font-size:20px;z-index:99999;box-shadow:0 4px 12px rgba(0,0,0,.25)';b.onclick=function(){window.scrollTo({top:0,behavior:'smooth'})};document.body.appendChild(b);")
        },
    ]
}

struct ExtensionsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var query = ""
    @State var category = "全部"
    @State var message = ""
    @State var showImport = false
    @State var pasteID = ""
    @State var popupExt: BrowserExtension?
let cats = ["全部", "工具", "外观", "阅读"]
    func extStatus(_ ext: BrowserExtension) -> String {
        if !ext.enabled { return "已关闭 · v\(ext.version)" }
        if store.nativeExtKeys.contains(ext.packageDir) && !ext.packageDir.isEmpty {
            if let err = store.nativeLoadErrors[ext.packageDir], !err.isEmpty {
                return "系统框架已加载但运行报错：\(err)"
            }
            return "系统框架真跑 · v\(ext.version)"
        }
        if let err = store.nativeLoadErrors[ext.packageDir], !err.isEmpty {
            return "系统框架加载失败（\(err)），已回落兼容层"
                + (ext.blockRuleCount > 0 ? " · 拦截规则 \(ext.blockRuleCount) 条" : "")
        }
        let key = ext.extID.isEmpty ? ext.id.uuidString : ext.extID
        if ext.blockRuleCount > 0 {
            return store.compiledRuleKeys.contains(key)
                ? "兼容层拦截规则 \(ext.blockRuleCount) 条 · 已挂载"
                : "兼容层拦截规则 \(ext.blockRuleCount) 条 · 编译挂载中…"
        }
        if ExtensionInstaller.packageURL(ext.packageDir) == nil && ext.extID.count == 32 {
            return "旧扩展待自动迁移重装…"
        }
        return ext.desc.isEmpty ? "v\(ext.version)" : ext.desc
    }
    var body: some View {
        NavigationView {
            List {
                Section("Chrome 网上应用店") {
                    Button {
                        store.navigate("https://chromewebstore.google.com")
                        dismiss()
                    } label: { Label("打开 Chrome 网上应用店", systemImage: "storefront.fill") }
                    Text("不用找 ID：打开商店点进扩展详情页，页面下方会出现「🍊 安装到橘子浏览器」按钮，点它就行。")
                        .font(.caption).foregroundColor(.secondary)
                    Text("或者把商店链接粘到下面，会自动识别：")
                        .font(.caption).foregroundColor(.secondary)
                    HStack {
                        TextField("粘贴商店链接或扩展 ID", text: $pasteID)
                            .autocapitalization(.none).disableAutocorrection(true).font(.caption)
                        Button("粘贴") { pasteID = UIPasteboard.general.string ?? "" }
                            .font(.caption)
                        Button("安装") { Task { await installFromStore(pasteID) } }
                            .disabled(ExtensionInstaller.extractExtID(pasteID) == nil)
                    }
                    if let id = ExtensionInstaller.extractExtID(pasteID) {
                        Label("已识别扩展 ID：\(id)", systemImage: "checkmark.circle.fill")
                            .font(.caption2).foregroundColor(.green)
                    } else if !pasteID.isEmpty {
                        Text("还没识别到 ID，链接长这样：chromewebstore.google.com/detail/名称/32位字母")
                            .font(.caption2).foregroundColor(.orange)
                    }
                    Text("示例（uBlock Origin Lite）：https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh")
                        .font(.caption2).foregroundColor(.secondary)
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundColor(Theme.accent)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
if !store.extInstallMessage.isEmpty {
                        Text(store.extInstallMessage).font(.caption).foregroundColor(Theme.accent)
                    }
                    if !store.extMigrationMessage.isEmpty {
                        Text(store.extMigrationMessage).font(.caption).foregroundColor(Theme.accent)
                    }
                }
                Section("精选扩展") {
                    Picker("分类", selection: $category) {
                        ForEach(cats, id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.segmented)
                    ForEach(MarketCatalog.items.filter {
                        (category == "全部" || $0.category == category) &&
                        (query.isEmpty || $0.name.contains(query) || $0.desc.contains(query))
                    }) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.icon).font(.title2).foregroundColor(Theme.accent)
                                .frame(width: 44, height: 44)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.subheadline.bold())
                                Text(item.desc).font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if store.data.extensions.contains(where: { $0.extID == item.id }) {
                                Text("已安装").font(.caption).foregroundColor(.secondary)
                            } else {
                                Button("安装") {
                                    store.data.extensions.append(item.make()); store.refreshInjections()
                                    message = "已安装：\(item.name)，已自动刷新当前页"
                                }.buttonStyle(.borderedProminent).tint(Theme.accent)
                            }
                        }
                    }
                }
                Section("已安装（\(store.data.extensions.count)）") {
                    ForEach(store.data.extensions) { ext in
                        HStack(spacing: 10) {
                            Image(systemName: ext.icon).foregroundColor(Theme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ext.name).lineLimit(1)
Text(extStatus(ext)).font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                            Spacer()
if !ext.popupHTML.isEmpty || ExtensionInstaller.packageURL(ext.packageDir) != nil {
                                Button("打开") {
                                    // 系统框架真跑的走 performAction 真弹窗；没真跑才用兼容层弹窗
                                    if !store.performNativeExtensionAction(ext) { popupExt = ext }
                                }.font(.caption)
                            }
                            Toggle("", isOn: Binding(
                                get: { store.data.extensions.first(where: { $0.id == ext.id })?.enabled ?? false },
                                set: { v in
                                    if let i = store.data.extensions.firstIndex(where: { $0.id == ext.id }) {
                                        store.data.extensions[i].enabled = v
                                        store.refreshInjections()
                                    }
                                })).labelsHidden()
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { store.data.extensions[safe: $0]?.id })
                        store.deleteExtensions(ids: ids)
                    }
                    Button("导入扩展包（zip / crx）") { showImport = true }
                    Button("运行扩展自检（当前页）") {
                        Task { @MainActor in
                            let r = try? await store.webView?.evaluateJavaScript(
                                "JSON.stringify(window.__orangeExt||{})") as? String
                            message = (r == nil || r == "{}")
                                ? "自检：当前页暂无扩展运行（先打开任意网页，装「扩展自检」看徽章）"
                                : "自检结果：\(r!)"
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索扩展")
            .navigationTitle("扩展")
            .animation(.orangeSpring, value: category)
            .animation(.orangeSpring, value: message)
            .animation(.orangeSpring, value: store.data.extensions.map(\.id))
            .animation(.orangeSpring, value: store.extInstallMessage)
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.zip, .data]) { result in
                guard case .success(let url) = result, url.startAccessingSecurityScopedResource(),
                      let data = try? Data(contentsOf: url) else { return }
                url.stopAccessingSecurityScopedResource()
                install(data: data, extID: "")
            }
            .sheet(item: $popupExt) { ext in
                ExtensionPopup(ext: ext).softAppear().presentationDragIndicator(.visible)
            }
        }
    }
    func install(data: Data, extID: String) {
        message = "解析中…"
        Task { @MainActor in
            var ext = await Task.detached(priority: .userInitiated) {
                ExtensionInstaller.parsePackage(data, extID: extID)
            }.value
            guard ext != nil else { message = "解析失败：包里没有 manifest.json"; return }
            let key = extID.isEmpty ? ext!.id.uuidString : extID
            ext!.packageDir = await Task.detached(priority: .userInitiated) {
                ExtensionInstaller.extractPackage(data, key: key)
            }.value
            store.data.extensions.removeAll { $0.name == ext!.name }
            store.data.extensions.append(ext!); store.refreshInjections()
            message = "已安装：\(ext!.name)，已自动刷新当前页"
        }
    }
    func installFromStore(_ input: String) async {
        guard let id = ExtensionInstaller.extractExtID(input) else {
            message = "没认出扩展 ID，把商店详情页链接整段粘过来"; return
        }
        message = "下载中…"
        await store.installExtensionFromStore(id: id)
        message = store.extInstallMessage
    }
}

struct ExtensionPopup: View {
    var ext: BrowserExtension
    @State var reloadToken = 0
    @State var blank = false
    var body: some View {
        NavigationView {
            ZStack {
                PopupWebView(ext: ext, reloadToken: reloadToken, blank: $blank)
                if blank {
                    VStack(spacing: 12) {
                        Image(systemName: "puzzlepiece.extension").font(.largeTitle).foregroundColor(.orange)
                        Text("扩展弹窗没渲染出来").font(.headline)
                        Text("可能是弹窗依赖后台脚本通信。拦截规则不受影响，仍在后台生效；可点重载再试，或删掉后从商店重装一次。")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button("重新加载") { blank = false; reloadToken += 1 }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                    }.padding(24)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
            .animation(.orangeSpring, value: blank)
            .navigationTitle(ext.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("重载") { blank = false; reloadToken += 1 } }
        }
    }
}
// 弹窗优先从落盘包按文件加载（相对 js/css/图片/字体全能找到，旧版内联 HTML 且 baseURL=nil，
// AdGuard 这类多文件弹窗打开就是空白）；无落盘包才用内联 HTML 兜底。
struct PopupWebView: UIViewRepresentable {
    var ext: BrowserExtension
    var reloadToken: Int
    @Binding var blank: Bool
    func makeCoordinator() -> Coord { Coord(blank: $blank) }
    final class Coord: NSObject, WKNavigationDelegate {
        @Binding var blank: Bool
        var lastToken = 0
        init(blank: Binding<Bool>) { _blank = blank }
        func webView(_ wv: WKWebView, didFinish navigation: WKNavigation!) {
            // 给弹窗 JS 一点渲染时间，再检测是否空白
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak wv] in
                wv?.evaluateJavaScript(
                    "(document.body?document.body.innerText.trim().length:0)+':'+(document.body?document.body.querySelectorAll('*').length:0)"
                ) { r, _ in
                    let parts = (r as? String ?? "0:0").split(separator: ":").compactMap { Int($0) }
                    if parts.count == 2, parts[0] == 0, parts[1] < 3 { self.blank = true }
                }
            }
        }
        func webView(_ wv: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { blank = true }
        func webView(_ wv: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { blank = true }
    }
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(
            source: ExtensionInstaller.chromeShim(extID: ext.extID),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.isOpaque = false
        load(wv)
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) {
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            load(wv)
        }
    }
    func load(_ wv: WKWebView) {
        if let dir = ExtensionInstaller.packageURL(ext.packageDir),
           let pop = ExtensionInstaller.popupPath(in: dir) {
            wv.loadFileURL(dir.appendingPathComponent(pop), allowingReadAccessTo: dir)
        } else if !ext.popupHTML.isEmpty {
            wv.loadHTMLString(ext.popupHTML, baseURL: nil)
        } else {
            DispatchQueue.main.async { blank = true }
        }
    }
}

// 带进度的下载器：大包（AdGuard 等）显示百分比，不再无限「安装中」
final class ExtDownloader: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Double) -> Void)?
    private var cont: CheckedContinuation<(Data, Int), Error>?
    func download(_ req: URLRequest) async throws -> (Data, Int) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 600
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in
            cont = c
            session.downloadTask(with: req).resume()
        }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask,
                    didWriteData n: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if e > 0 { onProgress?(Double(w) / Double(e)) }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        let status = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        if let d = try? Data(contentsOf: loc) { cont?.resume(returning: (d, status)) }
        else { cont?.resume(throwing: URLError(.cannotDecodeContentData)) }
        cont = nil
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        if let e { cont?.resume(throwing: e); cont = nil }
    }
}

extension Store {
    // 按 ID 从 Chrome 应用店下载并安装：超时、进度、失败重试、错误明示。
    @MainActor func installExtensionFromStore(id: String) async {
        guard !extInstalling else { return }
        extInstalling = true
        defer { extInstalling = false }
        // 端点顺序：已知去广告扩展先走 Edge 商店端点（实测可下载真 crx3，微软域名国内可达），
        // 再走 Chrome 官方端点，最后同 ID 试 Edge。Chrome ID 与 Edge ID 不同，需映射。
        let edgeMap = [
            "cfhdojbkjhnklbpkdaibdccddilifddb": "gmgoamodcdcjnbaobigkjelfplakmdhh", // Adblock Plus
            "bgnkhhnnamicmpeenaelnjfhikgbkllg": "pdffkfellgipmhklpdmokmckkkfcopbh", // AdGuard
            "ddkjiahejlhfcafbddmgiahcphecmpfh": "cimighlppcgcoapaliogpjjdehbnofhn", // uBlock Origin Lite
        ]
        func edgeURL(_ eid: String) -> String {
            "https://edge.microsoft.com/extensionwebstorebase/v1/crx?response=redirect&prod=chromiumcrx&prodchannel=&prodversion=131.0&acceptformat=crx3&x=id%3D\(eid)%26installsource%3Dondemand%26uc"
        }
        var endpoints: [String] = []
        if let eid = edgeMap[id] { endpoints.append(edgeURL(eid)) }
        if edgeMap.values.contains(id) { endpoints.append(edgeURL(id)) }
        endpoints.append("https://clients2.google.com/service/update2/crx?response=redirect&prodversion=131.0&acceptformat=crx2,crx3&x=id%3D\(id)%26installsource%3Dondemand%26uc")
        endpoints.append("https://clients2.google.com/service/update2/crx?response=redirect&prodversion=120.0&acceptformat=crx3&x=id%3D\(id)%26installsource%3Dondemand%26uc")
        endpoints.append(edgeURL(id))
        endpoints = endpoints.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var crxData: Data?
        var lastErr = ""
        for (attempt, urlStr) in endpoints.enumerated() {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
            extInstallMessage = attempt == 0 ? "下载扩展中…" : "换端点重试下载中…"
            let dl = ExtDownloader()
            dl.onProgress = { [weak self] p in
                Task { @MainActor in self?.extInstallMessage = "下载扩展中 \(Int(p * 100))%" }
            }
            do {
                let (d, status) = try await dl.download(req)
                let isCrx = d.count > 4 && d[0] == 0x43 && d[1] == 0x72 && d[2] == 0x32 && d[3] == 0x34
                let isZip = d.count > 4 && d[0] == 0x50 && d[1] == 0x4B
                if status == 200, d.count > 1000, isCrx || isZip { crxData = d; break }
                lastErr = status == 204 || d.count <= 1000 ? "商店没返回安装包（可能地区/网络限制）" : "商店返回异常（HTTP \(status)）"
            } catch let e as URLError where e.code == .timedOut {
                lastErr = "下载超时"
            } catch {
                lastErr = "下载失败：\(error.localizedDescription)"
            }
        }
        guard let crxData else {
            extInstallMessage = "\(lastErr)，点按钮重试"; return
        }
        extInstallMessage = "解析扩展包并翻译拦截规则…"
        var ext = await Task.detached(priority: .userInitiated) {
            ExtensionInstaller.parsePackage(crxData, extID: id)
        }.value
        guard ext != nil else { extInstallMessage = "解析失败：包里没有 manifest.json，点按钮重试"; return }
        extInstallMessage = "解包扩展文件…"
        ext!.packageDir = await Task.detached(priority: .userInitiated) {
            ExtensionInstaller.extractPackage(crxData, key: id)
        }.value
        self.data.extensions.removeAll { $0.name == ext!.name || (!$0.extID.isEmpty && $0.extID == id) }
        self.data.extensions.append(ext!)
        saveNow()
        refreshInjections()
        // 等系统框架加载结果（最多约 3 秒），再报真跑还是兼容层
        for _ in 0..<30 where !ext!.packageDir.isEmpty && !nativeExtKeys.contains(ext!.packageDir) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let native = nativeExtKeys.contains(ext!.packageDir)
        extInstallMessage = "已安装：\(ext!.name)" + (native ? "（系统扩展框架真跑）"
            : (ext!.blockRuleCount > 0 ? "，拦截规则 \(ext!.blockRuleCount) 条" : ""))
    }
}
