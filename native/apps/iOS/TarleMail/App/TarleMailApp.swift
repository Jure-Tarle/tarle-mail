import SwiftUI

@main
struct TarleMailApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var container = AppContainer.shared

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
                .environment(container.storagePreferences)
                .environment(container.storage)
                .environment(container.notificationPreferences)
                .environment(container.pushRegistrar)
                .environment(container.notificationPrompt)
                .environment(container.notificationRoutes)
        }
        .commands { MailCommands() }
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
