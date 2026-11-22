import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMModel
import TMServerAPI

// Signature, auto-reply and routing rules of one mailbox (plans/02 I6.7). Changing them needs full access to the
// mailbox: others see the values and a note, and the server's 404 is never the first thing they meet.

/// A rich-text editor for a stored HTML field. The HTML goes through the mail sanitizer before it is shown and before
/// it is sent back, so what the server stores is what the preview shows.
struct RichHTMLEditor: View {
    @Binding var html: String
    @State private var text: AttributedString
    @State private var selection = AttributedTextSelection()
    private let seed: AttributedString
    private let original: String
    @Environment(\.fontResolutionContext) private var fontContext

    init(html: Binding<String>) {
        let initial = RichText.attributed(fromHTML: HTMLSanitizer.sanitize(html.wrappedValue).html)
        _html = html
        original = html.wrappedValue
        seed = initial
        _text = State(initialValue: initial)
    }

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .onChange(of: text) { _, new in
                if new == seed {
                    html = original
                } else {
                    html = new.characters.isEmpty ? "" : HTMLSanitizer.sanitize(RichText.html(from: new, context: fontContext)).html
                }
            }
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
        }
    }
}

private struct ReadOnlyNote: View {
    var body: some View {
        Label("You can read this, but only people with full access to the mailbox can change it.", systemImage: "lock")
            .font(TMTypography.secondary)
            .foregroundStyle(TMColor.secondaryLabel)
    }
}

// MARK: Signature

struct SignatureSettingsScreen: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    @State private var model: Loadable<MailboxSettings>

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.session = session
        self.mailbox = mailbox
        _model = State(initialValue: Loadable { try await session.services.api.settings.mailbox(id: mailbox.id) })
    }

    var body: some View {
        LoadablePane(model: model) { settings in
            SignatureForm(session: session, mailbox: mailbox, settings: settings, model: model)
        }
        .navigationTitle(mailbox.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SignatureForm: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    let settings: MailboxSettings
    let model: Loadable<MailboxSettings>
    /// Seeded once from the stored signature; the editor changes it from there.
    @State private var html: String
    @State private var saved = 0
    @Environment(\.dismiss) private var dismiss

    init(session: AccountSession, mailbox: MailboxInfo, settings: MailboxSettings, model: Loadable<MailboxSettings>) {
        self.session = session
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
                    .frame(minHeight: 160)
                    .disabled(!mailbox.canManage)
                    .accessibilityLabel("Signature")
                    .accessibilityIdentifier("signature-editor")
            } header: {
                Text("Signature")
            } footer: {
                if !mailbox.canManage { ReadOnlyNote() } else { Text("Added to new messages written from this mailbox.") }
            }
            Section("Preview") {
                SanitizedPreview(html: html)
                    .accessibilityIdentifier("signature-preview")
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        let value = html
                        let ok = await model.save {
                            try await session.services.api.settings.updateMailbox(
                                id: mailbox.id, MailboxSettingsUpdate(signature: value.isEmpty ? .clear : .set(value)))
                        }
                        if ok {
                            saved += 1
                            dismiss()
                        }
                    }
                }
                .disabled(!mailbox.canManage || !changed || model.isSaving)
                .accessibilityIdentifier("signature-save")
            }
        }
        .sensoryFeedback(.success, trigger: saved)
    }
}

// MARK: Auto-reply

struct AutoReplySettingsScreen: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    @State private var model: Loadable<MailboxSettings>

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.session = session
        self.mailbox = mailbox
        _model = State(initialValue: Loadable { try await session.services.api.settings.mailbox(id: mailbox.id) })
    }

    var body: some View {
        LoadablePane(model: model) { settings in
            AutoReplyForm(session: session, mailbox: mailbox, settings: settings, model: model)
        }
        .navigationTitle(mailbox.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AutoReplyForm: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    let settings: MailboxSettings
    let model: Loadable<MailboxSettings>
    @State private var enabled: Bool
    @State private var subject: String
    @State private var message: String
    @State private var saved = 0
    @Environment(\.dismiss) private var dismiss

    init(session: AccountSession, mailbox: MailboxInfo, settings: MailboxSettings, model: Loadable<MailboxSettings>) {
        self.session = session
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
                Toggle("Auto-Reply", isOn: $enabled)
                    .accessibilityIdentifier("autoreply-toggle")
            } footer: {
                if !mailbox.canManage { ReadOnlyNote() } else { Text("Answers mail that arrives in this mailbox while it is on.") }
            }
            Section("Subject") {
                TextField("Subject", text: $subject)
                    .accessibilityIdentifier("autoreply-subject")
            }
            Section("Message") {
                TextEditor(text: $message)
                    .frame(minHeight: 140)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("autoreply-body")
            }
        }
        .disabled(!mailbox.canManage)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        let update = MailboxSettingsUpdate(autoReplyEnabled: enabled, autoReplySubject: subject, autoReplyBody: message)
                        if await model.save({ try await session.services.api.settings.updateMailbox(id: mailbox.id, update) }) {
                            saved += 1
                            dismiss()
                        }
                    }
                }
                .disabled(!mailbox.canManage || !changed || model.isSaving)
                .accessibilityIdentifier("autoreply-save")
            }
        }
        .sensoryFeedback(.success, trigger: saved)
    }
}

// MARK: Routing rules

struct RoutingRulesScreen: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    @State private var model: Loadable<[RoutingRule]>
    @State private var editor: RuleEditorTarget?
    @State private var folders: MailboxListModel

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.session = session
        self.mailbox = mailbox
        _model = State(initialValue: Loadable { try await session.services.api.settings.routingRules(mailboxID: mailbox.id) })
        _folders = State(initialValue: MailboxListModel(session: session))
    }

    /// The user's own folders of this mailbox, as the Tarle Mail folder id and a name.
    private var folderChoices: [RuleFolder] {
        (folders.groups.first { $0.id == mailbox.id }?.customFolders ?? []).compactMap { entry in
            guard case .mailbox(let jmapID) = entry.selection, case .folder(_, let folderID)? = MailboxRef(encoded: jmapID) else { return nil }
            return RuleFolder(id: folderID, name: entry.title)
        }
    }

    var body: some View {
        Group {
            if mailbox.canManage {
                LoadablePane(model: model) { rules in
                    if rules.isEmpty {
                        EmptyStateView(
                            title: "No rules", systemImage: "arrow.triangle.branch",
                            message: "Rules sort incoming mail of this mailbox into folders, forward it or move it to Spam or Trash.",
                            action: StateAction("Add Rule") { editor = .new })
                    } else {
                        List {
                            ForEach(rules.sorted { $0.priority < $1.priority }) { rule in
                                Button {
                                    editor = .edit(rule)
                                } label: {
                                    RuleRow(rule: rule, folders: folderChoices)
                                }
                                .foregroundStyle(TMColor.primaryLabel)
                                .swipeActions {
                                    Button("Delete", role: .destructive) { delete(rule) }
                                }
                                .accessibilityActions { Button("Delete") { delete(rule) } }
                                .accessibilityIdentifier("rule-\(rule.id)")
                            }
                        }
                    }
                }
            } else {
                PermissionDeniedView(reason: "Routing rules need full access to this mailbox.")
            }
        }
        .navigationTitle(mailbox.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editor = .new
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .disabled(!mailbox.canManage || model.state != .loaded)
                .accessibilityIdentifier("rule-add")
            }
        }
        .sheet(item: $editor) { target in
            RuleEditorSheet(mailbox: mailbox, target: target, folders: folderChoices, ruleCount: model.value?.count ?? 0) { input, existing in
                await model.save {
                    if let existing {
                        try await session.services.api.settings.updateRoutingRule(id: existing.id, input)
                    } else {
                        _ = try await session.services.api.settings.createRoutingRule(input)
                    }
                    return try await session.services.api.settings.routingRules(mailboxID: mailbox.id)
                }
            }
        }
        .task { await folders.start() }
        .onDisappear { folders.stop() }
    }

    private func delete(_ rule: RoutingRule) {
        Task {
            await model.save {
                try await session.services.api.settings.deleteRoutingRule(id: rule.id)
                return try await session.services.api.settings.routingRules(mailboxID: mailbox.id)
            }
        }
    }
}

struct RuleFolder: Identifiable, Hashable {
    let id: String
    let name: String
}

private struct RuleRow: View {
    let rule: RoutingRule
    let folders: [RuleFolder]

    private var condition: String {
        let field: String =
            switch rule.matchField {
            case "content": String(localized: "the text")
            case "title": String(localized: "the subject")
            default: String(localized: "the address")
            }
        return rule.matchOperator == "exact"
            ? String(localized: "If \(field) is “\(rule.matchValue)”") : String(localized: "If \(field) contains “\(rule.matchValue)”")
    }

    private var result: String {
        switch rule.action {
        case "spam": String(localized: "Move to Spam")
        case "trash": String(localized: "Move to Trash")
        case "forward": String(localized: "Forward to \(rule.forwardTo ?? "")")
        default:
            if let id = rule.folderId, let folder = folders.first(where: { $0.id == id }) {
                String(localized: "Move to \(folder.name)")
            } else {
                String(localized: "Keep in the mailbox")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: condition)
            Text(verbatim: result)
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .accessibilityElement(children: .combine)
    }
}

enum RuleEditorTarget: Identifiable {
    case new
    case edit(RoutingRule)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let rule): rule.id
        }
    }
}

private struct RuleEditorSheet: View {
    enum Action: Hashable { case folder, spam, trash, forward }

    let mailbox: MailboxInfo
    let target: RuleEditorTarget
    let folders: [RuleFolder]
    let ruleCount: Int
    let save: (RoutingRuleInput, RoutingRule?) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var field = RoutingRuleInput.MatchField.email
    @State private var matchOperator = RoutingRuleInput.MatchOperator.contains
    @State private var value = ""
    @State private var action = Action.spam
    @State private var folderID = ""
    @State private var forwardTo = ""
    @State private var keepCopy = true
    @State private var isSaving = false

    private var existing: RoutingRule? {
        if case .edit(let rule) = target { rule } else { nil }
    }

    private var allowedActions: [Action] {
        var all: [Action] = [.spam, .trash, .forward]
        if !folders.isEmpty { all.insert(.folder, at: 0) }
        // The server refuses to forward by content.
        return field == .content ? all.filter { $0 != .forward } : all
    }

    private var canSave: Bool {
        guard !isSaving, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch action {
        case .folder: return !folderID.isEmpty
        case .forward: return forwardTo.contains("@")
        case .spam, .trash: return true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("If") {
                    Picker("Look At", selection: $field) {
                        Text("Address").tag(RoutingRuleInput.MatchField.email)
                        Text("Subject").tag(RoutingRuleInput.MatchField.title)
                        Text("Text").tag(RoutingRuleInput.MatchField.content)
                    }
                    Picker("Match", selection: $matchOperator) {
                        Text("Contains").tag(RoutingRuleInput.MatchOperator.contains)
                        Text("Is Exactly").tag(RoutingRuleInput.MatchOperator.exact)
                    }
                    TextField("Value", text: $value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("rule-value")
                }
                Section("Then") {
                    Picker("Action", selection: $action) {
                        ForEach(allowedActions, id: \.self) { action in
                            switch action {
                            case .folder: Text("Move to Folder").tag(action)
                            case .spam: Text("Move to Spam").tag(action)
                            case .trash: Text("Move to Trash").tag(action)
                            case .forward: Text("Forward").tag(action)
                            }
                        }
                    }
                    .accessibilityIdentifier("rule-action")
                    switch action {
                    case .folder:
                        Picker("Folder", selection: $folderID) {
                            ForEach(folders) { Text(verbatim: $0.name).tag($0.id) }
                        }
                    case .forward:
                        TextField("Forward to", text: $forwardTo)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("Keep a Copy", isOn: $keepCopy)
                    case .spam, .trash:
                        EmptyView()
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Rule" : "Edit Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { submit() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("rule-save")
                }
            }
            .onChange(of: field) { _, _ in
                if !allowedActions.contains(action) { action = allowedActions.first ?? .spam }
            }
        }
        .presentationDetents([.large])
        .onAppear(perform: load)
    }

    private func load() {
        guard let rule = existing else {
            folderID = folders.first?.id ?? ""
            return
        }
        field = RoutingRuleInput.MatchField(rawValue: rule.matchField) ?? .email
        matchOperator = RoutingRuleInput.MatchOperator(rawValue: rule.matchOperator) ?? .contains
        value = rule.matchValue
        folderID = rule.folderId ?? folders.first?.id ?? ""
        forwardTo = rule.forwardTo ?? ""
        keepCopy = rule.keepCopy
        switch rule.action {
        case "spam": action = .spam
        case "trash": action = .trash
        case "forward": action = .forward
        default: action = rule.folderId == nil ? .spam : .folder
        }
    }

    private func submit() {
        let destination: RoutingRuleInput.Destination =
            switch action {
            case .folder: .folder(id: folderID)
            case .spam: .spam
            case .trash: .trash
            case .forward: .forward(to: forwardTo.trimmingCharacters(in: .whitespaces), keepCopy: keepCopy)
            }
        let input = RoutingRuleInput(
            mailboxID: mailbox.id, matchField: field, matchOperator: matchOperator,
            matchValue: value.trimmingCharacters(in: .whitespaces), destination: destination,
            priority: existing?.priority ?? ruleCount)
        isSaving = true
        Task {
            let ok = await save(input, existing)
            isSaving = false
            if ok { dismiss() }
        }
    }
}
