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

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum MainWindowID {
    static let main = "main"
}
