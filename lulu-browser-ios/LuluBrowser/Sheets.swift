import SwiftUI
import UniformTypeIdentifiers

struct TabsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var query = ""
    // Chrome 式分页：普通 / 无痕各自一页，打开时落在当前标签所属分页
    @State var showPrivate: Bool
    @Namespace var pagePill
    init(initialPrivate: Bool = false) { _showPrivate = State(initialValue: initialPrivate) }
    let cols = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    var normalCount: Int { store.data.tabs.filter { !$0.isPrivate }.count }
    var privateCount: Int { store.data.tabs.filter { $0.isPrivate }.count }
    var currentCount: Int { showPrivate ? privateCount : normalCount }
    var shown: [(Int, TabState)] {
        Array(store.data.tabs.enumerated()).filter { _, tab in
            tab.isPrivate == showPrivate &&
            (query.isEmpty || tab.title.localizedCaseInsensitiveContains(query) || tab.url.localizedCaseInsensitiveContains(query))
        }.map { ($0.offset, $0.element) }
    }
    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 顶部普通/无痕分页切换，计数分开显示
                HStack(spacing: 0) {
                    pageTab(isPrivate: false, icon: "square.on.square",
                            title: "普通", count: normalCount)
                    pageTab(isPrivate: true, icon: "eyeglasses",
                            title: "无痕", count: privateCount)
                }
                .padding(4)
                .background(Color(.secondarySystemBackground))
                .clipShape(Capsule())
                .padding(.horizontal, 16).padding(.top, 10)
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                        TextField(showPrivate ? "搜索无痕标签页" : "搜索标签页", text: $query)
                            .autocapitalization(.none)
                    }.padding(.horizontal, 12).frame(height: 38)
                        .background(Color(.secondarySystemBackground)).clipShape(Capsule())
                    if showPrivate {
                        Label("无痕", systemImage: "eyeglasses")
                            .font(.caption.bold()).foregroundColor(.white)
                            .padding(.horizontal, 10).frame(height: 38)
                            .background(Color.black).clipShape(Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }.padding(.horizontal, 16).padding(.vertical, 10)
                if shown.isEmpty {
                    emptyState.transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(shown, id: \.1.id) { i, tab in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 6) {
                                    FaviconView(urlString: tab.url.isEmpty ? nil : "https://\(URL(string: tab.url)?.host ?? "")/favicon.ico", size: 15)
                                    Text(tab.title.isEmpty ? (tab.url.isEmpty ? "新标签页" : (URL(string: tab.url)?.host ?? tab.url)) : tab.title)
                                        .font(.caption.bold()).lineLimit(1)
                                    Spacer()
                                    Button {
                                        // 关掉唯一标签：closeTab 已自动新建起始页，
                                        // 立即退出标签页界面直接进入，不停着等点选。
                                        // 还有其他类型标签时留在本分页（显示空状态）。
                                        let wasOnlyTab = store.data.tabs.count == 1
                                        store.closeTab(i)
                                        if wasOnlyTab { dismiss() }
                                    } label: {
                                        Image(systemName: "xmark").font(.caption2.bold()).foregroundColor(.secondary)
                                            .frame(width: 30, height: 30)
                                            .background(Color(.secondarySystemBackground)).clipShape(Circle())
                                            .contentShape(Circle())
                                    }.buttonStyle(SoftPressButtonStyle(scale: 0.82))
                                }.padding(9)
                                ZStack(alignment: .bottomLeading) {
                                    if let d = store.snapshots[tab.id.uuidString], let img = UIImage(data: d) {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        Color(.secondarySystemBackground)
                                        VStack(spacing: 6) {
                                            if tab.isPrivate {
                                                Image(systemName: "eyeglasses").font(.title)
                                                    .foregroundColor(.secondary)
                                            } else {
                                                Image("OrangeLogo").resizable().scaledToFit().frame(width: 44, height: 44)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                            }
                                            Text(tab.isPrivate ? "无痕标签" : "新标签页").font(.caption2).foregroundColor(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                    if tab.isPrivate {
                                        Label("无痕", systemImage: "eyeglasses")
                                            .font(.caption2.bold()).foregroundColor(.white)
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(Color.black.opacity(0.75)).clipShape(Capsule())
                                            .padding(7)
                                    }
                                }.frame(height: 150).clipped()
                                    .contentShape(Rectangle())
                                    .onTapGesture { store.switchTab(i); dismiss() }
                            }
                            .background(Theme.card)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
                            .overlay(RoundedRectangle(cornerRadius: 16)
                                .stroke(i == store.data.activeTab ? Theme.accent : Color.clear, lineWidth: 2.5))
                            .scaleEffect(i == store.data.activeTab ? 1 : 0.985)
                            .contentShape(Rectangle())
                            .transition(.scale(scale: 0.88).combined(with: .opacity))
                        }
                    }.padding(16)
                    .animation(.orangeSpring, value: shown.map(\.1.id))
                    .animation(.orangeSpring, value: store.data.activeTab)
                }
                .transition(.opacity.combined(with: .offset(y: 10)))
                }
                HStack {
                    Spacer()
                    // 新建按钮在对应分页建对应类型
                    Button { store.newTab(isPrivate: showPrivate); dismiss() } label: {
                        Image(systemName: "plus").font(.title3.bold()).foregroundColor(.white)
                            .frame(width: 48, height: 48)
                            .background(showPrivate ? Color.black : Theme.accent).clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(showPrivate ? 0.35 : 0), lineWidth: 1))
                            .shadow(color: (showPrivate ? Color.black : Theme.accent).opacity(0.35), radius: 6, y: 3)
                    }
                    .buttonStyle(SoftPressButtonStyle(scale: 0.88))
                    .accessibilityLabel(showPrivate ? "新建无痕标签" : "新建标签")
                    Spacer()
                    Button("完成") { dismiss() }.font(.subheadline.bold()).foregroundColor(Theme.accent)
                        .frame(width: 60, alignment: .trailing)
                }.padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial)
            }
            // 无痕分页整页深色标识，普通分页跟随外观设置
            .background(showPrivate ? Color(red: 0.07, green: 0.07, blue: 0.08) : Theme.warm)
            .navigationTitle(showPrivate ? "无痕标签页（\(privateCount)）" : "\(normalCount) 个标签页")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(showPrivate ? .dark : nil)
        .animation(.orangeSlide, value: showPrivate)
        .animation(.orangeSpring, value: currentCount)
        .onChange(of: showPrivate) { _ in query = "" }
        .onAppear { store.captureSnapshot() }
    }
    func pageTab(isPrivate: Bool, icon: String, title: String, count: Int) -> some View {
        let selected = showPrivate == isPrivate
        return Button { withAnimation(.orangeSlide) { showPrivate = isPrivate } } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).font(.subheadline.bold())
                Text("\(count)").font(.caption.bold())
                    .id(count).transition(.scale(scale: 0.6).combined(with: .opacity))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(selected ? Color.white.opacity(0.25) : Color(.tertiarySystemBackground))
                    .clipShape(Capsule())
            }
            .foregroundColor(selected ? .white : .primary)
            .frame(maxWidth: .infinity).frame(height: 38)
            .background {
                if selected {
                    Capsule().fill(isPrivate ? Color.black : Theme.accent)
                        .matchedGeometryEffect(id: "tabPagePill", in: pagePill)
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPressButtonStyle(scale: 0.96))
        .accessibilityLabel("\(title)标签页 \(count) 个")
    }
    var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: showPrivate ? "eyeglasses" : "square.on.square")
                .font(.system(size: 44)).foregroundColor(.secondary)
            Text(query.isEmpty
                 ? (showPrivate ? "没有无痕标签页" : "没有普通标签页")
                 : "没有找到匹配的标签页")
                .font(.headline)
            if showPrivate && query.isEmpty {
                Text("无痕标签不记录历史，关闭后清除网站数据")
                    .font(.caption).foregroundColor(.secondary)
            }
            if query.isEmpty {
                Button { store.newTab(isPrivate: showPrivate); dismiss() } label: {
                    Label(showPrivate ? "新建无痕标签" : "新建标签", systemImage: "plus")
                        .font(.subheadline.bold()).foregroundColor(.white)
                        .padding(.horizontal, 18).frame(height: 42)
                        .background(showPrivate ? Color.black : Theme.accent).clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(showPrivate ? 0.35 : 0), lineWidth: 1))
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .softAppear()
    }
}

struct BookmarksSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var showImport = false
    @State var exportDoc: BookmarkExportDoc?
    @State var message = ""
    @State var copiedBundleID = false
    @State var pasteHint = ""
    var body: some View {
        NavigationView {
            List {
                Section("谷歌同步") {
                    Toggle("同步收藏夹与脚本", isOn: $store.googleSync.enabled)
                    if store.googleSync.signedIn {
                        Text(store.googleSync.accountEmail.isEmpty ? "已登录谷歌" : store.googleSync.accountEmail)
                            .font(.caption).foregroundColor(.secondary)
                        Button(store.googleSync.busy ? "同步中…" : "立即同步") {
                            Task { await store.googleSync.syncNow(store: store) }
                        }.disabled(store.googleSync.busy || !store.googleSync.enabled)
                        Button("退出谷歌账号", role: .destructive) { store.googleSync.signOut() }
                    } else {
                        Button {
                            store.navigate("https://console.cloud.google.com/apis/credentials/oauthclient")
                            dismiss()
                        } label: {
                            Label("去 Google 免费获取 Client ID", systemImage: "arrow.up.right.square")
                                .font(.body.weight(.semibold))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("只要弄一次，免费的，三步就好：").font(.caption.weight(.semibold))
                            Text("① 点上面按钮打开 Google 页面，登录你的谷歌账号；没项目就点「创建项目」，名字随便起。")
                            Text("② 创建凭据 → OAuth 客户端 ID，应用类型选「iOS」，Bundle ID 填下面这个（点右边复制）：")
                            HStack {
                                Text("com.lulu.browser").font(.caption.monospaced())
                                Spacer()
                                Button(copiedBundleID ? "已复制 ✓" : "复制 Bundle ID") {
                                    UIPasteboard.general.string = "com.lulu.browser"
                                    copiedBundleID = true
                                }.font(.caption.weight(.semibold))
                            }
                            Text("③ 点「创建」，把页面给你的 Client ID（长得像 xxx.apps.googleusercontent.com）复制下来，回到这里点下面按钮，自动帮你填好。")
                        }
                        .font(.caption).foregroundColor(.secondary)
                        Button {
                            let raw = UIPasteboard.general.string ?? ""
                            if let r = raw.range(of: "[0-9]+-[a-z0-9]+\\.apps\\.googleusercontent\\.com",
                                                 options: .regularExpression) {
                                store.googleSync.clientID = String(raw[r])
                                pasteHint = "已自动识别并填好 Client ID ✓ 点下面登录就行"
                            } else if raw.contains("apps.googleusercontent.com") {
                                store.googleSync.clientID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                pasteHint = "已粘贴，检查一下没多空格就可以登录"
                            } else {
                                pasteHint = "剪贴板里没找到 Client ID，先去 Google 页面复制那串 xxx.apps.googleusercontent.com 再回来点"
                            }
                        } label: {
                            Label("粘贴我复制的 Client ID（自动识别）", systemImage: "doc.on.clipboard")
                        }
                        if !pasteHint.isEmpty {
                            Text(pasteHint).font(.caption).foregroundColor(.orange)
                                .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                        TextField("Google OAuth iOS Client ID", text: $store.googleSync.clientID)
                            .autocapitalization(.none).disableAutocorrection(true).font(.caption)
                        Button("登录谷歌并同步") { store.googleSync.signIn(store: store) }
                        Text("同步数据存在你自己 Google Drive 的隐藏 appDataFolder 里，只有你能看到。")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                    Text(store.googleSync.status).font(.caption).foregroundColor(.orange)
                }
                Section("Chrome 收藏导入导出（免登录）") {
                    Button("导入 Chrome 收藏 HTML / JSON") { showImport = true }
                    Button("导出收藏 HTML") {
                        exportDoc = BookmarkExportDoc(text: BookmarkIO.exportHTML(store.data.bookmarks))
                    }
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundColor(.orange)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
                Section("收藏夹（\(store.data.bookmarks.count)）") {
                    ForEach(store.data.bookmarks) { b in
                        VStack(alignment: .leading) {
                            Text(b.title).lineLimit(1)
                            Text((b.folder.map { $0 + " · " } ?? "") + b.url)
                                .font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.navigate(b.url); dismiss() }
                    }
                    .onDelete { store.data.bookmarks.remove(atOffsets: $0); store.save() }
                }
            }
            .navigationTitle("收藏夹")
            .animation(.orangeSpring, value: store.googleSync.signedIn)
            .animation(.orangeSpring, value: pasteHint)
            .animation(.orangeSpring, value: message)
            .animation(.orangeSpring, value: copiedBundleID)
            .animation(.orangeSpring, value: store.data.bookmarks.map(\.id))
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.html, .json, .plainText]) { result in
                guard case .success(let url) = result, url.startAccessingSecurityScopedResource(),
                      let data = try? Data(contentsOf: url) else { return }
                let imported = BookmarkIO.importAny(data)
                url.stopAccessingSecurityScopedResource()
                var added = 0
                for b in imported where !store.data.bookmarks.contains(where: { $0.url == b.url }) {
                    store.data.bookmarks.append(b); added += 1
                }
                store.save()
                message = "导入完成：新增 \(added) 条（共解析 \(imported.count) 条）"
            }
            .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                          document: exportDoc, contentType: .html,
                          defaultFilename: "lulu-bookmarks.html") { _ in }
        }
    }
}

struct BookmarkExportDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.html] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct MenuSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var open: (BrowserView.SheetKind) -> Void
    @State var showShare = false
    @State var copied = false
    let cols = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    LazyVGrid(columns: cols, spacing: 18) {
                        item("plus.square", "新标签") { store.newTab(); dismiss() }
                        item("eyeglasses", "无痕标签") { store.newTab(isPrivate: true); dismiss() }
                        item("clock.arrow.circlepath", "历史记录") { open(.history) }
                        item("star", "收藏夹") { open(.bookmarks) }
                        item("arrow.down.circle", "下载") { open(.downloads) }
                        item("bolt", "油猴脚本") { open(.scripts) }
                        item("film", "视频嗅探") { open(.videos) }
                        item("puzzlepiece.extension", "扩展") { open(.extensions) }
                        item("gearshape", "设置") { open(.settings) }
                    }
                    .softAppear(delay: 0.03)
                    List {
                        Section {
                            row(store.isBookmarked ? "star.fill" : "star",
                                store.isBookmarked ? "取消收藏" : "添加到收藏") { store.toggleBookmark() }
                            row("square.and.arrow.up", "分享") { showShare = true }
                            row("doc.on.doc", copied ? "已复制" : "复制链接") {
                                UIPasteboard.general.string = store.activeURL?.absoluteString ?? ""
                                copied = true
                            }
                            row("arrow.clockwise", "刷新") { store.webView?.reload(); dismiss() }
                        }
                        Section {
                            Toggle(isOn: $store.desktopMode) {
                                Label("桌面版网站", systemImage: "desktopcomputer")
                            }
                            HStack {
                                Label("字体大小", systemImage: "textformat.size")
                                Spacer()
                                Button { withAnimation(.orangeSpring) { store.fontScale = max(0.8, store.fontScale - 0.1) } } label: { Image(systemName: "minus.circle") }
                                Text("\(Int(store.fontScale * 100))%").font(.caption).frame(width: 44)
                                    .id(Int(store.fontScale * 100))
                                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                                Button { withAnimation(.orangeSpring) { store.fontScale = min(1.6, store.fontScale + 0.1) } } label: { Image(systemName: "plus.circle") }
                            }
                            row("magnifyingglass", "页内查找") { store.findRequested = true; dismiss() }
                            row("character.book.closed", store.isTranslated ? "显示原文" : "翻译此页（\(store.engineName)）") { store.translatePage(); dismiss() }
                            Picker(selection: $store.translateEngine) {
                                Text("谷歌翻译").tag("google")
                                Text("微软翻译").tag("microsoft")
                                Text("AI 翻译").tag("ai")
                            } label: { Label("翻译引擎", systemImage: "globe") }
                            row("doc.plaintext", "阅读模式") { store.readerMode(); dismiss() }
                            row("safari", "在 Safari 打开") {
                                if let u = store.activeURL { UIApplication.shared.open(u) }
                            }
                        }
                        if !store.menuCommands.isEmpty {
                            Section("脚本菜单") {
                                ForEach(Array(store.menuCommands.enumerated()), id: \.offset) { _, cmd in
                                    Label("\(cmd.script)：\(cmd.title)", systemImage: "bolt")
                                }
                            }
                        }
                        if !store.consoleLog.isEmpty {
                            Section("脚本日志") {
                                ForEach(Array(store.consoleLog.suffix(30).enumerated()), id: \.offset) { _, l in
                                    Text(l).font(.caption)
                                }
                            }
                        }
                    }
                    .frame(minHeight: 420)
                    .scrollDisabled(true)
                    .softAppear(delay: 0.10)
                    .animation(.orangeSpring, value: copied)
                    .animation(.orangeSpring, value: store.isBookmarked)
                    .animation(.orangeSpring, value: store.fontScale)
                }.padding(.top, 16)
            }
            .navigationTitle("菜单")
            .sheet(isPresented: $showShare) {
                if let u = store.activeURL { ShareSheet(items: [u]).presentationDragIndicator(.visible) }
            }
        }
    }
    func item(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title3).foregroundColor(Theme.accent)
                    .frame(width: 52, height: 52)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Text(title).font(.caption).foregroundColor(.primary)
            }
        }
        .buttonStyle(SoftCardButtonStyle())
    }
    func row(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).foregroundColor(.primary) }
    }
}

struct HistorySheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            List {
                if store.data.history.isEmpty {
                    Text("暂无历史记录").foregroundColor(.secondary)
                }
                ForEach(store.data.history) { h in
                    HStack(spacing: 10) {
                        FaviconView(urlString: "https://\(URL(string: h.url)?.host ?? "")/favicon.ico", size: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(h.title).lineLimit(1)
                            Text(h.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.navigate(h.url); dismiss() }
                }
                .onDelete { store.data.history.remove(atOffsets: $0); store.save() }
            }
            .navigationTitle("历史记录")
            .animation(.orangeSpring, value: store.data.history.map(\.id))
            .toolbar {
                Button("清除全部", role: .destructive) { store.data.history = []; store.save() }
            }
        }
    }
}

struct DownloadsSheet: View {
    @EnvironmentObject var store: Store
    @State var shareFile: URL?
    var body: some View {
        NavigationView {
            List {
                if store.data.downloads.isEmpty {
                    Text("暂无下载").foregroundColor(.secondary)
                }
                ForEach(store.data.downloads) { d in
                    HStack(spacing: 10) {
                        Image(systemName: d.done ? "doc.fill" : "arrow.down.circle")
                            .foregroundColor(d.done ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).lineLimit(1)
                            Text(d.done ? ByteCountFormatter.string(fromByteCount: d.size, countStyle: .file) : "下载中或失败")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if d.done {
                            Button { shareFile = URL(fileURLWithPath: d.path) } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                    }
                }
                .onDelete { store.data.downloads.remove(atOffsets: $0); store.save() }
            }
            .navigationTitle("下载")
            .animation(.orangeSpring, value: store.data.downloads.map(\.id))
            .sheet(item: Binding(get: { shareFile.map { ShareFile(url: $0) } }, set: { shareFile = $0?.url })) { f in
                ShareSheet(items: [f.url])
            }
        }
    }
    struct ShareFile: Identifiable { var url: URL; var id: String { url.path } }
}

struct SettingsSheet: View {
    @EnvironmentObject var store: Store
    @State var cleared = false
    var body: some View {
        NavigationView {
            Form {
                Section("外观") {
                    Picker("外观", selection: $store.appearance) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                }
                Section("搜索引擎") {
                    Picker("默认搜索引擎", selection: $store.searchEngine) {
                        ForEach(SearchEngine.allCases) { e in Text(e.rawValue).tag(e) }
                    }
                }
                Section("浏览") {
                    Toggle(isOn: $store.desktopMode) { Label("默认桌面版网站", systemImage: "desktopcomputer") }
                    Toggle(isOn: $store.sniffEnabled) { Label("视频嗅探", systemImage: "film") }
                    HStack {
                        Label("字体大小", systemImage: "textformat.size")
                        Slider(value: $store.fontScale, in: 0.8...1.6, step: 0.1)
                        Text("\(Int(store.fontScale * 100))%").font(.caption)
                    }
                }
                Section("翻译") {
                    Picker("翻译引擎", selection: $store.translateEngine) {
                        Text("谷歌翻译").tag("google")
                        Text("微软翻译").tag("microsoft")
                        Text("AI 翻译").tag("ai")
                    }
                    if store.translateEngine == "ai" {
                        TextField("API 地址（OpenAI 兼容）", text: $store.aiBaseURL)
                            .autocapitalization(.none).disableAutocorrection(true).font(.caption)
                        SecureField("API 密钥（自填）", text: $store.aiKey).font(.caption)
                        Button { store.fetchAIModels() } label: {
                            HStack {
                                Label("获取模型", systemImage: "list.bullet.rectangle")
                                if store.aiModelsLoading { Spacer(); ProgressView() }
                            }
                        }.disabled(store.aiModelsLoading)
                        if !store.aiModelsStatus.isEmpty {
                            Text(store.aiModelsStatus).font(.caption).foregroundColor(.secondary)
                                .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                        if !store.aiModels.isEmpty {
                            Picker("选择模型", selection: $store.aiModel) {
                                ForEach(store.aiModels, id: \.self) { m in Text(m).tag(m) }
                            }
                        }
                        TextField("模型（获取不到时手填）", text: $store.aiModel)
                            .autocapitalization(.none).disableAutocorrection(true).font(.caption)
                        Text("填好 API 地址和密钥，点「获取模型」选一个就行，不用手填模型名。")
                            .font(.caption).foregroundColor(.secondary)
                        Button { store.testAI() } label: {
                            HStack {
                                Label(store.aiTesting ? "测试中…" : "测试 AI 接口", systemImage: "antenna.radiowaves.left.and.right")
                                if store.aiTesting { Spacer(); ProgressView() }
                            }
                        }.disabled(store.aiTesting)
                        if !store.aiTestStatus.isEmpty {
                            Text(store.aiTestStatus).font(.caption).foregroundColor(.secondary)
                                .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                    }
                    Picker("目标语言", selection: $store.translateLang) {
                        Text("简体中文").tag("zh-CN")
                        Text("繁體中文").tag("zh-TW")
                        Text("English").tag("en")
                        Text("日本語").tag("ja")
                        Text("한국어").tag("ko")
                    }
                }
                Section("数据") {
                    Button("清除历史记录", role: .destructive) { store.data.history = []; store.save(); cleared = true }
                    Button("清除缓存与 Cookie", role: .destructive) { store.clearBrowsingData(); cleared = true }
                    if cleared {
                        Text("已清除").font(.caption).foregroundColor(.green)
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                Section("关于") {
                    LabeledContent("橘子浏览器", value: "1.1.21 (25)")
                    LabeledContent("内核", value: "WebKit")
                    NavigationLink("隐私说明") {
                        ScrollView {
                            Text("橘子浏览器重视你的隐私。\n\n• 浏览历史、收藏夹、脚本与下载记录仅保存在本机。\n• 无痕标签不记录历史，关闭后清除其网站数据。\n• 谷歌同步为可选功能，开启后收藏夹与脚本经加密连接同步至你的 Google Drive 应用数据区，我们不收集、不出售你的数据。\n• 网页翻译会将页面文本发送至你选择的翻译服务（谷歌/微软/AI 接口）以完成翻译。\n• 相机、麦克风、相册权限仅在你使用扫码、语音搜索、保存视频时请求。\n• 你可随时在设置中清除历史、缓存与 Cookie。")
                                .padding().frame(maxWidth: .infinity, alignment: .leading)
                        }.navigationTitle("隐私说明")
                    }
                }
            }
            .navigationTitle("设置")
            .animation(.orangeSpring, value: store.translateEngine)
            .animation(.orangeSpring, value: store.aiModels.count)
            .animation(.orangeSpring, value: store.aiModelsStatus)
            .animation(.orangeSpring, value: store.aiTestStatus)
            .animation(.orangeSpring, value: store.aiTesting)
            .animation(.orangeSpring, value: store.aiModelsLoading)
            .animation(.orangeSpring, value: cleared)
            .animation(.orangeSpring, value: store.appearance)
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
                    ForEach(store.data.scripts) { s in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(s.name).lineLimit(1)
                                Text(s.matches.first ?? "*://*/*").font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { store.data.scripts.first(where: { $0.id == s.id })?.enabled ?? false },
                                set: { v in
                                    if let i = store.data.scripts.firstIndex(where: { $0.id == s.id }) {
                                        store.data.scripts[i].enabled = v
                                        store.refreshInjections()
                                    }
                                })).labelsHidden()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = s }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { store.data.scripts[safe: $0]?.id })
                        store.deleteScripts(ids: ids)
                    }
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
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundColor(.orange)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
            }
            .navigationTitle("油猴脚本")
            .animation(.orangeSpring, value: store.data.scripts.map(\.id))
            .animation(.orangeSpring, value: message)
            .sheet(item: $editing) { s in
                ScriptEditor(script: s).environmentObject(store)
                    .softAppear().presentationDragIndicator(.visible)
            }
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
        store.data.scripts.append(s); store.refreshInjections()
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
                        store.refreshInjections()
                        dismiss()
                    }
                }
        }
    }
}
