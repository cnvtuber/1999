import SwiftUI
import UniformTypeIdentifiers

struct TabsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            List {
                ForEach(Array(store.data.tabs.enumerated()), id: \.element.id) { i, tab in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(tab.title.isEmpty ? tab.url : tab.title).lineLimit(1)
                            Text(tab.url).font(.caption).foregroundColor(.gray).lineLimit(1)
                        }
                        Spacer()
                        if i == store.data.activeTab { Image(systemName: "checkmark.circle.fill").foregroundColor(.orange) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.switchTab(i); dismiss() }
                    .swipeActions { Button("关闭", role: .destructive) { store.closeTab(i) } }
                }
            }
            .navigationTitle("标签页")
            .toolbar { Button("新标签") { store.newTab(); dismiss() } }
        }
    }
}

struct BookmarksSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            List {
                ForEach(store.data.bookmarks) { b in
                    VStack(alignment: .leading) {
                        Text(b.title).lineLimit(1)
                        Text(b.url).font(.caption).foregroundColor(.gray).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.navigate(b.url); dismiss() }
                }
                .onDelete { store.data.bookmarks.remove(atOffsets: $0); store.save() }
            }
            .navigationTitle("收藏夹")
        }
    }
}

struct MenuSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            List {
                if !store.menuCommands.isEmpty {
                    Section("脚本菜单") {
                        ForEach(Array(store.menuCommands.enumerated()), id: \.offset) { _, cmd in
                            Text("\(cmd.script)：\(cmd.title)")
                        }
                    }
                }
                Section {
                    Button("刷新") { store.webView?.reload(); dismiss() }
                    Button("复制链接") { UIPasteboard.general.string = store.address }
                    Button("在 Safari 打开") {
                        if let u = store.activeURL { UIApplication.shared.open(u) }
                    }
                }
                if !store.consoleLog.isEmpty {
                    Section("脚本日志") {
                        ForEach(Array(store.consoleLog.suffix(50).enumerated()), id: \.offset) { _, l in
                            Text(l).font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("菜单")
        }
    }
}

struct ScriptsSheet: View {
    @EnvironmentObject var store: Store
    @State var editing: UserScript?
    @State var showImport = false
    @State var linkURL = ""
    @State var message = ""
    var body: some View {
        NavigationView {
            List {
                Section("已安装（\(store.data.scripts.count)）") {
                    ForEach($store.data.scripts) { $s in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(s.name).lineLimit(1)
                                Text(s.matches.first ?? "*://*/*").font(.caption).foregroundColor(.gray).lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: $s.enabled).labelsHidden()
                                .onChange(of: s.enabled) { _ in store.save(); reload() }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = s }
                    }
                    .onDelete { store.data.scripts.remove(atOffsets: $0); store.save(); reload() }
                }
                Section("添加脚本") {
                    Button("新建脚本") {
                        editing = UserScript(name: "新脚本", code: """
                        // ==UserScript==
                        // @name         新脚本
                        // @match        *://*/*
                        // @grant        none
                        // ==/UserScript==
                        (function(){ 'use strict'; GM_log('脚本已运行'); })();
                        """)
                    }
                    Button("粘贴安装") {
                        if let t = UIPasteboard.general.string, t.contains("UserScript") { install(t) }
                        else { message = "剪贴板里没有油猴脚本" }
                    }
                    Button("导入 .user.js 文件") { showImport = true }
                    HStack {
                        TextField("脚本链接（Greasy Fork 等）", text: $linkURL)
                            .autocapitalization(.none).disableAutocorrection(true)
                        Button("安装") { Task { await installFromLink() } }
                    }
                    if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
                }
            }
            .navigationTitle("油猴脚本")
            .sheet(item: $editing) { s in ScriptEditor(script: s).environmentObject(store) }
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.javaScript, .plainText]) { result in
                if case .success(let url) = result,
                   url.startAccessingSecurityScopedResource(),
                   let code = try? String(contentsOf: url, encoding: .utf8) {
                    install(code); url.stopAccessingSecurityScopedResource()
                }
            }
        }
    }
    func install(_ code: String) {
        let s = UserScript(name: UserScript.parseName(code), code: code)
        store.data.scripts.removeAll { $0.name == s.name }
        store.data.scripts.append(s); store.save(); reload()
        message = "已安装：\(s.name)"
    }
    func installFromLink() async {
        guard let url = URL(string: linkURL.trimmingCharacters(in: .whitespaces)) else { message = "链接不对"; return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let code = String(data: data, encoding: .utf8), code.contains("UserScript") { install(code) }
            else { message = "链接内容不是油猴脚本" }
        } catch { message = "下载失败：\(error.localizedDescription)" }
    }
    func reload() { if let u = store.activeURL { store.load(u) } }
}

struct ScriptEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var script: UserScript
    var body: some View {
        NavigationView {
            TextEditor(text: $script.code).font(.system(.caption, design: .monospaced))
                .navigationTitle(script.name)
                .toolbar {
                    Button("保存") {
                        script.name = UserScript.parseName(script.code)
                        if let i = store.data.scripts.firstIndex(where: { $0.id == script.id }) {
                            store.data.scripts[i] = script
                        } else { store.data.scripts.append(script) }
                        store.save()
                        if let u = store.activeURL { store.load(u) }
                        dismiss()
                    }
                }
        }
    }
}
