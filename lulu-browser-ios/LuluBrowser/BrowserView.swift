import SwiftUI

enum Theme {
    static let grad = LinearGradient(colors: [Color(red:0.16,green:0.55,blue:1), Color(red:0.55,green:0.35,blue:1), Color(red:1,green:0.45,blue:0.75)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let orange = Color(red:1, green:0.55, blue:0.1)
}

struct BrowserView: View {
    @EnvironmentObject var store: Store
    @State var sheet: SheetKind?
    @State var showQuick = false
    enum SheetKind: Identifiable { case tabs, bookmarks, scripts, menu, videos; var id: Int { hashValue } }
    var runningCount: Int {
        guard let u = store.activeURL else { return 0 }
        return store.data.scripts.filter { $0.enabled && $0.applies(to: u) }.count
    }
    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                WebView(store: store)
                if store.progress > 0 && store.progress < 1 {
                    ProgressView(value: store.progress).progressViewStyle(.linear).tint(Theme.orange)
                }
            }
            toolbar
        }
        .background(Color(.systemBackground))
        .sheet(item: $sheet) { kind in
            switch kind {
            case .tabs: TabsSheet().environmentObject(store)
            case .bookmarks: BookmarksSheet().environmentObject(store)
            case .scripts: ScriptsSheet().environmentObject(store)
            case .menu: MenuSheet().environmentObject(store)
            case .videos: VideosSheet().environmentObject(store)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: store.progress)
    }
    var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image("LuluAvatar").resizable().scaledToFill()
                    .frame(width: 42, height: 42).clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
                    .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("噜噜浏览器").font(.headline.bold()).foregroundColor(.white)
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                        Text(runningCount > 0 ? "\(runningCount) 个脚本运行中" : "在线 · 油猴脚本就绪")
                            .font(.caption2).foregroundColor(.white.opacity(0.9))
                    }
                }
                Spacer()
                Button { sheet = .scripts } label: {
                    Label("\(runningCount)", systemImage: "bolt.fill")
                        .font(.subheadline.bold()).foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Color.white.opacity(0.28)).clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.5), lineWidth: 1))
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").font(.caption).foregroundColor(.green)
                TextField("输入网址或搜索", text: $store.address)
                    .autocapitalization(.none).disableAutocorrection(true).keyboardType(.URL)
                    .submitLabel(.go).onSubmit { store.navigate(store.address) }
                    .font(.subheadline)
                if !store.address.isEmpty {
                    Button { store.address = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.gray.opacity(0.6)) }
                }
                Button { store.webView?.reload() } label: {
                    Image(systemName: "arrow.clockwise").font(.subheadline.bold()).foregroundColor(Theme.orange)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Color.white).clipShape(Capsule())
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            HStack(spacing: 8) {
                quick("海角", "flame.fill") { store.navigate("https://haijiao.com/home") }
                quick("Greasy Fork", "wrench.and.screwdriver.fill") { store.navigate("https://greasyfork.org") }
                quick("脚本", "bolt.fill") { sheet = .scripts }
                quick("收藏", "star.fill") { sheet = .bookmarks }
                Spacer()
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 14)
        .background(Theme.grad)
        .clipShape(RoundedCorner(radius: 22, corners: [.bottomLeft, .bottomRight]))
        .shadow(color: .purple.opacity(0.35), radius: 12, y: 4)
    }
    func quick(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.caption.bold()).foregroundColor(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.white.opacity(0.25)).clipShape(Capsule())
        }
    }
    var toolbar: some View {
        HStack(spacing: 2) {
            toolBtn("chevron.left", "后退", store.canBack) { store.webView?.goBack() }
            toolBtn("chevron.right", "前进", store.canForward) { store.webView?.goForward() }
            Button { store.newTab() } label: {
                Image(systemName: "plus").font(.title3.bold()).foregroundColor(.white)
                    .frame(width: 46, height: 46).background(Theme.grad).clipShape(Circle())
                    .shadow(color: .purple.opacity(0.4), radius: 7, y: 3)
            }.frame(maxWidth: .infinity)
            toolBtn("square.on.square", "标签", true) { sheet = .tabs }
            toolBtn(store.isBookmarked ? "star.fill" : "star", "收藏", true) { store.toggleBookmark() }
            Button { sheet = .videos } label: {
                VStack(spacing: 2) {
                    Image(systemName: "film").font(.title3)
                        .overlay(alignment: .topTrailing) {
                            if !store.videos.isEmpty {
                                Text("\(store.videos.count)").font(.caption2.bold()).foregroundColor(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color.red).clipShape(Capsule())
                                    .offset(x: 12, y: -8)
                            }
                        }
                    Text("视频").font(.caption2)
                }.frame(maxWidth: .infinity).frame(height: 46)
            }
            toolBtn("ellipsis", "菜单", true) { sheet = .menu }
        }
        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 4)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }
    func toolBtn(_ icon: String, _ title: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption2)
            }.frame(maxWidth: .infinity).frame(height: 46)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.3)
        .foregroundColor(icon == "star.fill" ? Theme.orange : .primary)
    }
}

struct RoundedCorner: Shape {
    var radius: CGFloat; var corners: UIRectCorner
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: corners,
             cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}
