import SwiftUI

@main
struct TarleMailApp: App {
    @State private var model = AppModel.make()

    var body: some Scene {
        WindowGroup(id: MainWindowID.main) {
            RootView()
                .environment(model)
                .task { await model.restore() }
        }
        .commands {
            SidebarCommands()
            MailCommands(app: model)
        }

        WindowGroup("New Message", for: ComposeRequest.self) { $request in
            if let request {
                ComposerWindow(request: request)
                    .environment(model)
            }
        }
        .defaultSize(width: 680, height: 560)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum MainWindowID {
    static let main = "main"
}
