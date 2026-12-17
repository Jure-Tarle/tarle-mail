import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

/// Settings › Rules (plans/01 M6.7): the routing rules of one mailbox, which sort its mail when it arrives. The server
/// reads them with full access to the mailbox only.
struct RoutingRulesPane: View {
    let session: AccountSession

    var body: some View {
        MailboxPane(session: session) { mailbox in
            RoutingRulesList(session: session, mailbox: mailbox)
        }
        .accessibilityIdentifier("settings.rules")
    }
}

struct RuleFolder: Identifiable, Hashable {
    let id: String
    let name: String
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

private struct RoutingRulesList: View {
    let mailbox: MailboxInfo
    @State private var model: RoutingRulesModel
    @State private var folders: MailboxListModel
    @State private var editor: RuleEditorTarget?
    @State private var deleting: RoutingRule?

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.mailbox = mailbox
        _model = State(initialValue: RoutingRulesModel(session: session, mailboxID: mailbox.id))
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
                LoadablePane(model: model.loadable) { rules in
                    if rules.isEmpty {
                        EmptyStateView(
                            title: "No rules", systemImage: "arrow.triangle.branch",
                            message: "Rules sort incoming mail of this mailbox into folders, forward it or move it to Spam or Trash.",
                            action: StateAction("Add Rule…") { editor = .new })
                    } else {
                        list(rules)
                    }
                }
            } else {
                PermissionDeniedView(reason: "Routing rules need full access to this mailbox.")
            }
        }
        .sheet(item: $editor) { target in
            RuleEditorSheet(target: target, folders: folderChoices, ruleCount: model.loadable.value?.count ?? 0, mailboxID: mailbox.id) { input, existing in
                await model.save(input, replacing: existing)
            }
        }
        .confirmationDialog(
            "Delete this rule?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { rule in
            Button("Delete Rule", role: .destructive) { Task { await model.delete(rule) } }
                .accessibilityIdentifier("settings.rule.confirmDelete")
        }
        .task { await folders.start() }
        .onDisappear { folders.stop() }
    }

    private func list(_ rules: [RoutingRule]) -> some View {
        VStack(spacing: 0) {
            List {
                ForEach(rules.sorted { $0.priority < $1.priority }) { rule in
                    HStack {
                        RuleRow(rule: rule, folders: folderChoices)
                        Spacer()
                        Button("Edit…") { editor = .edit(rule) }
                            .accessibilityIdentifier("settings.rule.edit.\(rule.id)")
                        Button("Delete…", role: .destructive) { deleting = rule }
                            .accessibilityIdentifier("settings.rule.delete.\(rule.id)")
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings.rule.\(rule.id)")
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Add Rule…", systemImage: "plus") { editor = .new }
                    .accessibilityIdentifier("settings.rule.add")
            }
            .padding(10)
        }
    }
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
                .font(.footnote)
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RuleEditorSheet: View {
    enum Action: Hashable { case folder, spam, trash, forward }

    let target: RuleEditorTarget
    let folders: [RuleFolder]
    let ruleCount: Int
    let mailboxID: String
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
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "New Rule" : "Edit Rule")
                .font(.headline)
            Form {
                Section("If") {
                    Picker("Look at", selection: $field) {
                        Text("Address").tag(RoutingRuleInput.MatchField.email)
                        Text("Subject").tag(RoutingRuleInput.MatchField.title)
                        Text("Text").tag(RoutingRuleInput.MatchField.content)
                    }
                    Picker("Match", selection: $matchOperator) {
                        Text("Contains").tag(RoutingRuleInput.MatchOperator.contains)
                        Text("Is exactly").tag(RoutingRuleInput.MatchOperator.exact)
                    }
                    TextField("Value", text: $value)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings.rule.value")
                }
                Section("Then") {
                    Picker("Action", selection: $action) {
                        ForEach(allowedActions, id: \.self) { action in
                            switch action {
                            case .folder: Text("Move to folder").tag(action)
                            case .spam: Text("Move to Spam").tag(action)
                            case .trash: Text("Move to Trash").tag(action)
                            case .forward: Text("Forward").tag(action)
                            }
                        }
                    }
                    .accessibilityIdentifier("settings.rule.action")
                    switch action {
                    case .folder:
                        Picker("Folder", selection: $folderID) {
                            ForEach(folders) { Text(verbatim: $0.name).tag($0.id) }
                        }
                    case .forward:
                        TextField("Forward to", text: $forwardTo)
                            .autocorrectionDisabled()
                        Toggle("Keep a copy", isOn: $keepCopy)
                    case .spam, .trash:
                        EmptyView()
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("settings.rule.save")
            }
        }
        .padding(16)
        .frame(width: 440, height: 440)
        .onChange(of: field) { _, _ in
            if !allowedActions.contains(action) { action = allowedActions.first ?? .spam }
        }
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
            mailboxID: mailboxID, matchField: field, matchOperator: matchOperator,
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
