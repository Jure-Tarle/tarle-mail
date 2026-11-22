import SwiftUI

/// The menu bar of plans/01 section 2. What the app cannot do yet is in the menu and disabled, so the shortcuts are
/// reserved and the menu does not change shape when the functions arrive.
struct MailCommands: Commands {
    let app: AppModel
    @FocusedValue(MailWindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") {}
                .keyboardShortcut("n")
                .disabled(true)
            Button("New Window") { openWindow(id: MainWindowID.main) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Add Account…") { app.isAddingAccount = true }
            Button("Save Attachments…") {}
                .disabled(true)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find") {}
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(true)
            Button("Command Palette…") {}
                .keyboardShortcut("k")
                .disabled(true)
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Conversations", isOn: .constant(false))
                .disabled(true)
            Menu("Preview Lines") {
                ForEach(0...3, id: \.self) { count in
                    Button(String(count)) {}
                }
            }
            .disabled(true)
            Divider()
            Button("Focus Sidebar") { window?.focusRequest = .sidebar }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .disabled(window == nil)
            Button("Focus Message List") { window?.focusRequest = .list }
                .keyboardShortcut("2", modifiers: [.command, .option])
                .disabled(window == nil)
            Button("Focus Reader") { window?.focusRequest = .reader }
                .keyboardShortcut("3", modifiers: [.command, .option])
                .disabled(window == nil)
        }

        CommandMenu("Mailbox") {
            Button("Get All New Mail") { window?.fetchAll() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(window == nil)
            Button("New Folder…") {}
                .disabled(true)
        }

        CommandMenu("Message") {
            Button("Reply") {}
                .keyboardShortcut("r")
                .disabled(true)
            Button("Reply All") {}
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(true)
            Button("Forward") {}
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(true)
            Button("Send") {}
                .keyboardShortcut(.return)
                .disabled(true)
            Divider()
            Button("Archive") {}
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(true)
            Button("Delete") {}
                .keyboardShortcut(.delete)
                .disabled(true)
            Button("Mark as Spam") {}
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(true)
            Button("Flag") {}
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(true)
            Button("Mark as Read/Unread") {}
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(true)
            Button("Snooze…") {}
                .disabled(true)
            Divider()
            Button("View Original") {}
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(true)
        }

        CommandMenu("Format") {
            Button("Bold") {}
                .keyboardShortcut("b")
                .disabled(true)
            Button("Italic") {}
                .keyboardShortcut("i")
                .disabled(true)
            Button("List") {}
                .disabled(true)
            Button("Link…") {}
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(true)
        }
    }
}
