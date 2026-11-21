import SwiftUI

@main
struct TarleMailmacOSApp: App {
    @StateObject private var store = MailStore()

    var body: some Scene {
        WindowGroup {
            MailRootView()
                .environmentObject(store)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1150, height: 750)
    }
}
