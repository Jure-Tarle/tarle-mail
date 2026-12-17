import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI
import UniformTypeIdentifiers

/// One message being written (plans/01 M5.1 to M5.4): sender, recipients, subject, the rich text editor with its
/// formatting bar, attachments, autosave state and the send banner.
struct ComposerView: View {
    @Bindable var model: ComposerModel
    let request: ComposeRequest
    let snapshots: ComposeSnapshotStore

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.fontResolutionContext) private var fontContext
    @State private var editor = ComposerEditorState()
    @State private var intake = AttachmentIntake()
    @State private var showsCopies = false
    @State private var isImporting = false
    @State private var isScheduling = false
    /// "Remind if no reply": days after the send, nil for no reminder.
    @State private var followUpDays: Int?
    @State private var reminderStatus: String?
    /// Settings › Compose: a new message goes out as plain text, so there is no formatting bar.
    @State private var isPlain = LocalPreference.composeFormat() == .plain
    @State private var loadedText: AttributedString?
    @State private var pushedHTML = ""
    @State private var initialKey: String?
    @State private var rewriter: RewriteModel?
    /// Where the passage being rewritten sits in the body, and what it said.
    @State private var rewriteTarget: (offset: Int, original: String)?
    @State private var rewriteNotice: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !isPlain {
                FormattingBar(editor: editor)
                Divider()
            }
            if let rewriter {
                RewriteSuggestionView(model: rewriter) { applyRewrite($0) }
                    .padding(8)
            }
            if let rewriteNotice {
                Label(rewriteNotice, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            TextEditor(text: $editor.text, selection: $editor.selection)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 8)
                .accessibilityLabel("Message body")
                .accessibilityIdentifier("composer.body")
            ComposerAttachmentsView(model: model, intake: intake)
            SendStatusBar(model: model, showsConflict: false)
            if let reminderStatus {
                Label(reminderStatus, systemImage: "bell")
                    .font(.footnote)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("composer.reminderStatus")
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .navigationTitle(model.subject.isEmpty ? String(localized: "New Message") : model.subject)
        .toolbar { toolbar }
        .focusedSceneValue(model)
        .focusedSceneValue(editor)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await intake.add(urls: urls, to: model) }
            return !urls.isEmpty
        }
        .onPasteCommand(of: [.fileURL, .image]) { providers in
            Task { await intake.add(providers: providers, to: model) }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await intake.add(urls: urls, to: model) } }
        }
        .onAppear(perform: loadEditor)
        .onChange(of: editor.text) { _, text in
            guard text != loadedText else { return }
            editor.fontContext = fontContext
            let html = isPlain ? "" : editor.html
            pushedHTML = html
            model.setBody(html: html, text: editor.plain)
        }
        .onChange(of: model.htmlBody) { _, html in
            // The model changed the body itself (a new sender swaps the signature).
            guard html != pushedHTML else { return }
            load(html: html)
        }
        .alert("Draft Changed on Another Device", isPresented: Binding(get: { model.conflict != nil }, set: { _ in })) {
            Button("Keep This Version") { Task { await model.resolveConflict(.keepMine) } }
                .accessibilityIdentifier("composer.conflict.keep")
            Button("Load Other Version") { Task { await model.resolveConflict(.loadTheirs) } }
                .accessibilityIdentifier("composer.conflict.load")
        } message: {
            if let conflict = model.conflict {
                Text("This draft was changed on another device at \(conflict.savedAt.formatted(date: .abbreviated, time: .shortened)). Keep the version in this window, or load the other one?")
            }
        }
        .onChange(of: model.sendState) { _, state in
            switch state {
            case .sent:
                snapshots.remove(request.id, account: request.accountID)
                Task {
                    if let days = followUpDays { await armReminder(days: days) }
                    try? await Task.sleep(for: .seconds(1.2))
                    dismiss()
                }
            case .scheduled:
                snapshots.remove(request.id, account: request.accountID)
            default:
                break
            }
        }
        .task(id: snapshotKey) {
            guard let initialKey, snapshotKey != initialKey, model.sendState == .editing else { return }
            try? await Task.sleep(for: .milliseconds(700))
            // A composer of an account that signed out meanwhile saves nothing.
            guard !Task.isCancelled, app.environment.session(for: AccountID(rawValue: request.accountID)) != nil,
                let draft = model.makeDraft()
            else { return }
            snapshots.save(draft, for: request.id, account: request.accountID)
        }
        .onDisappear {
            let model = model
            Task {
                await model.autosaveIfNeeded()
                model.close()
            }
        }
        .accessibilityIdentifier("composer")
    }

    // MARK: Loading

    private func loadEditor() {
        editor.fontContext = fontContext
        let html = model.htmlBody
        if html.isEmpty, !model.textBody.isEmpty {
            load(html: model.textBody.split(separator: "\n", omittingEmptySubsequences: false)
                .map { "<div>\($0.isEmpty ? "<br>" : RichText.escape(String($0)))</div>" }.joined())
        } else {
            load(html: html)
        }
        initialKey = snapshotKey
    }

    private func load(html: String) {
        editor.load(html: html)
        loadedText = editor.text
        pushedHTML = html
    }

    // MARK: Rewrite with AI

    /// Rewrites the selection, or without one the part of the body the user wrote (not the quoted original).
    private func startRewrite(_ action: AgentRewriteAction, language: String?) {
        rewriteNotice = nil
        guard let mailboxID = model.selectedIdentityID?.mailboxId else { return }
        let characters = editor.text.characters
        var offset = 0
        var length = RewriteModel.ownLength(of: String(characters), openedWith: loadedText.map { String($0.characters) } ?? "")
        if case .ranges(let ranges) = editor.selection.indices(in: editor.text), let range = ranges.ranges.first, !range.isEmpty {
            offset = characters.distance(from: characters.startIndex, to: range.lowerBound)
            length = characters.distance(from: range.lowerBound, to: range.upperBound)
        }
        let start = characters.index(characters.startIndex, offsetBy: offset)
        let original = String(characters[start..<characters.index(start, offsetBy: length)])
        guard RewriteModel.canRewrite(original) else {
            rewriteNotice = String(localized: "Write or select some text to rewrite.")
            return
        }
        let rewriter = rewriter ?? RewriteModel(api: model.session.services.api.agent, mailboxID: mailboxID)
        self.rewriter = rewriter
        rewriteTarget = (offset, original)
        Task { await rewriter.rewrite(original, action: action, language: language) }
    }

    /// Puts the suggestion in place of the passage, if the passage is still there unchanged.
    private func applyRewrite(_ rewritten: String) {
        guard let target = rewriteTarget else { return }
        rewriteTarget = nil
        let characters = editor.text.characters
        let moved = String(localized: "The text changed in the meantime. Rewrite it again.")
        guard characters.count >= target.offset + target.original.count else {
            rewriteNotice = moved
            return
        }
        let start = characters.index(characters.startIndex, offsetBy: target.offset)
        let end = characters.index(start, offsetBy: target.original.count)
        guard String(characters[start..<end]) == target.original else {
            rewriteNotice = moved
            return
        }
        // The model drops surrounding blank lines; the gap to the quoted original stays.
        let trailing = String(target.original.reversed().prefix { $0.isWhitespace }.reversed())
        editor.text.replaceSubrange(start..<end, with: AttributedString(rewritten.trimmingCharacters(in: .whitespacesAndNewlines) + trailing))
    }

    /// The sent message now exists on the server: ask it for the reminder.
    private func armReminder(days: Int) async {
        guard let emailID = model.makeDraft()?.emailId,
            (try? await model.session.services.api.mailExtras.armFollowUp(messageID: emailID, days: days)) != nil
        else {
            reminderStatus = String(localized: "The reminder could not be set.")
            return
        }
        reminderStatus = String(localized: "Reminder set.")
    }

    /// A template goes in after what is written; the subject only when there is none yet.
    private func insert(_ template: MessageTemplate) {
        if model.subject.isEmpty, let subject = template.subject { model.subject = subject }
        if !editor.text.characters.isEmpty, editor.text.characters.last != "\n" { editor.text.append(AttributedString("\n")) }
        editor.text.append(template.insertedText)
    }

    private var snapshotKey: String {
        ([model.htmlBody, model.subject, model.selectedIdentityID?.encoded ?? ""] + (model.to + model.cc + model.bcc).map(\.id))
            .joined(separator: "\u{1F}")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            fromRow
            RecipientFieldView(title: "To", field: .to, model: model, identifier: "composer.to")
            if showsCopies || !model.cc.isEmpty || !model.bcc.isEmpty {
                RecipientFieldView(title: "Cc", field: .cc, model: model, identifier: "composer.cc")
                RecipientFieldView(title: "Bcc", field: .bcc, model: model, identifier: "composer.bcc")
            }
            HStack(spacing: 8) {
                Text("Subject")
                    .foregroundStyle(TMColor.secondaryLabel)
                    .frame(width: 52, alignment: .trailing)
                TextField("", text: $model.subject)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Subject")
                    .accessibilityIdentifier("composer.subject")
                if !(showsCopies || !model.cc.isEmpty || !model.bcc.isEmpty) {
                    Button("Cc/Bcc") { showsCopies = true }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .accessibilityIdentifier("composer.showCopies")
                }
            }
        }
        .font(.body)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var fromRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("From")
                .foregroundStyle(TMColor.secondaryLabel)
                .frame(width: 52, alignment: .trailing)
            if model.identities.isEmpty {
                Text(verbatim: model.identityFailure?.message ?? String(localized: "No sender is available for this account."))
                    .foregroundStyle(TMColor.danger)
                    .accessibilityIdentifier("composer.noIdentity")
            } else {
                Picker("From", selection: Binding(
                    get: { model.selectedIdentityID },
                    set: { if let id = $0 { model.selectIdentity(id) } })
                ) {
                    ForEach(model.identities) { identity in
                        Text(verbatim: identity.name.isEmpty ? identity.email : "\(identity.name) <\(identity.email)>")
                            .tag(Optional(identity.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("composer.from")
            }
            if model.sendsOnBehalf, let identity = model.selectedIdentity {
                Label("Sent on behalf of \(identity.email)", systemImage: "person.badge.shield.checkmark")
                    .font(.caption)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("composer.onBehalf")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .status) { saveIndicator }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Attach", systemImage: "paperclip") { isImporting = true }
                .help("Attach files")
                .accessibilityIdentifier("composer.attach")
            if model.session.features.agent {
                Menu {
                    RewriteMenuContent { startRewrite($0, language: $1) }
                } label: {
                    Label("Rewrite with AI", systemImage: "sparkles")
                }
                .help("Rewrite the selection, or what you wrote, with the assistant")
                .accessibilityIdentifier("composer.rewrite")
            }
            if model.session.features.extras {
                TemplatesMenu(session: model.session) { insert($0) }
                FollowUpMenu(days: $followUpDays)
            }
            Button("Schedule", systemImage: "clock") { isScheduling = true }
                .disabled(!model.canSend || !model.session.features.extras)
                .help(scheduleHelp)
                .popover(isPresented: $isScheduling) {
                    ScheduleSendView(model: model, followUpDays: followUpDays) { isScheduling = false }
                }
                .accessibilityIdentifier("composer.schedule")
            Button("Send", systemImage: "paperplane") { Task { await model.send() } }
                .disabled(!model.canSend)
                .help(sendHelp)
                .accessibilityIdentifier("composer.send")
        }
    }

    @ViewBuilder
    private var saveIndicator: some View {
        if let failure = model.saveFailure {
            Label("Draft not saved", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(TMColor.danger)
                .help(failure.message)
                .accessibilityIdentifier("composer.saveState")
        } else if let saved = model.lastSavedAt {
            Text("Draft saved \(saved.formatted(date: .omitted, time: .shortened))")
                .font(.caption)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("composer.saveState")
        }
    }

    private var sendHelp: String {
        ComposerIssueText.explanation(for: model.issues) ?? String(localized: "Send the message (⌘↩)")
    }

    private var scheduleHelp: String {
        if !model.session.features.extras { return String(localized: "Scheduled send needs a sign-in with the extras permission.") }
        return ComposerIssueText.explanation(for: model.issues) ?? String(localized: "Send the message later")
    }
}

/// Why a message cannot be sent yet, for the tooltip of the disabled Send button.
enum ComposerIssueText {
    static func explanation(for issues: [ComposerIssue]) -> String? {
        guard let issue = issues.first else { return nil }
        switch issue {
        case .noIdentity: return String(localized: "Choose a sender that may send mail.")
        case .noRecipient: return String(localized: "Add a recipient.")
        case .invalidRecipient(let address): return String(localized: "“\(address)” is not a valid address.")
        case .attachmentUploading(let name): return String(localized: "“\(name)” is still uploading.")
        case .attachmentOverLimit(let name): return String(localized: "“\(name)” is too large. Remove it or send it as a Drive link.")
        }
    }
}

// MARK: - Formatting bar

struct FormattingBar: View {
    @Bindable var editor: ComposerEditorState
    @State private var isLinking = false
    @State private var linkText = ""

    var body: some View {
        HStack(spacing: 2) {
            toggle("Bold", "bold", isOn: editor.isBold, id: "bold") { editor.toggleBold() }
            toggle("Italic", "italic", isOn: editor.isItalic, id: "italic") { editor.toggleItalic() }
            toggle("Underline", "underline", isOn: editor.isUnderlined, id: "underline") { editor.toggleUnderline() }
            toggle("Strikethrough", "strikethrough", isOn: editor.isStruckThrough, id: "strike") { editor.toggleStrikethrough() }
            Divider().frame(height: 16).padding(.horizontal, 4)
            toggle("Bulleted List", "list.bullet", isOn: false, id: "bullets") { editor.toggle(.bullet) }
            toggle("Numbered List", "list.number", isOn: false, id: "numbers") { editor.toggle(.numbered) }
            toggle("Quote", "text.quote", isOn: false, id: "quote") { editor.toggle(.quote) }
            toggle("Link…", "link", isOn: editor.link != nil, id: "link") {
                linkText = editor.link?.absoluteString ?? "https://"
                isLinking = true
            }
            .popover(isPresented: $isLinking) { linkEditor }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .onChange(of: editor.linkRequest) { _, requested in
            guard requested else { return }
            editor.linkRequest = false
            linkText = editor.link?.absoluteString ?? "https://"
            isLinking = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.formatting")
    }

    private func toggle(_ title: LocalizedStringKey, _ symbol: String, isOn: Bool, id: String, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in action() })) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .help(Text(title))
        .accessibilityIdentifier("composer.format.\(id)")
    }

    private var linkEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Link").font(.headline)
            TextField("Address", text: $linkText)
                .frame(width: 260)
                .onSubmit(apply)
                .accessibilityIdentifier("composer.linkField")
            HStack {
                if editor.link != nil {
                    Button("Remove Link") {
                        editor.setLink(nil)
                        isLinking = false
                    }
                }
                Spacer()
                Button("Cancel") { isLinking = false }
                    .keyboardShortcut(.cancelAction)
                Button("Apply", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(Self.url(from: linkText) == nil)
            }
        }
        .padding(14)
    }

    private func apply() {
        guard let url = Self.url(from: linkText) else { return }
        editor.setLink(url)
        isLinking = false
    }

    /// Only web and mail links go into a message.
    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            ["http", "https", "mailto"].contains(scheme), url.host() != nil || scheme == "mailto"
        else { return nil }
        return url
    }
}

// MARK: - Scheduled send

private struct ScheduleSendView: View {
    let model: ComposerModel
    let followUpDays: Int?
    let done: () -> Void
    @State private var date = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date.now.addingTimeInterval(86_400)) ?? Date.now.addingTimeInterval(86_400)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Later").font(.headline)
            DatePicker("Send on", selection: $date, in: Date.now.addingTimeInterval(60)...)
                .datePickerStyle(.field)
                .accessibilityIdentifier("composer.scheduleDate")
            if let followUpDays {
                Label("A reminder is set for \(followUpDays) days after it is sent.", systemImage: "bell")
                    .font(.footnote)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            HStack {
                Spacer()
                Button("Cancel", action: done)
                    .keyboardShortcut(.cancelAction)
                Button("Schedule") {
                    Task {
                        await model.schedule(at: date, followUpDays: followUpDays)
                        done()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("composer.scheduleConfirm")
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
