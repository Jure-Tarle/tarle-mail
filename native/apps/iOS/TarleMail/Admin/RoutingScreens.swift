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

    /// The name of the rule, or its condition when it has none.
    var displayName: String {
        name.flatMap { $0.isEmpty ? nil : $0 } ?? conditionText
    }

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

/// The rule editor: a new rule, a rule of the domain, or its catch-all.
struct AdminRuleEditor: Identifiable, Equatable {
    enum Kind: Equatable {
        case new
        case edit(DomainRoutingRule)
        case catchAll
    }

    var kind: Kind
    var id: String {
        switch kind {
        case .new: "new"
        case .edit(let rule): rule.id
        case .catchAll: "catchAll"
        }
    }
}

// MARK: Screen

/// M9.3: the routing rules of one domain, highest priority first, with the catch-all below them.
struct RoutingScreen: View {
    let workspace: AdminWorkspace
    @State private var domainID: String?
    @State private var editor: AdminRuleEditor?
    @State private var pendingDelete: DomainRoutingRule?

    var body: some View {
        let model = workspace.domains
        VStack(spacing: 0) {
            if model.routingDomains.count > 1 {
                Picker("Domain", selection: $domainID) {
                    ForEach(model.routingDomains) { domain in Text(verbatim: domain.hostname).tag(Optional(domain.id)) }
                }
                .padding(.horizontal)
                .accessibilityIdentifier("routing.domain")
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
        .navigationTitle("Routing Rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Catch-all…", systemImage: "tray.and.arrow.down") { editor = AdminRuleEditor(kind: .catchAll) }
                    .disabled(domainID == nil)
                    .accessibilityIdentifier("routing.catchAll")
                Button("New Rule", systemImage: "plus") { editor = AdminRuleEditor(kind: .new) }
                    .disabled(domainID == nil)
                    .accessibilityIdentifier("routing.new")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.rulesState == .idle {
                await model.loadRoutingDomains()
                if domainID == nil { domainID = model.routingDomains.first?.id }
            }
        }
        .task(id: domainID) {
            if domainID != nil { await reload() }
        }
        .sheet(item: $editor) { target in
            RoutingRuleEditorSheet(workspace: workspace, domainID: domainID, target: target) { editor = nil }
        }
        .confirmationDialog(
            "Delete the rule “\(pendingDelete?.displayName ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible
        ) {
            Button("Delete Rule", role: .destructive) {
                if let rule = pendingDelete { Task { await model.deleteRule(rule) } }
                pendingDelete = nil
            }
            .accessibilityIdentifier("routing.delete.confirm")
        } message: {
            Text("Mail it matched is then handled by the next rule or the catch-all.")
        }
        .adminProblemAlert(model.problem, suppressed: editor != nil) { model.clearProblem() }
        .accessibilityIdentifier("routing.screen")
    }

    private func reload() async {
        guard let domainID else { return }
        await workspace.domains.loadRules(domainID: domainID)
    }

    private func rules(_ model: DomainsAdminModel) -> some View {
        let hostname = model.routingDomains.first { $0.id == domainID }?.hostname ?? ""
        let mailboxes = model.rules?.mailboxes ?? []
        return List {
            Section("Rules, highest priority first") {
                if model.orderedRules.isEmpty {
                    Text("No rules yet. Mail goes to the catch-all.").foregroundStyle(TMColor.secondaryLabel)
                }
                ForEach(model.orderedRules) { rule in
                    row(rule, model: model, mailboxes: mailboxes, hostname: hostname)
                }
            }
            Section("Catch-all") {
                if let catchAll = model.catchAll {
                    row(catchAll, model: model, mailboxes: mailboxes, hostname: hostname)
                } else {
                    Text("Not set. Mail no rule took follows the domain's default.")
                        .foregroundStyle(TMColor.secondaryLabel)
                        .accessibilityIdentifier("routing.catchAll.empty")
                }
            }
        }
        .accessibilityIdentifier("routing.list")
    }

    private func row(_ rule: DomainRoutingRule, model: DomainsAdminModel, mailboxes: [DomainRuleMailbox], hostname: String) -> some View {
        HStack(spacing: 10) {
            Button {
                model.clearProblem()
                editor = AdminRuleEditor(kind: rule.isCatchAll ? .catchAll : .edit(rule))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        if !rule.isCatchAll {
                            Text("\(rule.priority)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(TMColor.secondaryBackground, in: Capsule())
                                .accessibilityLabel("Priority \(rule.priority)")
                        }
                        Text(verbatim: rule.displayName)
                    }
                    Text(verbatim: rule.actionText(mailboxes: mailboxes, hostname: hostname))
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                    if !model.isEditable(rule) {
                        Text("Made in the web app: switch it off or delete it here.")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!model.isEditable(rule))
            Spacer()
            Toggle(
                "Enabled",
                isOn: Binding(get: { rule.enabled }, set: { enabled in Task { await model.setRule(rule, enabled: enabled) } })
            )
            .labelsHidden()
            .disabled(!model.isEditable(rule) || model.isWorking)
            .accessibilityIdentifier("routing.enabled.\(rule.id)")
        }
        .opacity(rule.enabled ? 1 : 0.6)
        .swipeActions(edge: .trailing) {
            Button("Delete Rule…", systemImage: "trash", role: .destructive) { pendingDelete = rule }
                .accessibilityIdentifier("routing.delete.\(rule.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("routing.rule.\(rule.id)")
    }
}

// MARK: Editor

/// The editor of a rule: field, operator, value, action, target and priority; the catch-all has no condition.
struct RoutingRuleEditorSheet: View {
    let workspace: AdminWorkspace
    let domainID: String?
    let target: AdminRuleEditor
    let close: () -> Void
    @State private var draft = DomainsAdminModel.RuleDraft()

    private var isCatchAll: Bool { target.kind == .catchAll }

    var body: some View {
        let model = workspace.domains
        let hostname = model.routingDomains.first { $0.id == domainID }?.hostname ?? ""
        NavigationStack {
            Form {
                if isCatchAll {
                    Section { Text("What happens to mail that no rule took.").foregroundStyle(TMColor.secondaryLabel) }
                } else {
                    Section("When") {
                        TextField("Name", text: $draft.name, prompt: Text("Optional"))
                            .accessibilityIdentifier("rule.name")
                        Picker("Look at the", selection: Binding(get: { draft.matchField ?? .recipient }, set: { draft.matchField = $0 })) {
                            ForEach(DomainRoutingRuleInput.MatchField.ordered, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("rule.field")
                        Picker("It", selection: Binding(get: { draft.matchOperator ?? .contains }, set: { draft.matchOperator = $0 })) {
                            ForEach(DomainRoutingRuleInput.MatchOperator.ordered, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("rule.operator")
                        TextField("Value", text: $draft.matchValue)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("rule.value")
                    }
                }
                Section("Then") {
                    Picker("Action", selection: $draft.action) {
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
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("rule.forwardTo")
                        Toggle("Keep a copy here", isOn: $draft.keepCopy)
                    case .reject:
                        TextField("Reason", text: $draft.rejectReason, prompt: Text("Optional"))
                            .accessibilityIdentifier("rule.reason")
                    }
                }
                if !isCatchAll {
                    Section {
                        Stepper("Priority: \(draft.priority)", value: $draft.priority, in: DomainsAdminModel.priorities)
                            .accessibilityIdentifier("rule.priority")
                        Toggle("Enabled", isOn: $draft.enabled)
                    } footer: {
                        Text("Rules with a higher number are tried first.")
                    }
                }
                if model.problem != nil {
                    Section { AdminProblemLabel(problem: model.problem, identifier: "rule.problem") }
                }
            }
            .navigationTitle(isCatchAll ? "Catch-all" : target.kind == .new ? "New Rule" : "Edit Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: close)
                        .accessibilityIdentifier("rule.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("rule.save")
                }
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
        guard let domainID else { return }
        let saved: Bool
        switch target.kind {
        case .new: saved = await model.createRule(domainID: domainID, draft)
        case .edit(let rule): saved = await model.updateRule(rule, draft)
        case .catchAll: saved = await model.setCatchAll(domainID: domainID, draft)
        }
        if saved { close() }
    }
}
