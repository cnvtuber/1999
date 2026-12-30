import SwiftUI

@main struct LuluApp: App {
    @StateObject var store = Store()
    var body: some Scene {
        WindowGroup {
            BrowserView().environmentObject(store)
                .onOpenURL { url in
                    if url.scheme == "http" || url.scheme == "https" { store.navigate(url.absoluteString) }
                    else if let host = url.host { store.navigate("https://" + host + url.path) }
                }
        }
    }
}
