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
    var contentJS: String = ""
    var popupHTML: String = ""
    var category: String = "工具"
    var icon: String = "puzzlepiece.extension.fill"
}

enum ExtensionInstaller {
    // 解析 zip/crx（stored + deflate），返回文件名->数据
    static func unzip(_ data: Data) -> [String: Data] {
        var d = data
        // CRX3 头：Cr24 + version + headerLen
        if d.count > 12, d[0] == 0x43, d[1] == 0x72, d[2] == 0x32, d[3] == 0x34 {
            let headerLen = Int(d[8]) | Int(d[9]) << 8 | Int(d[10]) << 16 | Int(d[11]) << 24
            let off = 12 + headerLen
            if off < d.count { d = d.subdata(in: off..<d.count) }
        }
        var out: [String: Data] = [:]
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
            let comp = d.subdata(in: dataStart..<dataStart+compSize)
            if method == 0 { out[name] = comp }
            else if method == 8, let dec = inflate(comp) { out[name] = dec }
            i = dataStart + compSize
        }
        return out
    }
    static func inflate(_ raw: Data) -> Data? {
        // raw deflate -> 包一层 zlib 头尾后用 Compression 解
        var wrapped = Data([0x78, 0x9C]); wrapped.append(raw); wrapped.append(Data([0, 0, 0, 1]))
        let cap = max(raw.count * 8, 65536)
        var dst = Data(count: cap)
        let n = dst.withUnsafeMutableBytes { dp in
            wrapped.withUnsafeBytes { sp in
                compression_decode_buffer(dp.baseAddress!.assumingMemoryBound(to: UInt8.self), cap,
                                          sp.baseAddress!.assumingMemoryBound(to: UInt8.self), wrapped.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return dst.prefix(n)
    }
    static func parse(_ files: [String: Data], extID: String = "") -> BrowserExtension? {
        let manifestKey = files.keys.first { $0.hasSuffix("manifest.json") }
        guard let mk = manifestKey, let md = files[mk],
              let m = try? JSONSerialization.jsonObject(with: md) as? [String: Any] else { return nil }
        let prefix = String(mk.dropLast("manifest.json".count))
        var ext = BrowserExtension(name: (m["name"] as? String) ?? "扩展")
        ext.extID = extID
        ext.desc = (m["description"] as? String) ?? ""
        ext.version = (m["version"] as? String) ?? "1.0"
        var jsParts: [String] = []
        var matches: [String] = []
        if let scripts = m["content_scripts"] as? [[String: Any]] {
            for s in scripts {
                matches += (s["matches"] as? [String]) ?? []
                for f in (s["js"] as? [String]) ?? [] {
                    if let d = files[prefix + f] ?? files[f], let code = String(data: d, encoding: .utf8) {
                        jsParts.append(code)
                    }
                }
                for f in (s["css"] as? [String]) ?? [] {
                    if let d = files[prefix + f] ?? files[f], let css = String(data: d, encoding: .utf8) {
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
           let d = files[prefix + pop] ?? files[pop],
           let html = String(data: d, encoding: .utf8) { ext.popupHTML = html }
        if ext.contentJS.isEmpty && ext.popupHTML.isEmpty {
            ext.desc += "（此扩展主要依赖后台脚本，兼容层暂不支持其核心功能）"
        }
        return ext
    }
    static func chromeShim(extID: String) -> String {
        """
        (function(){
          var store={};
          window.chrome=window.chrome||{};
          chrome.storage={local:{
            get:function(k,cb){var r={};(Array.isArray(k)?k:[k]).forEach(function(x){if(store[x]!==undefined)r[x]=store[x]});cb&&cb(r);return Promise.resolve(r);},
            set:function(o,cb){Object.assign(store,o);cb&&cb();return Promise.resolve();},
            remove:function(k,cb){delete store[k];cb&&cb();return Promise.resolve();}
          },sync:null};
          chrome.storage.sync=chrome.storage.local;
          chrome.runtime={id:'\(extID)',getURL:function(p){return p;},
            sendMessage:function(m,cb){cb&&cb();return Promise.resolve();},
            onMessage:{addListener:function(){}},getManifest:function(){return{};}};
          chrome.tabs={query:function(q,cb){var r=[{id:1,url:location.href,title:document.title,active:true}];cb&&cb(r);return Promise.resolve(r);},
            sendMessage:function(id,m,cb){cb&&cb();return Promise.resolve();}};
          chrome.i18n={getMessage:function(k){return k;}};
        })();
        """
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
        MarketItem(id: "adhide", name: "广告净化", desc: "隐藏常见广告横幅与弹窗元素", category: "工具", icon: "shield.fill") {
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
    var body: some View {
        NavigationView {
            List {
                Section("Chrome 网上应用店") {
                    Button {
                        store.navigate("https://chromewebstore.google.com")
                        dismiss()
                    } label: { Label("打开 Chrome 网上应用店", systemImage: "storefront.fill") }
                    HStack {
                        TextField("粘贴扩展 ID 或商店链接", text: $pasteID)
                            .autocapitalization(.none).disableAutocorrection(true).font(.caption)
                        Button("安装") { Task { await installFromStore(pasteID) } }
                    }
                    Text("在商店详情页复制链接粘到上面即可安装。兼容层支持 content script 与 popup，依赖后台脚本的扩展核心功能可能不可用。")
                        .font(.caption2).foregroundColor(.secondary)
                    if !message.isEmpty { Text(message).font(.caption).foregroundColor(Theme.accent) }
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
                                    store.data.extensions.append(item.make()); store.save()
                                    message = "已安装：\(item.name)，刷新页面生效"
                                }.buttonStyle(.borderedProminent).tint(Theme.accent)
                            }
                        }
                    }
                }
                Section("已安装（\(store.data.extensions.count)）") {
                    ForEach($store.data.extensions) { $ext in
                        HStack(spacing: 10) {
                            Image(systemName: ext.icon).foregroundColor(Theme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ext.name).lineLimit(1)
                                Text(ext.desc.isEmpty ? "v\(ext.version)" : ext.desc)
                                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if !ext.popupHTML.isEmpty {
                                Button("打开") { popupExt = ext }.font(.caption)
                            }
                            Toggle("", isOn: $ext.enabled).labelsHidden()
                                .onChange(of: ext.enabled) { _ in store.save() }
                        }
                    }
                    .onDelete { store.data.extensions.remove(atOffsets: $0); store.save() }
                    Button("导入扩展包（zip / crx）") { showImport = true }
                }
            }
            .searchable(text: $query, prompt: "搜索扩展")
            .navigationTitle("扩展")
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.zip, .data]) { result in
                guard case .success(let url) = result, url.startAccessingSecurityScopedResource(),
                      let data = try? Data(contentsOf: url) else { return }
                url.stopAccessingSecurityScopedResource()
                install(data: data, extID: "")
            }
            .sheet(item: $popupExt) { ext in ExtensionPopup(ext: ext) }
        }
    }
    func install(data: Data, extID: String) {
        let files = ExtensionInstaller.unzip(data)
        guard let ext = ExtensionInstaller.parse(files, extID: extID) else {
            message = "解析失败：包里没有 manifest.json"; return
        }
        store.data.extensions.removeAll { $0.name == ext.name }
        store.data.extensions.append(ext); store.save()
        message = "已安装：\(ext.name)，刷新页面生效"
    }
    func installFromStore(_ input: String) async {
        let t = input.trimmingCharacters(in: .whitespaces)
        let id = t.components(separatedBy: "/").last(where: { $0.count == 32 }) ?? t
        guard id.count == 32 else { message = "没认出扩展 ID（32 位字母）"; return }
        message = "下载中…"
        let urlStr = "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=120.0&acceptformat=crx3&x=id%3D\(id)%26installsource%3Dondemand%26uc"
        guard let url = URL(string: urlStr),
              let (data, _) = try? await URLSession.shared.data(from: url), data.count > 1000 else {
            message = "下载失败，检查网络或 ID"; return
        }
        install(data: data, extID: id)
    }
}

struct ExtensionPopup: View {
    var ext: BrowserExtension
    var body: some View {
        NavigationView {
            PopupWebView(html: ext.popupHTML, extID: ext.extID)
                .navigationTitle(ext.name)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
struct PopupWebView: UIViewRepresentable {
    var html: String; var extID: String
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        let shim = "<script>\(ExtensionInstaller.chromeShim(extID: extID))</script>"
        wv.loadHTMLString(shim + html, baseURL: nil)
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) {}
}
