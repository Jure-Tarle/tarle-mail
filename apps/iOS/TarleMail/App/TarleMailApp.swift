import SwiftUI

@main
struct TarleMailApp: App {
    @State private var container = AppContainer()

    var body: some Scene {
        WindowGroup {
            RootView(container: container)
                .environment(container.environment)
                .environment(container.lock)
        }
    }
}
