import SwiftUI

@main struct LuluApp: App {
    @StateObject var store = Store()
    var body: some Scene { WindowGroup { BrowserView().environmentObject(store) } }
}
