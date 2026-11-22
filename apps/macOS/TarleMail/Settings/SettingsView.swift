import SwiftUI

/// The settings window (plans/01 section 2). The other tabs arrive with their work packages.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Accounts", systemImage: "person.crop.circle") {
                AccountsSettingsView()
            }
            Tab("Keyboard", systemImage: "keyboard") {
                KeyboardSettingsView()
            }
        }
        .scenePadding()
        .frame(width: 640, height: 440)
    }
}
