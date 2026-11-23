import SwiftUI

@main
struct TarleMailApp: App {
    @State private var container = AppContainer()

    var body: some Scene {
        WindowGroup {
            RootView(container: container)
                .environment(container.environment)
                .environment(container.lock)
                .environment(container.toasts)
                .environment(container.compose)
                .environment(container.preferences)
                .environment(container.drive)
                .environment(container.admin)
        }
        // The composer on the iPad: one window per message, opened with the request as its value (plans/02 I5.1).
        WindowGroup("New Message", id: "compose", for: ComposeRequest.self) { $request in
            if let request {
                ComposeWindowRoot(container: container, request: request)
                    .environment(container.environment)
                    .environment(container.lock)
                    .environment(container.toasts)
                    .environment(container.compose)
                    .environment(container.preferences)
            }
        }
    }
}
