import Foundation
import WebKit
import UIKit

// iOS 18.4+ 系统 WKWebExtension 框架真跑 Chrome 扩展（参考 athasdev/browser）：
// 一个 WKWebExtensionController 挂到每个普通标签的 WKWebViewConfiguration，
// 扩展包解包落盘后用 WKWebExtension(resourceBaseURL:) 加载，background/content script/
// DNR/popup 都由 WebKit 自己跑。低于 18.4 或加载失败时走原兼容层（注入+DNR 翻译）兜底。
// 无痕标签不挂控制器，和 Safari 默认一致。

@available(iOS 18.4, *)
@MainActor
final class OrangeWebExtensionHost: NSObject, WKWebExtensionControllerDelegate {
    let controller: WKWebExtensionController
    weak var store: Store?
    private var contexts: [String: WKWebExtensionContext] = [:]
    private var tabAdapters: [UUID: OrangeExtTab] = [:]
    private lazy var windowAdapter = OrangeExtWindow(host: self)
    private(set) var loadErrors: [String: String] = [:]
    private var loadingKeys: Set<String> = []

    override init() {
        let configuration = WKWebExtensionController.Configuration(
            identifier: UUID(uuidString: "0A11CE00-0000-4000-8000-000000000001")!)
        let wvConfig = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        wvConfig.applicationNameForUserAgent = "Chrome/131.0.0.0 Safari/605.1.15"
        configuration.webViewConfiguration = wvConfig
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
    }

    var loadedKeys: Set<String> { Set(contexts.keys) }

    func tabAdapter(for tabID: UUID) -> OrangeExtTab {
        if let a = tabAdapters[tabID] { return a }
        let a = OrangeExtTab(host: self, tabID: tabID)
        tabAdapters[tabID] = a
        return a
    }

    // 与 Store.data.extensions 对齐：已启用且有落盘包的加载，其余卸载。
    func sync() {
        guard let store else { return }
        let wanted = store.data.extensions.filter {
            $0.enabled && ExtensionInstaller.packageURL($0.packageDir) != nil
        }
        let wantedKeys = Set(wanted.map { $0.packageDir })
        for key in Array(contexts.keys) where !wantedKeys.contains(key) {
            if let ctx = contexts.removeValue(forKey: key) { try? controller.unload(ctx) }
        }
for ext in wanted where contexts[ext.packageDir] == nil && !loadingKeys.contains(ext.packageDir) {
            loadingKeys.insert(ext.packageDir)
            Task { @MainActor in await self.load(ext) }
        }
        store.nativeExtKeys = loadedKeys
        store.nativeLoadErrors = loadErrors
    }

private func load(_ ext: BrowserExtension) async {
        defer { loadingKeys.remove(ext.packageDir) }
        guard contexts[ext.packageDir] == nil,
              let url = ExtensionInstaller.packageURL(ext.packageDir) else { return }
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: url)
            // 同步期间可能已被关掉/删掉
            guard let store, store.data.extensions.contains(where: {
                $0.packageDir == ext.packageDir && $0.enabled
            }), contexts[ext.packageDir] == nil else { return }
            let context = WKWebExtensionContext(for: webExtension)
            context.uniqueIdentifier = ext.packageDir
            // 用户主动安装即授权：请求权限与站点匹配全部授予，去广告扩展才能真拦。
            for permission in webExtension.requestedPermissions {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
for pattern in webExtension.allRequestedMatchPatterns {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
            // 可选权限/可选站点匹配也一并授予（用户主动安装），否则 AdGuard 等运行时申请不到权限等于没装
            for permission in webExtension.optionalPermissions {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            for pattern in webExtension.optionalPermissionMatchPatterns {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
            try controller.load(context)
contexts[ext.packageDir] = context
            loadErrors[ext.packageDir] = nil
            store.nativeExtKeys = loadedKeys
            store.nativeLoadErrors = loadErrors
            store.refreshInjections()
        } catch {
            // 系统框架加载失败：明示原因并回落兼容层（规则+注入），不能静默没效果
            loadErrors[ext.packageDir] = error.localizedDescription
            store?.nativeExtKeys = loadedKeys
            store?.nativeLoadErrors = loadErrors
            store?.refreshInjections()
        }
    }

    func didOpenTab(_ tabID: UUID) {
        guard let store, let tab = store.data.tabs.first(where: { $0.id == tabID }),
              !tab.isPrivate else { return }
        controller.didOpenTab(tabAdapter(for: tabID))
    }
    func didActivateTab(_ tabID: UUID) {
        guard let store, let tab = store.data.tabs.first(where: { $0.id == tabID }),
              !tab.isPrivate else { return }
        controller.didActivateTab(tabAdapter(for: tabID))
    }
    func didCloseTab(_ tabID: UUID) {
        if let a = tabAdapters.removeValue(forKey: tabID) { controller.didCloseTab(a) }
    }
    func didChangeTab(_ tabID: UUID) {
        guard tabAdapters[tabID] != nil else { return }
        controller.didChangeTabProperties([.title, .URL, .loading], for: tabAdapter(for: tabID))
    }

    // MARK: WKWebExtensionControllerDelegate
    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        [windowAdapter]
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        windowAdapter
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let store else { return completionHandler(nil, nil) }
        store.newTab(configuration.url?.absoluteString ?? "")
        guard let tab = store.activeTab else { return completionHandler(nil, nil) }
        didOpenTab(tab.id); didActivateTab(tab.id)
        completionHandler(tabAdapter(for: tab.id), nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        // 单窗口浏览器：新窗口的标签开成本窗口新标签
        if let store {
            for url in configuration.tabURLs { store.newTab(url.absoluteString) }
        }
        completionHandler(windowAdapter, nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL {
            store?.newTab(url.absoluteString)
        }
        completionHandler(nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(permissions, nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(matchPatterns, nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController,
                                presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
guard let popup = action.popupWebView else {
            return completionHandler(NSError(domain: "OrangeBrowser", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "扩展没有可显示的弹窗"]))
        }
        let vc = UIViewController()
        vc.preferredContentSize = CGSize(width: 390, height: 560)
        vc.view.backgroundColor = .systemBackground
        popup.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(popup)
        NSLayoutConstraint.activate([
            popup.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor),
            popup.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            popup.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor),
            popup.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor),
        ])
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.windows.first { $0.isKeyWindow }?.rootViewController
        var presenter = root
        while let presented = presenter?.presentedViewController { presenter = presented }
        presenter?.present(vc, animated: true)
        completionHandler(nil)
    }
}

@available(iOS 18.4, *)
@MainActor
final class OrangeExtTab: NSObject, WKWebExtensionTab {
    weak var host: OrangeWebExtensionHost?
    let tabID: UUID
    init(host: OrangeWebExtensionHost, tabID: UUID) { self.host = host; self.tabID = tabID }
    private var store: Store? { host?.store }
    private var tab: TabState? { store?.data.tabs.first { $0.id == tabID } }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        host.map { OrangeExtWindow(host: $0) }
    }
    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        store?.data.tabs.firstIndex { $0.id == tabID } ?? NSNotFound
    }
    func parentTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { nil }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { store?.tabWebViews[tabID] }
    func title(for context: WKWebExtensionContext) -> String? { tab?.title }
    func isPinned(for context: WKWebExtensionContext) -> Bool { false }
    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
    func size(for context: WKWebExtensionContext) -> CGSize { store?.tabWebViews[tabID]?.bounds.size ?? .zero }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { 1 }
    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext,
                       completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
    func url(for context: WKWebExtensionContext) -> URL? {
        if let u = store?.tabWebViews[tabID]?.url { return u }
        guard let s = tab?.url, !s.isEmpty else { return nil }
        return URL(string: s)
    }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool {
        !(store?.tabWebViews[tabID]?.isLoading ?? false)
    }
    func loadURL(_ url: URL, for context: WKWebExtensionContext,
                 completionHandler: @escaping ((any Error)?) -> Void) {
        if let store, let i = store.data.tabs.firstIndex(where: { $0.id == tabID }) {
            store.switchTab(i); store.navigate(url.absoluteString)
        }
        completionHandler(nil)
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext,
                completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { store?.tabWebViews[tabID]?.reloadFromOrigin() }
        else { store?.tabWebViews[tabID]?.reload() }
        completionHandler(nil)
    }
    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.tabWebViews[tabID]?.goBack(); completionHandler(nil)
    }
    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.tabWebViews[tabID]?.goForward(); completionHandler(nil)
    }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let store, let i = store.data.tabs.firstIndex(where: { $0.id == tabID }) {
            store.switchTab(i)
        }
        completionHandler(nil)
    }
    func isSelected(for context: WKWebExtensionContext) -> Bool { store?.activeTab?.id == tabID }
    func duplicate(using configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let store, let host else { return completionHandler(nil, nil) }
        store.newTab(tab?.url ?? "")
        guard let t = store.activeTab else { return completionHandler(nil, nil) }
        host.didOpenTab(t.id)
        completionHandler(host.tabAdapter(for: t.id), nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let store, let i = store.data.tabs.firstIndex(where: { $0.id == tabID }) {
            store.closeTab(i)
        }
        completionHandler(nil)
    }
}

@available(iOS 18.4, *)
@MainActor
final class OrangeExtWindow: NSObject, WKWebExtensionWindow {
    weak var host: OrangeWebExtensionHost?
    init(host: OrangeWebExtensionHost) { self.host = host }
    private var store: Store? { host?.store }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let store, let host else { return [] }
        return store.data.tabs.filter { !$0.isPrivate }.map { host.tabAdapter(for: $0.id) }
    }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        guard let store, let host, let tab = store.activeTab, !tab.isPrivate else { return nil }
        return host.tabAdapter(for: tab.id)
    }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func setWindowState(_ state: WKWebExtension.WindowState, for context: WKWebExtensionContext,
                        completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func frame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext,
                  completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }
}
