import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMServerAPI

// Signature and auto-reply of one mailbox (plans/01 M6.7). Changing them needs full access to the mailbox: others see
// the values and a note.

/// A rich text editor for a stored HTML field with the formatting bar of the composer. The HTML goes through the mail
/// sanitizer before it is shown and before it is sent back, so what the server stores is what the preview shows.
struct RichHTMLEditor: View {
    @Binding var html: String
    @State private var editor = ComposerEditorState()
    @State private var seed = AttributedString()
    @State private var original = ""
    /// The last HTML the editor wrote itself; a different value from outside (Revert) is loaded into the editor.
    @State private var emitted = ""
    @Environment(\.fontResolutionContext) private var fontContext

    var body: some View {
        VStack(spacing: 0) {
            FormattingBar(editor: editor)
            Divider()
            TextEditor(text: $editor.text, selection: $editor.selection)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 6)
        }
        .onAppear(perform: load)
        .onChange(of: editor.text) { _, new in
            editor.fontContext = fontContext
            if new == seed {
                html = original
            } else {
                html = new.characters.isEmpty ? "" : HTMLSanitizer.sanitize(RichText.html(from: new, context: fontContext)).html
            }
            emitted = html
        }
        .onChange(of: html) { _, new in
            if new != emitted { load() }
        }
    }
}

extension RichHTMLEditor {
    private func load() {
        editor.fontContext = fontContext
        original = html
        emitted = html
        editor.load(html: HTMLSanitizer.sanitize(html).html)
        seed = editor.text
    }
}

/// How stored HTML looks after the sanitizer.
struct SanitizedPreview: View {
    let html: String

    var body: some View {
        let text = RichText.attributed(fromHTML: HTMLSanitizer.sanitize(html).html)
        if text.characters.isEmpty {
            Text("Nothing to show.")
                .foregroundStyle(TMColor.secondaryLabel)
        } else {
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Signature

struct SignatureSettingsPane: View {
    let session: AccountSession

    var body: some View {
        MailboxPane(session: session) { mailbox in
            SignatureEditor(session: session, mailbox: mailbox)
        }
        .accessibilityIdentifier("settings.signatures")
    }
}

private struct SignatureEditor: View {
    let mailbox: MailboxInfo
    @State private var model: MailboxSettingsModel

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.mailbox = mailbox
        _model = State(initialValue: MailboxSettingsModel(session: session, mailboxID: mailbox.id))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { settings in
            SignatureForm(mailbox: mailbox, settings: settings, model: model)
        }
    }
}

private struct SignatureForm: View {
    let mailbox: MailboxInfo
    let settings: MailboxSettings
    let model: MailboxSettingsModel
    /// Seeded once from the stored signature; the editor changes it from there.
    @State private var html: String
    @State private var saved = 0

    init(mailbox: MailboxInfo, settings: MailboxSettings, model: MailboxSettingsModel) {
        self.mailbox = mailbox
        self.settings = settings
        self.model = model
        _html = State(initialValue: settings.signature ?? "")
    }

    private var changed: Bool { html != (settings.signature ?? "") }

    var body: some View {
        Form {
            Section {
                RichHTMLEditor(html: $html)
                    .frame(minHeight: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TMColor.separator))
                    .disabled(!mailbox.canManage)
                    .accessibilityLabel("Signature")
                    .accessibilityIdentifier("settings.signature.editor")
            } header: {
                Text("Signature")
            } footer: {
                if mailbox.canManage {
                    Text("Added to new messages written from this mailbox.")
                } else {
                    ReadOnlyNote()
                }
            }
            Section("Preview") {
                SanitizedPreview(html: html)
                    .accessibilityIdentifier("settings.signature.preview")
            }
            Section {
                HStack {
                    SavedBadge(count: saved)
                    Spacer()
                    Button("Revert") { html = settings.signature ?? "" }
                        .disabled(!changed)
                    Button("Save") {
                        Task { if await model.saveSignature(html: html) { saved += 1 } }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!mailbox.canManage || !changed || model.loadable.isSaving)
                    .accessibilityIdentifier("settings.signature.save")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Auto-reply

struct AutoReplySettingsPane: View {
    let session: AccountSession

    var body: some View {
        MailboxPane(session: session) { mailbox in
            AutoReplyEditor(session: session, mailbox: mailbox)
        }
        .accessibilityIdentifier("settings.autoReply")
    }
}

private struct AutoReplyEditor: View {
    let mailbox: MailboxInfo
    @State private var model: MailboxSettingsModel

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.mailbox = mailbox
        _model = State(initialValue: MailboxSettingsModel(session: session, mailboxID: mailbox.id))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { settings in
            AutoReplyForm(mailbox: mailbox, settings: settings, model: model)
        }
    }
}

private struct AutoReplyForm: View {
    let mailbox: MailboxInfo
    let settings: MailboxSettings
    let model: MailboxSettingsModel
    @State private var enabled: Bool
    @State private var subject: String
    @State private var message: String
    @State private var saved = 0

    init(mailbox: MailboxInfo, settings: MailboxSettings, model: MailboxSettingsModel) {
        self.mailbox = mailbox
        self.settings = settings
        self.model = model
        _enabled = State(initialValue: settings.autoReplyEnabled)
        _subject = State(initialValue: settings.autoReplySubject)
        _message = State(initialValue: settings.autoReplyBody)
    }

    private var changed: Bool {
        enabled != settings.autoReplyEnabled || subject != settings.autoReplySubject || message != settings.autoReplyBody
    }

    var body: some View {
        Form {
            Section {
                Toggle("Auto-reply", isOn: $enabled)
                    .accessibilityIdentifier("settings.autoReply.toggle")
            } footer: {
                if mailbox.canManage {
                    Text("Answers mail that arrives in this mailbox while it is on.")
                } else {
                    ReadOnlyNote()
                }
            }
            Section("Subject") {
                TextField("Subject", text: $subject)
                    .labelsHidden()
                    .accessibilityIdentifier("settings.autoReply.subject")
            }
            Section("Message") {
                TextEditor(text: $message)
                    .font(.body)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("settings.autoReply.body")
            }
            Section {
                HStack {
                    SavedBadge(count: saved)
                    Spacer()
                    Button("Revert") {
                        enabled = settings.autoReplyEnabled
                        subject = settings.autoReplySubject
                        message = settings.autoReplyBody
                    }
                    .disabled(!changed)
                    Button("Save") {
                        Task { if await model.saveAutoReply(enabled: enabled, subject: subject, message: message) { saved += 1 } }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!mailbox.canManage || !changed || model.loadable.isSaving)
                    .accessibilityIdentifier("settings.autoReply.save")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(!mailbox.canManage)
    }
}
