import SwiftUI

/// Settings › Keyboard: the single keys of the web app, off until the user turns them on (plans/01 M4.4).
struct KeyboardSettingsView: View {
    @AppStorage(WebShortcuts.defaultsKey) private var webShortcuts = false

    var body: some View {
        Form {
            Section {
                Toggle("Use single-key shortcuts like the web app", isOn: $webShortcuts)
                    .accessibilityIdentifier("settings.webShortcuts")
                Text("The keys work while the message list has the keyboard focus. The menu shortcuts always work.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Keys") {
                ForEach(WebShortcuts.reference, id: \.keys) { entry in
                    LabeledContent {
                        Text(verbatim: entry.keys)
                            .font(.body.monospaced())
                    } label: {
                        Text(verbatim: entry.title)
                    }
                    .opacity(webShortcuts ? 1 : 0.5)
                }
            }
        }
        .formStyle(.grouped)
    }
}
