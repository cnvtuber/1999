import SwiftUI

enum Theme {
    static let accent = Color(red: 0.10, green: 0.45, blue: 0.95)
    static let grad = LinearGradient(colors: [Color(red:0.16,green:0.55,blue:1), Color(red:0.55,green:0.35,blue:1)],
                                     startPoint: .leading, endPoint: .trailing)
}

struct FaviconView: View {
    var urlString: String?
    var size: CGFloat = 18
    var body: some View {
        if let s = urlString, let u = URL(string: s) {
            AsyncImage(url: u) { img in img.resizable().scaledToFit() }
            placeholder: { Image(systemName: "globe").foregroundColor(.secondary) }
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
    enum SheetKind: Identifiable { case tabs, bookmarks, scripts, menu, videos, history, downloads, settings
        var id: Int { hashValue } }
    var body: some View {
        VStack(spacing: 0) {
            addressBar
            if store.isLoading || (store.progress > 0 && store.progress < 1) {
                ProgressView(value: max(store.progress, 0.05)).progressViewStyle(.linear).tint(Theme.accent)
                    .frame(height: 2)
            } else { Divider() }
            ZStack(alignment: .top) {
                if store.isNewTabPage {
                    NewTabPage(onOpen: { store.navigate($0) }).environmentObject(store)
                } else {
                    WebView(store: store)
                        .id("\(store.activeTab?.id.uuidString ?? "")-\(store.isPrivate)")
                }
                if editing && !store.suggestions(store.address).isEmpty {
                    suggestionsList
                }
                if showFind { findBar }
            }
            toolbar
        }
        .background(Color(.systemBackground))
        .sheet(item: $sheet) { kind in
            switch kind {
            case .tabs: TabsSheet().environmentObject(store)
            case .bookmarks: BookmarksSheet().environmentObject(store)
            case .scripts: ScriptsSheet().environmentObject(store)
            case .menu: MenuSheet(open: { sheet = $0 }).environmentObject(store)
            case .videos: VideosSheet().environmentObject(store)
            case .history: HistorySheet().environmentObject(store)
            case .downloads: DownloadsSheet().environmentObject(store)
            case .settings: SettingsSheet().environmentObject(store)
            }
        }
        .onChange(of: store.findRequested) { v in if v { showFind = true; store.findRequested = false } }
        .sheet(isPresented: $showShare) {
            if let u = store.activeURL { ShareSheet(items: [u]) }
        }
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
                        editing = f
                        if f, let u = store.activeURL { store.address = u.absoluteString }
                        if !f { store.address = store.displayAddress }
                    }
                    .onSubmit { store.navigate(store.address); addressFocused = false }
                if editing && !store.address.isEmpty {
                    Button { store.address = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Color(.secondarySystemBackground))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(editing ? Theme.accent.opacity(0.6) : Color(.separator).opacity(0.5), lineWidth: 1))
            if editing {
                Button("取消") { addressFocused = false }
                    .font(.subheadline).foregroundColor(Theme.accent)
            } else if !store.isNewTabPage {
                Button { store.isLoading ? store.webView?.stopLoading() : store.webView?.reload() } label: {
                    Image(systemName: store.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.body).foregroundColor(.primary).frame(width: 32, height: 40)
                }
                Button { showShare = true } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body).foregroundColor(.primary).frame(width: 32, height: 40)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.ultraThinMaterial)
    }
    var suggestionsList: some View {
        VStack(spacing: 0) {
            ForEach(store.suggestions(store.address), id: \.url) { s in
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
            Button("完成") { showFind = false; findText = "" }.font(.subheadline)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial)
        .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
    }
    var toolbar: some View {
        HStack(spacing: 0) {
            toolBtn("chevron.left", store.canBack) { store.webView?.goBack() }
            toolBtn("chevron.right", store.canForward) { store.webView?.goForward() }
            Button { store.newTab(isPrivate: store.isPrivate) } label: {
                Image(systemName: "plus").font(.title3.weight(.semibold)).foregroundColor(.white)
                    .frame(width: 40, height: 40).background(Theme.grad).clipShape(Circle())
                    .shadow(color: Theme.accent.opacity(0.35), radius: 5, y: 2)
            }.frame(maxWidth: .infinity)
            Button { sheet = .tabs } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.primary, lineWidth: 1.6)
                        .frame(width: 24, height: 24)
                    Text("\(store.data.tabs.count)").font(.caption.bold()).foregroundColor(.primary)
                }.frame(maxWidth: .infinity).frame(height: 44)
            }
            toolBtn("ellipsis", true) { sheet = .menu }
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }
    func toolBtn(_ icon: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(maxWidth: .infinity).frame(height: 44)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.3).foregroundColor(.primary)
    }
}

struct NewTabPage: View {
    @EnvironmentObject var store: Store
    var onOpen: (String) -> Void
    @State var query = ""
    @State var showAdd = false
    @State var newTitle = ""
    @State var newURL = ""
    let cols = [GridItem(.adaptive(minimum: 72), spacing: 18)]
    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                Spacer(minLength: 36)
                Text("噜噜浏览器").font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Theme.grad)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索或输入网址", text: $query)
                        .foregroundColor(.primary).tint(Theme.accent)
                        .autocapitalization(.none).disableAutocorrection(true).keyboardType(.webSearch)
                        .submitLabel(.go).onSubmit { onOpen(query) }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    }
                }
                .padding(.horizontal, 16).frame(height: 48)
                .background(Color(.secondarySystemBackground)).clipShape(Capsule())
                .overlay(Capsule().stroke(Color(.separator).opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
                if store.isPrivate {
                    Label("无痕标签：不记录历史，关闭即清除", systemImage: "eyeglasses")
                        .font(.caption).foregroundColor(.secondary)
                }
                LazyVGrid(columns: cols, spacing: 20) {
                    ForEach(store.data.shortcuts) { s in
                        Button { onOpen(s.url) } label: {
                            VStack(spacing: 7) {
                                FaviconView(urlString: favicon(s.url), size: 30)
                                    .frame(width: 54, height: 54)
                                    .background(Color(.secondarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 15))
                                Text(s.title).font(.caption).foregroundColor(.primary).lineLimit(1)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.data.shortcuts.removeAll { $0.id == s.id }; store.save()
                            } label: { Label("删除快捷方式", systemImage: "trash") }
                        }
                    }
                    Button { showAdd = true } label: {
                        VStack(spacing: 7) {
                            Image(systemName: "plus").font(.title3).foregroundColor(.secondary)
                                .frame(width: 54, height: 54)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 15))
                            Text("添加").font(.caption).foregroundColor(.primary)
                        }
                    }
                }
                if !store.data.history.isEmpty && !store.isPrivate {
                    VStack(alignment: .leading, spacing: 10) {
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
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
        }
        .background(Color(.systemBackground))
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
    func favicon(_ s: String) -> String? {
        guard let host = URL(string: s)?.host else { return nil }
        return "https://\(host)/favicon.ico"
    }
}
