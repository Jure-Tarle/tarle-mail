import SwiftUI

@main
struct TarleMailiOSApp: App {
    @StateObject private var store = MailStore()

    var body: some Scene {
        WindowGroup {
            MailRootView().environmentObject(store)
        }
    }
}
