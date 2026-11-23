import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// MARK: Presentation

extension DomainRoutingRuleInput.MatchField {
    var title: LocalizedStringKey {
        switch self {
        case .recipient: "Recipient"
        case .sender: "Sender"
        case .title: "Subject"
        case .content: "Content"
        }
    }

    static let ordered: [Self] = [.recipient, .sender, .title, .content]
}

extension DomainRoutingRuleInput.MatchOperator {
    var title: LocalizedStringKey {
        switch self {
        case .contains: "contains"
        case .exact: "is exactly"
        case .startsWith: "starts with"
        case .endsWith: "ends with"
        case .regex: "matches the pattern"
        }
    }

    static let ordered: [Self] = [.contains, .exact, .startsWith, .endsWith, .regex]
}

extension DomainRoutingRuleInput.Action {
    var title: LocalizedStringKey {
        switch self {
        case .store: "Deliver to a mailbox"
        case .forward: "Forward to an address"
        case .reject: "Reject the message"
        }
    }

    static let ordered: [Self] = [.store, .forward, .reject]
}

extension DomainRoutingRule {
    var isCatchAll: Bool { matchValue == DomainsAdminModel.catchAllValue }

    /// "Recipient contains “billing”", or the catch-all.
    var conditionText: String {
        if isCatchAll { return String(localized: "Everything else") }
        let field = switch matchField {
        case .recipient: String(localized: "Recipient")
        case .sender: String(localized: "Sender")
        case .title: String(localized: "Subject")
        case .content: String(localized: "Content")
        }
        let op = switch matchOperator {
        case .contains: String(localized: "contains")
        case .exact: String(localized: "is exactly")
        case .startsWith: String(localized: "starts with")
        case .endsWith: String(localized: "ends with")
        case .regex: String(localized: "matches the pattern")
        }
        return "\(field) \(op) “\(matchValue)”"
    }

    func actionText(mailboxes: [DomainRuleMailbox], hostname: String) -> String {
        switch action {
        case .store:
            let address = mailboxes.first { $0.id == mailboxId }.map { "\($0.localPart)@\(hostname)" } ?? "—"
            return String(localized: "Deliver to \(address)")
        case .forward:
            let target = forwardTo ?? "—"
            return keepCopy ? String(localized: "Forward to \(target) and keep a copy") : String(localized: "Forward to \(target)")
        case .reject: return String(localized: "Reject the message")
        case .spam: return String(localized: "Move to spam")
        case .trash: return String(localized: "Move to trash")
        }
    }
}

// MARK: Column

/// M9.3: the routing rules of one domain, highest priority first, with the catch-all pinned below them.
struct RoutingColumn: View {
    let workspace: AdminWorkspace
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        @Bindable var workspace = workspace
        let model = workspace.domains
        VStack(spacing: 0) {
            if !model.routingDomains.isEmpty {
                HStack {
                    Picker("Domain", selection: $workspace.routingDomainID) {
                        ForEach(model.routingDomains) { domain in Text(verbatim: domain.hostname).tag(Optional(domain.id)) }
                    }
                    .frame(maxWidth: 320)
                    .accessibilityIdentifier("routing.domain")
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }
            AdminStateView(state: model.rulesState, retry: { Task { await reload() } }) {
                if model.routingDomains.isEmpty {
                    EmptyStateView(
                        title: "No active domain", systemImage: "globe", message: "Connect a domain first. Routing rules belong to a domain.")
                } else {
                    rules(model)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Rule", systemImage: "plus") { workspace.ruleEditor = AdminRuleEditor(kind: .new) }
                    .disabled(workspace.routingDomainID == nil)
                    .help("Add a routing rule")
                    .accessibilityIdentifier("routing.new")
                Button("Catch-all…", systemImage: "tray.and.arrow.down") { workspace.ruleEditor = AdminRuleEditor(kind: .catchAll) }
                    .disabled(workspace.routingDomainID == nil)
                    .help("Choose what happens to mail that no rule took")
                    .accessibilityIdentifier("routing.catchAll")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.rulesState == .idle {
                await model.loadRoutingDomains()
                if workspace.routingDomainID == nil { workspace.routingDomainID = model.routingDomains.first?.id }
            }
        }
        .task(id: workspace.routingDomainID) {
            if workspace.routingDomainID != nil { await reload() }
        }
        .sheet(item: $workspace.ruleEditor) { target in
            AdminRuleEditorSheet(workspace: workspace, target: target)
        }
        .adminProblemAlert(model.problem, suppressed: workspace.ruleEditor != nil) { model.clearProblem() }
        .accessibilityIdentifier("routing.column")
    }

    private func reload() async {
        guard let id = workspace.routingDomainID else { return }
        await workspace.domains.loadRules(domainID: id)
    }

    private func rules(_ model: DomainsAdminModel) -> some View {
        @Bindable var workspace = workspace
        let hostname = model.routingDomains.first { $0.id == workspace.routingDomainID }?.hostname ?? ""
        let mailboxes = model.rules?.mailboxes ?? []
        return List(selection: $workspace.selectedRuleID) {
            Section("Rules, highest priority first") {
                if model.orderedRules.isEmpty {
                    Text("No rules yet. Mail goes to the catch-all.").foregroundStyle(.secondary)
                }
                ForEach(model.orderedRules) { rule in
                    RuleRow(rule: rule, model: model, mailboxes: mailboxes, hostname: hostname)
                        .tag(rule.id)
                }
            }
            Section("Catch-all") {
                if let catchAll = model.catchAll {
                    RuleRow(rule: catchAll, model: model, mailboxes: mailboxes, hostname: hostname)
                        .tag(catchAll.id)
                } else {
                    Text("Not set. Mail no rule took follows the domain's default.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("routing.catchAll.empty")
                }
            }
        }
        .focused(focus, equals: .list)
        .accessibilityIdentifier("routing.list")
    }
}

private struct RuleRow: View {
    let rule: DomainRoutingRule
    let model: DomainsAdminModel
    let mailboxes: [DomainRuleMailbox]
    let hostname: String

    var body: some View {
        HStack(spacing: 10) {
            if !rule.isCatchAll {
                Text("\(rule.priority)")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 34)
                    .padding(.vertical, 2)
                    .background(TMColor.secondaryBackground, in: Capsule())
                    .help("Priority")
                    .accessibilityLabel("Priority \(rule.priority)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: rule.name.flatMap { $0.isEmpty ? nil : $0 } ?? rule.conditionText).lineLimit(1)
                Text(verbatim: rule.actionText(mailboxes: mailboxes, hostname: hostname))
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { enabled in Task { await model.setRule(rule, enabled: enabled) } }))
                .labelsHidden()
                .disabled(!model.isEditable(rule) || model.isWorking)
                .help(rule.enabled ? Text("Switch the rule off") : Text("Switch the rule on"))
                .accessibilityIdentifier("routing.enabled.\(rule.id)")
        }
        .opacity(rule.enabled ? 1 : 0.6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("routing.rule.\(rule.id)")
    }
}

// MARK: Inspector

/// The selected rule with its change and delete actions.
struct RuleInspector: View {
    let workspace: AdminWorkspace
    @State private var pendingDelete: DomainRoutingRule?

    var body: some View {
        let model = workspace.domains
        let hostname = model.routingDomains.first { $0.id == workspace.routingDomainID }?.hostname ?? ""
        Group {
            if let id = workspace.selectedRuleID, let rule = model.rules?.rules.first(where: { $0.id == id }) {
                Form {
                    Section {
                        Text(verbatim: rule.name.flatMap { $0.isEmpty ? nil : $0 } ?? rule.conditionText)
                            .font(TMTypography.screenTitle)
                    }
                    Section("Rule") {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            AdminLine("When", Text(verbatim: rule.conditionText))
                            AdminLine("Then", Text(verbatim: rule.actionText(mailboxes: model.rules?.mailboxes ?? [], hostname: hostname)))
                            if !rule.isCatchAll { AdminLine("Priority", Text("\(rule.priority)")) }
                            AdminLine("Status", Text(rule.enabled ? "Enabled" : "Disabled"))
                            AdminLine("Matched", Text("\(rule.matchCount) times"))
                            if let last = rule.lastMatchedAt { AdminLine("Last match", last.adminDateTime) }
                        }
                    }
                    Section {
                        if !model.isEditable(rule) {
                            Text("This rule was made in the web app and can only be switched off or deleted there.")
                                .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                        }
                        Button("Edit…", systemImage: "pencil") {
                            model.clearProblem()
                            workspace.ruleEditor = AdminRuleEditor(kind: rule.isCatchAll ? .catchAll : .edit(rule))
                        }
                        .disabled(!model.isEditable(rule))
                        .accessibilityIdentifier("routing.edit")
                        Button("Delete Rule…", systemImage: "trash", role: .destructive) { pendingDelete = rule }
                            .accessibilityIdentifier("routing.delete")
                    }
                }
                .formStyle(.grouped)
                .accessibilityIdentifier("routing.inspector")
            } else {
                EmptyStateView(title: "No rule selected", systemImage: "arrow.triangle.branch", message: "Select a rule to see and change it.")
            }
        }
        .confirmationDialog(
            "Delete the rule “\(pendingDelete.map { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.conditionText } ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible
        ) {
            Button("Delete Rule", role: .destructive) {
                if let rule = pendingDelete {
                    Task {
                        if await model.deleteRule(rule) { workspace.selectedRuleID = nil }
                    }
                }
                pendingDelete = nil
            }
            .accessibilityIdentifier("routing.delete.confirm")
        } message: {
            Text("Mail it matched is then handled by the next rule or the catch-all.")
        }
    }
}

// MARK: Editor

/// The editor of a rule: field, operator, value, action, target and priority; the catch-all has no condition.
struct AdminRuleEditorSheet: View {
    let workspace: AdminWorkspace
    let target: AdminRuleEditor
    @State private var draft = DomainsAdminModel.RuleDraft()

    private var isCatchAll: Bool { target.kind == .catchAll }

    var body: some View {
        let model = workspace.domains
        let hostname = model.routingDomains.first { $0.id == workspace.routingDomainID }?.hostname ?? ""
        AdminSheet(title: isCatchAll ? "Catch-all" : target.kind == .new ? "New Rule" : "Edit Rule", width: 480) {
            Form {
                if isCatchAll {
                    Text("What happens to mail that no rule took.").foregroundStyle(.secondary)
                } else {
                    TextField("Name", text: $draft.name, prompt: Text("Optional"))
                        .accessibilityIdentifier("rule.name")
                    Picker("When the", selection: Binding(get: { draft.matchField ?? .recipient }, set: { draft.matchField = $0 })) {
                        ForEach(DomainRoutingRuleInput.MatchField.ordered, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("rule.field")
                    Picker("", selection: Binding(get: { draft.matchOperator ?? .contains }, set: { draft.matchOperator = $0 })) {
                        ForEach(DomainRoutingRuleInput.MatchOperator.ordered, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("rule.operator")
                    TextField("Value", text: $draft.matchValue)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("rule.value")
                }
                Picker("Then", selection: $draft.action) {
                    ForEach(DomainRoutingRuleInput.Action.ordered, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("rule.action")
                switch draft.action {
                case .store:
                    Picker("Mailbox", selection: Binding(get: { draft.mailboxID ?? "" }, set: { draft.mailboxID = $0.isEmpty ? nil : $0 })) {
                        Text("Choose…").tag("")
                        ForEach(model.rules?.mailboxes.filter { !$0.disabled } ?? [], id: \.id) { mailbox in
                            Text(verbatim: "\(mailbox.localPart)@\(hostname)").tag(mailbox.id)
                        }
                    }
                    .accessibilityIdentifier("rule.mailbox")
                case .forward:
                    TextField("Forward to", text: $draft.forwardTo, prompt: Text("name@example.com"))
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("rule.forwardTo")
                    Toggle("Keep a copy here", isOn: $draft.keepCopy)
                case .reject:
                    TextField("Reason", text: $draft.rejectReason, prompt: Text("Optional"))
                        .accessibilityIdentifier("rule.reason")
                }
                if !isCatchAll {
                    Stepper("Priority: \(draft.priority)", value: $draft.priority, in: DomainsAdminModel.priorities)
                        .help("Rules with a higher number are tried first.")
                        .accessibilityIdentifier("rule.priority")
                    Toggle("Enabled", isOn: $draft.enabled)
                }
            }
            .formStyle(.columns)
            AdminProblemLabel(problem: model.problem, identifier: "rule.problem")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { workspace.ruleEditor = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("rule.cancel")
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("rule.save")
            }
        }
        .onAppear {
            model.clearProblem()
            switch target.kind {
            case .new: draft = DomainsAdminModel.RuleDraft()
            case .edit(let rule): draft = DomainsAdminModel.RuleDraft(rule)
            case .catchAll: draft = model.catchAll.map(DomainsAdminModel.RuleDraft.init) ?? .catchAll(action: .store)
            }
        }
    }

    private func save() async {
        let model = workspace.domains
        guard let domainID = workspace.routingDomainID else { return }
        let saved: Bool
        switch target.kind {
        case .new: saved = await model.createRule(domainID: domainID, draft)
        case .edit(let rule): saved = await model.updateRule(rule, draft)
        case .catchAll: saved = await model.setCatchAll(domainID: domainID, draft)
        }
        if saved { workspace.ruleEditor = nil }
    }
}
