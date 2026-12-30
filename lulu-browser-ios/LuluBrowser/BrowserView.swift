import SwiftUI

enum Theme {
    static let accent = Color(red: 0.96, green: 0.45, blue: 0.08)
    // 动态暖色背景：浅色米白 / 深色暖黑，跟随系统与外观设置
    static let warm = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.07, green: 0.06, blue: 0.05, alpha: 1)
            : UIColor(red: 1.0, green: 0.985, blue: 0.965, alpha: 1)
    })
    static let card = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1)
            : UIColor.white
    })
}

// MARK: - 柔和 iOS 动画（统一 spring，避免僵硬跳变）
extension Animation {
    /// 页面/弹窗/横幅等大过渡：柔和弹性，不晃
    static var orangeSpring: Animation { .spring(response: 0.42, dampingFraction: 0.84, blendDuration: 0.08) }
    /// 按钮按压/小控件：跟手、回弹干脆
    static var orangePress: Animation { .spring(response: 0.30, dampingFraction: 0.66, blendDuration: 0.05) }
    /// 起始页/菜单逐项出现
    static var orangeAppear: Animation { .spring(response: 0.50, dampingFraction: 0.82, blendDuration: 0.10) }
    /// 标签切换/分页胶囊滑动
    static var orangeSlide: Animation { .spring(response: 0.38, dampingFraction: 0.86, blendDuration: 0.06) }
}

/// 按钮按压弹性：按下轻缩+变淡，松手 spring 回弹（iOS 原生手感）
struct SoftPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.orangePress, value: configuration.isPressed)
    }
}

/// 卡片按压：缩得更轻，适合大面积卡片/快捷方式
struct SoftCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.orangePress, value: configuration.isPressed)
    }
}

/// 出现动画：淡入+轻微上浮+缩放，可带延迟做逐项 stagger
struct SoftAppear: ViewModifier {
    var delay: Double = 0
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .scaleEffect(shown ? 1 : 0.97)
            .onAppear {
                withAnimation(Animation.orangeAppear.delay(delay)) { shown = true }
            }
    }
}

extension View {
    func softAppear(delay: Double = 0) -> some View { modifier(SoftAppear(delay: delay)) }
}

struct OrangeLogo: View {
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(red:1,green:0.62,blue:0.15), Color(red:0.94,green:0.42,blue:0.05)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            Ellipse().fill(Color.white.opacity(0.45))
                .frame(width: size*0.34, height: size*0.20)
                .offset(x: -size*0.18, y: -size*0.20).rotationEffect(.degrees(-25))
            Capsule().fill(Color(red:0.16,green:0.55,blue:0.25))
                .frame(width: size*0.42, height: size*0.20)
                .offset(x: size*0.14, y: -size*0.46).rotationEffect(.degrees(-18))
            RoundedRectangle(cornerRadius: 2).fill(Color(red:0.45,green:0.30,blue:0.12))
                .frame(width: size*0.09, height: size*0.20)
                .offset(y: -size*0.50)
        }.frame(width: size, height: size)
    }
}

struct FaviconView: View {
    var urlString: String?
    var size: CGFloat = 18
    var body: some View {
        if let s = urlString, let u = URL(string: s) {
            // transaction 版 AsyncImage 只认 phase 闭包，没有 placeholder 参数，
            // 混用会报 extra argument 'transaction'；占位图在 phase 里自己给。
            AsyncImage(url: u, transaction: Transaction(animation: .orangeSpring)) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFit()
                } else {
                    Image(systemName: "globe").foregroundColor(.secondary)
                }
            }
            .frame(width: size, height: size)
        } else {
            Image(systemName: "globe").foregroundColor(.secondary).frame(width: size, height: size)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct BrowserView: View {
    @EnvironmentObject var store: Store
    @State var sheet: SheetKind?
    @State var editing = false
    @State var showFind = false
    @State var findText = ""
    @State var showShare = false
    @FocusState var addressFocused: Bool
    enum SheetKind: Identifiable { case tabs, bookmarks, scripts, menu, videos, history, downloads, settings, extensions
        var id: Int { hashValue } }
    // 商店详情页扩展 ID：优先读 WebView 实时 URL（SPA 跳转后标签记录可能滞后），
    // Chrome 商店与 Edge 商店详情页都认，按钮必现于底部工具栏上方。
    var storeExtID: String? {
        guard let u = store.webView?.url ?? store.activeURL, let host = u.host else { return nil }
        let isStore = host == "chromewebstore.google.com"
            || host == "microsoftedge.microsoft.com"
            || (host == "chrome.google.com" && u.path.contains("/webstore/"))
        guard isStore, u.path.contains("/detail/") else { return nil }
        return ExtensionInstaller.extractExtID(u.absoluteString)
    }
    // 安装悬浮按钮单独抽出，避免 body 表达式过大导致 type-check 超时
    @ViewBuilder var installOverlay: some View {
        if let id = storeExtID {
            VStack {
                Spacer()
                Button {
                    Task { await store.installExtensionFromStore(id: id) }
                } label: {
                    Label(store.extInstallMessage.isEmpty ? "安装到橘子浏览器" : store.extInstallMessage,
                          systemImage: "puzzlepiece.extension.fill")
                        .font(.subheadline.bold()).foregroundColor(.white)
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .background(Theme.accent).clipShape(Capsule())
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                }
                .buttonStyle(SoftPressButtonStyle(scale: 0.95))
                .disabled(store.extInstalling)
                .opacity(store.extInstalling ? 0.75 : 1)
                .animation(.orangeSpring, value: store.extInstalling)
                .animation(.orangeSpring, value: store.extInstallMessage)
                .padding(.bottom, 16)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.92, anchor: .bottom)))
            .zIndex(20)
        }
    }
    @ViewBuilder func sheetContent(_ kind: SheetKind) -> some View {
        Group {
        switch kind {
        case .tabs: TabsSheet(initialPrivate: store.isPrivate).environmentObject(store)
        case .bookmarks: BookmarksSheet().environmentObject(store)
        case .scripts: ScriptsSheet().environmentObject(store)
        case .menu: MenuSheet(open: { sheet = $0 }).environmentObject(store)
        case .videos: VideosSheet().environmentObject(store)
        case .history: HistorySheet().environmentObject(store)
        case .downloads: DownloadsSheet().environmentObject(store)
        case .settings: SettingsSheet().environmentObject(store)
        case .extensions: ExtensionsSheet().environmentObject(store)
        }
        }
        .softAppear()
        .presentationDragIndicator(.visible)
    }
    var body: some View {
        VStack(spacing: 0) {
            // 起始页只留页内搜索框，不再与顶部地址栏重复
            if !store.isNewTabPage {
                addressBar
                    .transition(.move(edge: .top).combined(with: .opacity))
                if store.isLoading || (store.progress > 0 && store.progress < 1) {
                    ProgressView(value: max(store.progress, 0.05)).progressViewStyle(.linear).tint(Theme.accent)
                        .frame(height: 2)
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.25), value: store.progress)
                } else { Divider().transition(.opacity) }
            }
            ZStack(alignment: .top) {
                // 常驻标签 WebView 层：切换只显示隐藏
                TabWebViews(store: store)
                if store.isNewTabPage {
                    NewTabPage(onOpen: { store.navigate($0) }, openSheet: { sheet = $0 }).environmentObject(store)
                        .id(store.activeTab?.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.985)).combined(with: .offset(y: 8)))
                }
                if editing {
                    let sug = store.suggestions(store.address)
                    if !sug.isEmpty {
                        suggestionsList(sug)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                if showFind {
                    findBar.transition(.move(edge: .top).combined(with: .opacity))
                }
                if !store.translateStatus.isEmpty {
                    translateBanner
                        .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .top)))
                }
                installOverlay
            }
            toolbar
        }
        .background(Color(.systemBackground))
        .animation(.orangeSpring, value: store.isNewTabPage)
        .animation(.orangeSpring, value: store.activeTab?.id)
        .animation(.orangeSpring, value: editing)
        .animation(.orangeSpring, value: showFind)
        .animation(.orangeSpring, value: store.translateStatus.isEmpty)
        .animation(.orangeSpring, value: storeExtID)
        .animation(.orangeSpring, value: store.isLoading)
        .buttonStyle(SoftPressButtonStyle())
        .sheet(item: $sheet) { kind in sheetContent(kind) }
        .onChange(of: storeExtID) { _ in if !store.extInstalling { store.extInstallMessage = "" } }
        .onChange(of: store.findRequested) { v in
            if v { withAnimation(.orangeSpring) { showFind = true }; store.findRequested = false }
        }
        .sheet(item: Binding(get: { store.playingURL.map { PlayerItem(url: $0) } },
                             set: { store.playingURL = $0?.url })) { item in
            PlayerSheet(url: item.url).softAppear().presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showShare) {
            if let u = store.activeURL { ShareSheet(items: [u]).presentationDragIndicator(.visible) }
        }
    }
    var titleBar: some View {
        HStack(spacing: 9) {
            OrangeLogo(size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text("橘子浏览器").font(.subheadline.bold()).foregroundColor(.primary)
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text(store.isPrivate ? "无痕模式" : "在线").font(.caption2).foregroundColor(.secondary)
                }
            }
            Spacer()
            Button { sheet = .scripts } label: {
                Label("\(store.data.scripts.filter { $0.enabled }.count)", systemImage: "bolt.fill")
                    .font(.caption.bold()).foregroundColor(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .overlay(Capsule().stroke(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
        }
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 2)
        .background(Theme.warm)
    }

    // 翻译状态横幅：进度/成功/失败原因都明示，可关闭
    var translateBanner: some View {
        VStack {
            HStack(spacing: 8) {
                if store.isTranslating { ProgressView().scaleEffect(0.8) }
                else { Image(systemName: store.isTranslated ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundColor(store.isTranslated ? .green : .orange) }
                Text(store.translateStatus).font(.footnote).foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !store.isTranslating {
                    Button { withAnimation(.orangeSpring) { store.translateStatus = "" } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .animation(.orangeSpring, value: store.translateStatus)
            .animation(.orangeSpring, value: store.isTranslating)
            .background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            .padding(.horizontal, 14).padding(.top, 8)
            Spacer()
        }
        .zIndex(15)
    }
    // 地址栏旁翻译按钮：点一下选引擎翻译，已翻译时可恢复原文
    var translateButton: some View {
        Menu {
            Button { store.translateWith(engine: "google") } label: {
                Label("谷歌翻译\(store.translateEngine == "google" ? " ✓" : "")", systemImage: "globe")
            }
            Button { store.translateWith(engine: "microsoft") } label: {
                Label("微软翻译\(store.translateEngine == "microsoft" ? " ✓" : "")", systemImage: "globe.asia.australia")
            }
            Button { store.translateWith(engine: "ai") } label: {
                Label("AI 翻译\(store.translateEngine == "ai" ? " ✓" : "")", systemImage: "sparkles")
            }
            if store.isTranslated {
                Divider()
                Button { store.translatePage() } label: { Label("显示原文", systemImage: "arrow.uturn.backward") }
            }
        } label: {
            if store.isTranslating {
                ProgressView().frame(width: 32, height: 40)
            } else {
                Image(systemName: "character.book.closed")
                    .font(.body)
                    .foregroundColor(store.isTranslated ? Theme.accent : .primary)
                    .frame(width: 32, height: 40)
                    .scaleEffect(store.isTranslated ? 1.12 : 1)
                    .animation(.orangePress, value: store.isTranslated)
            }
        }
        .accessibilityLabel("翻译此页")
    }
    var addressBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if store.isPrivate {
                    Image(systemName: "eyeglasses").font(.footnote).foregroundColor(.secondary)
                } else if store.isNewTabPage {
                    Image(systemName: "magnifyingglass").font(.footnote).foregroundColor(.secondary)
                } else if store.activeURL?.scheme == "https" {
                    FaviconView(urlString: store.faviconURL, size: 16)
                } else {
                    Image(systemName: "lock.open").font(.footnote).foregroundColor(.orange)
                }
                TextField("搜索或输入网址", text: $store.address)
                    .foregroundColor(.primary)
                    .tint(Theme.accent)
                    .font(.subheadline)
                    .autocapitalization(.none).disableAutocorrection(true).keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onChange(of: addressFocused) { f in
                        withAnimation(.orangeSpring) { editing = f }
                        if f, let u = store.activeURL { store.address = u.absoluteString }
                        if !f { store.address = store.displayAddress }
                    }
                    .onSubmit { store.navigate(store.address); addressFocused = false }
                if editing && !store.address.isEmpty {
                    Button { store.address = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Color(.secondarySystemBackground))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(editing ? Theme.accent.opacity(0.6) : Color(.separator).opacity(0.5), lineWidth: 1))
            .shadow(color: editing ? Theme.accent.opacity(0.18) : .clear, radius: 8, y: 2)
            .scaleEffect(editing ? 1.012 : 1)
            .animation(.orangeSpring, value: editing)
            .animation(.orangeSpring, value: store.isPrivate)
            if editing {
                Button("取消") { addressFocused = false }
                    .font(.subheadline).foregroundColor(Theme.accent)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if !store.isNewTabPage {
                translateButton
                Button { if store.isLoading { store.webView?.stopLoading() } else { _ = store.webView?.reload() } } label: {
                    Image(systemName: store.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.body).foregroundColor(.primary).frame(width: 32, height: 40)
                        .id(store.isLoading)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                Button { showShare = true } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body).foregroundColor(.primary).frame(width: 32, height: 40)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.warm)
        .animation(.orangeSpring, value: editing)
        .animation(.orangeSpring, value: store.isLoading)
        .animation(.orangeSpring, value: store.isTranslated)
    }
    func suggestionsList(_ sug: [(title: String, url: String, icon: String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(sug, id: \.url) { s in
                Button { store.navigate(s.url); addressFocused = false } label: {
                    HStack(spacing: 10) {
                        Image(systemName: s.icon).foregroundColor(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title).font(.subheadline).foregroundColor(.primary).lineLimit(1)
                            Text(s.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }.padding(.horizontal, 16).padding(.vertical, 9)
                }
                Divider().padding(.leading, 46)
            }
        }
        .background(.regularMaterial)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
    }
    var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("在页面中查找", text: $findText)
                .autocapitalization(.none).disableAutocorrection(true).submitLabel(.search)
                .onSubmit { store.findInPage(findText) }
            Button { store.findInPage(findText, forward: false) } label: { Image(systemName: "chevron.up") }
            Button { store.findInPage(findText) } label: { Image(systemName: "chevron.down") }
            Button("完成") { withAnimation(.orangeSpring) { showFind = false }; findText = "" }.font(.subheadline)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial)
        .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
    }
    var toolbar: some View {
        HStack(spacing: 0) {
            toolBtn("chevron.left", store.canBack) { store.webView?.goBack() }
            Spacer()
            toolBtn("chevron.right", store.canForward) { store.webView?.goForward() }
            Spacer()
            Button { store.newTab(isPrivate: store.isPrivate) } label: {
                Image(systemName: "plus").font(.title3.weight(.bold)).foregroundColor(.white)
                    .frame(width: 42, height: 42).background(Theme.accent).clipShape(Circle())
                    .shadow(color: Theme.accent.opacity(0.35), radius: 5, y: 2)
            }.buttonStyle(SoftPressButtonStyle(scale: 0.88)).frame(width: 52)
            Spacer()
            Button { sheet = .tabs } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.primary, lineWidth: 1.6)
                        .frame(width: 24, height: 24)
                    Text("\(store.data.tabs.filter { $0.isPrivate == store.isPrivate }.count)").font(.caption.bold()).foregroundColor(.primary)
                        .id(store.data.tabs.filter { $0.isPrivate == store.isPrivate }.count)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }.frame(width: 52, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("\(store.isPrivate ? "无痕" : "普通")标签页 \(store.data.tabs.filter { $0.isPrivate == store.isPrivate }.count) 个")
            Spacer()
            toolBtn("ellipsis", true) { sheet = .menu }
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
        .background(Theme.warm)
        .overlay(Divider(), alignment: .top)
        .animation(.orangeSpring, value: store.data.tabs.count)
        .animation(.orangeSpring, value: store.canBack)
        .animation(.orangeSpring, value: store.canForward)
    }
    func toolBtn(_ icon: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(SoftPressButtonStyle(scale: 0.86))
        .disabled(!enabled).opacity(enabled ? 1 : 0.3).foregroundColor(.primary)
        .animation(.orangeSpring, value: enabled)
    }
}

struct NewTabPage: View {
    @EnvironmentObject var store: Store
    var onOpen: (String) -> Void
    var openSheet: (BrowserView.SheetKind) -> Void
    @State var query = ""
    @State var showAdd = false
    @State var newTitle = ""
    @State var newURL = ""
    let cols = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 14)
                Image("OrangeLogo").resizable().scaledToFit()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .shadow(color: Theme.accent.opacity(0.25), radius: 10, y: 4)
                    .softAppear(delay: 0.02)
                Text("橘子浏览器").font(.system(size: 22, weight: .bold)).foregroundColor(.primary)
                    .softAppear(delay: 0.07)
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索或输入网址", text: $query)
                        .foregroundColor(.primary).tint(Theme.accent)
                        .autocapitalization(.none).disableAutocorrection(true).keyboardType(.webSearch)
                        .submitLabel(.go).onSubmit { onOpen(query) }
                    Image(systemName: "mic.fill").foregroundColor(.secondary)
                    Image(systemName: "camera.fill").foregroundColor(.secondary)
                }
                .padding(.horizontal, 17).frame(height: 50)
                .background(Theme.card).clipShape(Capsule())
                .overlay(Capsule().stroke(Color(.separator).opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
                .softAppear(delay: 0.12)
                if store.isPrivate {
                    Label("无痕模式：不记录历史，关闭即清除", systemImage: "eyeglasses")
                        .font(.caption).foregroundColor(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .overlay(Capsule().stroke(Color.secondary.opacity(0.4),
                                 style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
                // 常用网站
                if store.data.shortcuts.isEmpty {
                    Button { showAdd = true } label: {
                        Label("添加常用网站", systemImage: "plus")
                            .font(.subheadline).foregroundColor(Theme.accent)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .stroke(Theme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    }.buttonStyle(SoftCardButtonStyle()).softAppear(delay: 0.18)
                } else {
                LazyVGrid(columns: cols, spacing: 16) {
                    ForEach(store.data.shortcuts) { s in
                        Button { onOpen(s.url) } label: {
                            VStack(spacing: 7) {
                                FaviconView(urlString: favicon(s.url), size: 30)
                                    .frame(width: 56, height: 56)
                                    .background(Theme.card)
                                    .clipShape(RoundedRectangle(cornerRadius: 17))
                                    .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                                Text(s.title).font(.caption).foregroundColor(.primary).lineLimit(1).frame(height: 16)
                            }.frame(width: 68).contentShape(Rectangle())
                        }
                        .buttonStyle(SoftCardButtonStyle())
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .contextMenu {
                            Button(role: .destructive) {
                                store.data.shortcuts.removeAll { $0.id == s.id }; store.save()
                            } label: { Label("删除快捷方式", systemImage: "trash") }
                        }
                    }
                    Button { showAdd = true } label: {
                        VStack(spacing: 7) {
                            Image(systemName: "plus").font(.title3).foregroundColor(Theme.accent)
                                .frame(width: 56, height: 56)
                                .background(Theme.card)
                                .clipShape(RoundedRectangle(cornerRadius: 17))
                                .overlay(RoundedRectangle(cornerRadius: 17)
                                    .stroke(Theme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            Text("添加").font(.caption).foregroundColor(.primary).frame(height: 16)
                        }.frame(width: 68).contentShape(Rectangle())
                    }.buttonStyle(SoftCardButtonStyle())
                }
                .softAppear(delay: 0.18)
                .animation(.orangeSpring, value: store.data.shortcuts.map(\.id))
                }
                // 快捷卡片
                HStack(spacing: 10) {
                    card("star.fill", "书签") { openSheet(.bookmarks) }
                    card("clock.arrow.circlepath", "历史记录") { openSheet(.history) }
                    card("eyeglasses", "无痕") { store.newTab(isPrivate: true) }
                    card("arrow.down.circle.fill", "下载") { openSheet(.downloads) }
                }
                .softAppear(delay: 0.24)
                if !store.data.history.isEmpty && !store.isPrivate {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("最近访问").font(.headline)
                        ForEach(Array(store.data.history.prefix(5))) { h in
                            Button { onOpen(h.url) } label: {
                                HStack(spacing: 10) {
                                    FaviconView(urlString: favicon(h.url), size: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(h.title).font(.subheadline).foregroundColor(.primary).lineLimit(1)
                                        Text(URL(string: h.url)?.host ?? h.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(Theme.card)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(SoftCardButtonStyle())
                            .transition(.opacity.combined(with: .offset(y: 8)))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .softAppear(delay: 0.30)
                    .transition(.opacity.combined(with: .offset(y: 10)))
                }
                Spacer()
            }
            .padding(.horizontal, 20)
        }
        .background(store.isPrivate ? Color(red: 0.07, green: 0.07, blue: 0.08) : Theme.warm)
        .animation(.orangeSpring, value: store.isPrivate)
        .preferredColorScheme(store.isPrivate ? .dark : nil)
        .alert("添加快捷方式", isPresented: $showAdd) {
            TextField("名称", text: $newTitle)
            TextField("网址", text: $newURL).autocapitalization(.none)
            Button("取消", role: .cancel) {}
            Button("添加") {
                var u = newURL.trimmingCharacters(in: .whitespaces)
                if !u.contains("://") { u = "https://" + u }
                let t = newTitle.isEmpty ? (URL(string: u)?.host ?? u) : newTitle
                store.data.shortcuts.append(Shortcut(title: t, url: u)); store.save()
                newTitle = ""; newURL = ""
            }
        }
    }
    func card(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title3).foregroundColor(Theme.accent)
                    .frame(height: 24)
                Text(title).font(.caption).foregroundColor(.primary).lineLimit(1)
                    .frame(height: 16)
            }
            .frame(maxWidth: .infinity).frame(height: 68).contentShape(RoundedRectangle(cornerRadius: 17))
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 17))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        }
        .buttonStyle(SoftCardButtonStyle())
    }
    func favicon(_ s: String) -> String? {
        guard let host = URL(string: s)?.host else { return nil }
        return "https://\(host)/favicon.ico"
    }
}

struct PlayerItem: Identifiable { var url: URL; var id: String { url.absoluteString } }
