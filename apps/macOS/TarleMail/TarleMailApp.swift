import SwiftUI
import TMModel

@main
struct TarleMailApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Tarle Mail")
                .accessibilityIdentifier("placeholder-\(SystemRole.inbox.rawValue)")
        }
    }
}
