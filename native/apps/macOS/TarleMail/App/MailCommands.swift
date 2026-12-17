import SwiftUI
import TMFeatures

/// The menu bar of plans/01 section 2.
struct MailCommands: Commands {
    let app: AppModel
    @FocusedValue(MailWindowModel.self) private var window
    @FocusedValue(ComposerModel.self) private var composer
    @FocusedValue(ComposerEditorState.self) private var editor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(ListPreference.showsConversationsKey) private var showsConversations = false
    @AppStorage(LocalPreference.previewLinesKey) private var previewLines = 2

    private var context: CommandContext {
        CommandContext(
            openCompose: { openWindow(value: $0) }, openSettings: { openSettings() },
            openMessage: { openWindow(value: $0) }, chooseFolder: { AttachmentFolderPicker.choose() })
    }

    private func run(_ command: MailCommand) {
        window?.run(command, in: context)
    }

    private func enabled(_ command: MailCommand) -> Bool {
        window?.isEnabled(command) == true
    }

    private func perform(_ action: MailAction) {
        window?.perform(action)
    }

    private var snoozeTitle: LocalizedStringKey { window?.isSnoozedList == true ? "Unsnooze" : "Snooze" }

    private var notesTitle: LocalizedStringKey { window?.isNotesShown == true ? "Hide Notes" : "Show Notes" }
    private var assistantTitle: LocalizedStringKey { window?.isAssistantShown == true ? "Hide Assistant" : "Show Assistant" }

    private var snoozeEnabled: Bool {
        guard let window else { return false }
        return window.isSnoozedList ? window.unsnoozeAvailability().isEnabled : window.snoozeAvailability().isEnabled
    }

    private func available(_ action: MailAction) -> Bool {
        window?.availability(of: action).isEnabled == true
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { newMessage() }
                .keyboardShortcut("n")
                .disabled(!enabled(.newMessage) && composer == nil)
            Button("New Window") { openWindow(id: MainWindowID.main) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Add Account…") { app.isAddingAccount = true }
            Button("Save Attachments…") { run(.saveAttachments) }
                .disabled(!enabled(.saveAttachments))
            Button("Save All Attachments to Drive") { window?.saveAttachmentsToDrive() }
                .disabled(window?.canSaveAttachmentsToDrive != true)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find") { run(.search("")) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(window == nil)
            Button("Command Palette…") { window?.isPaletteShown = true }
                .keyboardShortcut("k")
                .disabled(window == nil)
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Conversations", isOn: $showsConversations)
            Picker("Preview Lines", selection: $previewLines) {
                ForEach(ListPreference.previewLineChoices, id: \.self) { count in
                    Text(String(count)).tag(count)
                }
            }
            .pickerStyle(.menu)
            Button(notesTitle) { run(.toggleNotes) }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!enabled(.toggleNotes))
            Button(assistantTitle) { run(.toggleAssistant) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!enabled(.toggleAssistant))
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
            Button("Get All New Mail") { run(.fetchAll) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!enabled(.fetchAll))
            Button("New Folder…") { window?.beginNewFolder() }
                .disabled(window?.canCreateFolder != true)
        }

        CommandMenu("Message") {
            Button("Reply") { run(.reply) }
                .keyboardShortcut("r")
                .disabled(!enabled(.reply))
            Button("Reply All") { run(.replyAll) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!enabled(.replyAll))
            Button("Forward") { run(.forward) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!enabled(.forward))
            Button("Send") {
                if let composer { Task { await composer.send() } }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(composer?.canSend != true)
            Divider()
            Button("Archive") { perform(.archive) }
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(!available(.archive))
            Button("Delete") { perform(.delete) }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!available(.delete))
            Button("Mark as Spam") { perform(.markSpam) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(!available(.markSpam))
            Button("Not Spam") { perform(.notSpam) }
                .disabled(!available(.notSpam))
            Menu("Move to") {
                ForEach(window?.moveTargets() ?? []) { entry in
                    let id = SidebarRow.folderID(entry)
                    Button(entry.title) { perform(.move(to: id)) }
                        .disabled(!available(.move(to: id)))
                }
            }
            .disabled((window?.moveTargets() ?? []).isEmpty)
            Button((window?.flagAction()).map(Self.flagTitle) ?? "Flag") { run(.toggleFlag) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!enabled(.toggleFlag))
            Button((window?.readAction()).map(Self.readTitle) ?? "Mark as Read") { run(.toggleRead) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!enabled(.toggleRead))
            Menu(snoozeTitle) {
                if let window { SnoozeMenuItems(model: window) }
            }
            .disabled(!snoozeEnabled)
            Menu("Remind If No Reply") {
                if let window { FollowUpMenuItems(model: window) }
            }
            .disabled(window?.followUpAvailability().isEnabled != true)
            Divider()
            Button("Open in New Window") { run(.openInWindow) }
                .keyboardShortcut("o")
                .disabled(!enabled(.openInWindow))
            Button("View Original") { run(.viewOriginal) }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(!enabled(.viewOriginal))
        }

        CommandMenu("Administration") {
            Button("Unlock Administration…") { window?.showAdmin(window?.adminArea ?? .users) }
                .disabled(window?.adminWorkspace?.gate != .locked)
            Button("Lock Administration") {
                if let admin = window?.adminWorkspace { Task { await admin.lock() } }
            }
            .keyboardShortcut("l", modifiers: [.command, .control])
            .disabled(window?.adminWorkspace?.gate != .open)
        }

        CommandMenu("Format") {
            Button("Bold") { editor?.toggleBold() }
                .keyboardShortcut("b")
                .disabled(editor == nil)
            Button("Italic") { editor?.toggleItalic() }
                .keyboardShortcut("i")
                .disabled(editor == nil)
            Button("Underline") { editor?.toggleUnderline() }
                .keyboardShortcut("u")
                .disabled(editor == nil)
            Button("Strikethrough") { editor?.toggleStrikethrough() }
                .disabled(editor == nil)
            Divider()
            Button("List") { editor?.toggle(.bullet) }
                .disabled(editor == nil)
            Button("Numbered List") { editor?.toggle(.numbered) }
                .disabled(editor == nil)
            Button("Quote") { editor?.toggle(.quote) }
                .disabled(editor == nil)
            Button("Link…") { editor?.linkRequest = true }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(editor == nil)
        }
    }

    private func newMessage() {
        if enabled(.newMessage) {
            run(.newMessage)
        } else if let composer {
            openWindow(value: ComposeRequest.new(accountID: composer.session.id.rawValue))
        }
    }

    private static func flagTitle(_ action: MailAction) -> LocalizedStringKey {
        ActionPresentation.title(of: action)
    }

    private static func readTitle(_ action: MailAction) -> LocalizedStringKey {
        ActionPresentation.title(of: action)
    }
}
