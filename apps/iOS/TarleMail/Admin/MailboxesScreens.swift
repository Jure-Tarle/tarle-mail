import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

// MARK: List

/// M9.2: the mailboxes of every active account, with create.
struct MailboxesScreen: View {
    let workspace: AdminWorkspace
    @State private var isCreating = false

    var body: some View {
        let model = workspace.mailboxes
        @Bindable var bound = model
        AdminStateView(state: model.state, retry: { Task { await model.load() } }) {
            if model.filteredRows.isEmpty {
                if model.query.isEmpty {
                    EmptyStateView(
                        title: "No mailboxes", systemImage: "tray", message: "Create a mailbox for a person or a team.",
                        action: StateAction("New Mailbox…") { isCreating = true })
                } else {
                    EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No mailbox fits the search.")
                }
            } else {
                List(model.filteredRows) { row in
                    NavigationLink(value: AdminRoute.mailbox(row.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(row.address, systemImage: row.type == .shared ? "person.2" : "tray")
                                .lineLimit(1)
                            Text(verbatim: subtitle(of: row))
                                .font(TMTypography.secondary)
                                .foregroundStyle(TMColor.secondaryLabel)
                                .lineLimit(1)
                            if let used = row.storageUsedBytes {
                                Group {
                                    if let limit = row.storageLimitBytes {
                                        Text("\(Int64(used).fileSizeText) of \(Int64(limit).fileSizeText) used")
                                    } else {
                                        Text("\(Int64(used).fileSizeText) used, no limit")
                                    }
                                }
                                .font(TMTypography.secondary)
                                .foregroundStyle(TMColor.secondaryLabel)
                                .lineLimit(1)
                            }
                        }
                    }
                    .accessibilityIdentifier("mailbox.\(row.address)")
                }
                .accessibilityIdentifier("mailboxes.list")
            }
        }
        .navigationTitle("Mailboxes & Sharing")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $bound.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Address, name or owner")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Mailbox", systemImage: "plus") {
                    model.clearProblem()
                    isCreating = true
                }
                .accessibilityIdentifier("mailboxes.new")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.state == .idle { await model.load() }
        }
        .refreshable { await model.load() }
        .sheet(isPresented: $isCreating) { CreateMailboxSheet(workspace: workspace) { isCreating = false } }
        .adminProblemAlert(model.problem, suppressed: isCreating) { model.clearProblem() }
        .accessibilityIdentifier("mailboxes.screen")
    }
}

private func subtitle(of row: MailboxesAdminModel.Row) -> String {
    let owner = row.ownerName.isEmpty ? row.ownerEmail : row.ownerName
    var parts: [String] = []
    if let name = row.mailbox.displayName, !name.isEmpty { parts.append(name) }
    parts.append(owner)
    switch row.type {
    case .shared: parts.append(String(localized: "Shared"))
    case .personal: parts.append(String(localized: "Personal"))
    case nil: break
    }
    return parts.joined(separator: " · ")
}

// MARK: Detail

/// The detail of one mailbox: storage and limits, ownership, the access list of a shared mailbox, aliases.
struct MailboxDetailScreen: View {
    let workspace: AdminWorkspace
    let id: String
    @State private var storageText = ""
    @State private var sendText = ""
    @State private var aliasLocal = ""
    @State private var aliasDomainID = ""
    @State private var memberID = ""
    @State private var sheet: Sheet?
    @Environment(\.dismiss) private var dismiss

    enum Sheet: Identifiable {
        case ownership, delete
        var id: Self { self }
    }

    var body: some View {
        let model = workspace.mailboxes
        AdminStateView(state: model.detailState, retry: { Task { await model.loadDetail(id: id) } }) {
            if let detail = model.detail, detail.settings.id == id {
                form(detail, model)
            }
        }
        .navigationTitle(model.detail?.address ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await model.loadDetail(id: id) }
        .onChange(of: model.detail?.storage, initial: true) { _, storage in seed(storage) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .ownership: OwnershipSheet(workspace: workspace) { self.sheet = nil }
            case .delete:
                DeleteMailboxSheet(workspace: workspace) {
                    self.sheet = nil
                    if model.detail == nil { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("mailbox.screen")
    }

    private func seed(_ storage: MailboxStorage?) {
        guard let storage else { return }
        storageText = storage.own.storageLimitBytes.map { (Double($0) / 1_073_741_824).gigabyteText } ?? ""
        sendText = storage.own.dailySendLimit.map(String.init) ?? ""
    }

    @ViewBuilder
    private func form(_ detail: MailboxesAdminModel.Detail, _ model: MailboxesAdminModel) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: detail.address).font(TMTypography.screenTitle).textSelection(.enabled)
                    Label(detail.isShared ? "Shared mailbox" : "Personal mailbox", systemImage: detail.isShared ? "person.2" : "person")
                        .font(TMTypography.secondary)
                    if detail.ownership.isPrimary {
                        AdminFootnote("Primary mailbox of the account")
                    }
                    Text("Owner: \(detail.ownership.ownerName) (\(detail.ownership.ownerEmail))")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .textSelection(.enabled)
                }
            }
            storageSection(detail, model)
            ownershipSection(detail, model)
            if detail.isShared, let access = detail.access { accessSection(access, model) }
            if let aliases = detail.aliases { aliasSection(aliases, model) }
            Section {
                Button("Delete Mailbox…", systemImage: "trash", role: .destructive) {
                    model.clearProblem()
                    sheet = .delete
                }
                .disabled(detail.ownership.isPrimary)
                .accessibilityIdentifier("mailbox.delete")
                if detail.ownership.isPrimary { AdminFootnote("The primary mailbox goes away with its account.") }
            }
        }
        .accessibilityIdentifier("mailbox.inspector")
    }

    private func storageSection(_ detail: MailboxesAdminModel.Detail, _ model: MailboxesAdminModel) -> some View {
        let storage = detail.storage
        let canEdit = storage.canEditLimits
        let storageField = LimitField(storageText)
        let sendField = LimitField(sendText)
        return Section("Storage and Limits") {
            VStack(alignment: .leading, spacing: 4) {
                if let limit = storage.limitBytes, limit > 0 {
                    ProgressView(value: min(1, Double(storage.usedBytes) / Double(limit)))
                        .tint(Double(storage.usedBytes) / Double(limit) > 0.9 ? TMColor.danger : TMColor.accent)
                    Text("\(Int64(storage.usedBytes).fileSizeText) of \(Int64(limit).fileSizeText) used")
                } else {
                    Text("\(Int64(storage.usedBytes).fileSizeText) used, no limit")
                }
                if let send = storage.dailySendLimit {
                    Text("Sent today: \(storage.sentToday) of \(send)").foregroundStyle(TMColor.secondaryLabel)
                } else {
                    Text("Sent today: \(storage.sentToday)").foregroundStyle(TMColor.secondaryLabel)
                }
            }
            .font(TMTypography.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("mailbox.storage")
            TextField("Storage limit (GB)", text: $storageText, prompt: Text("Default"))
                .keyboardType(.decimalPad)
                .disabled(!canEdit)
                .accessibilityIdentifier("mailbox.limit.storage")
            TextField("Messages per day", text: $sendText, prompt: Text("Default"))
                .keyboardType(.numberPad)
                .disabled(!canEdit)
                .accessibilityIdentifier("mailbox.limit.send")
            AdminFootnote(canEdit ? "Empty follows the default of the system settings. 0 means unlimited." : "Only administrators can change the limits.")
            AdminProblemLabel(problem: model.problem, identifier: "mailbox.problem")
            Button("Save Limits") {
                Task { await model.updateLimits(storageLimitGb: gigabytes(storageField), dailySendLimit: sends(sendField)) }
            }
            .disabled(!canEdit || !storageField.isValid || !sendField.isValid || model.isWorking)
            .accessibilityIdentifier("mailbox.limit.save")
        }
    }

    private func gigabytes(_ field: LimitField) -> FieldUpdate<Double> {
        if case .value(let value) = field { .set(value) } else { .clear }
    }

    private func sends(_ field: LimitField) -> FieldUpdate<Int> {
        if case .value(let value) = field { .set(Int(value)) } else { .clear }
    }

    private func ownershipSection(_ detail: MailboxesAdminModel.Detail, _ model: MailboxesAdminModel) -> some View {
        Section("Ownership") {
            Button("Change Ownership…", systemImage: "person.crop.circle.badge.questionmark") {
                model.clearProblem()
                sheet = .ownership
            }
            .disabled(!detail.ownership.canChange || detail.ownership.isPrimary)
            .accessibilityIdentifier("mailbox.ownership")
            if detail.ownership.isPrimary {
                AdminFootnote("The primary mailbox of an account cannot be shared or moved.")
            } else if !detail.ownership.canChange {
                AdminFootnote("Only the owner can change who owns this mailbox.")
            }
        }
    }

    // MARK: Access

    /// One row per person with a menu of the four permission levels, weakest first.
    private func accessSection(_ access: MailboxAccessList, _ model: MailboxesAdminModel) -> some View {
        Section {
            if access.members.isEmpty {
                Text("Nobody else has access yet.").foregroundStyle(TMColor.secondaryLabel)
            }
            ForEach(access.members) { member in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: member.userName)
                    Text(verbatim: member.userEmail).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    Picker(
                        "Permission",
                        selection: Binding(
                            get: { member.permission },
                            set: { level in Task { await model.grant(userID: member.userId, permission: level) } })
                    ) {
                        ForEach(model.permissionLevels, id: \.self) { level in
                            Label(String(localized: level.title), systemImage: level.systemImage).tag(level)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("mailbox.access.\(member.userEmail)")
                }
                .swipeActions(edge: .trailing) {
                    Button("Remove Access", systemImage: "minus.circle", role: .destructive) {
                        Task { await model.revoke(userID: member.userId) }
                    }
                    .accessibilityIdentifier("mailbox.access.remove.\(member.userEmail)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mailbox.member.\(member.userEmail)")
            }
            if !access.availableUsers.isEmpty {
                Picker("Add person", selection: $memberID) {
                    Text("Choose…").tag("")
                    ForEach(access.availableUsers) { user in Text(verbatim: user.email).tag(user.id) }
                }
                .accessibilityIdentifier("mailbox.access.add.picker")
                Button("Add") {
                    let id = memberID
                    Task {
                        if await model.grant(userID: id, permission: .readOnly) { memberID = "" }
                    }
                }
                .disabled(memberID.isEmpty || model.isWorking)
                .accessibilityIdentifier("mailbox.access.add")
            }
        } header: {
            Text("Who Has Access")
        } footer: {
            if !access.availableUsers.isEmpty { Text("New people start with read-only access. Pick a level to change it.") }
        }
    }

    // MARK: Aliases

    private func aliasSection(_ aliases: MailboxAliasList, _ model: MailboxesAdminModel) -> some View {
        Section("Aliases") {
            ForEach(aliases.aliases) { alias in
                Text(verbatim: alias.address)
                    .textSelection(.enabled)
                    .swipeActions(edge: .trailing) {
                        Button("Remove", systemImage: "minus.circle", role: .destructive) { Task { await model.removeAlias(alias) } }
                            .accessibilityIdentifier("mailbox.alias.remove.\(alias.address)")
                    }
            }
            TextField("Alias", text: $aliasLocal, prompt: Text("name"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("mailbox.alias.local")
            Picker("Domain", selection: $aliasDomainID) {
                ForEach(aliases.availableDomains) { domain in Text(verbatim: "@\(domain.hostname)").tag(domain.id) }
            }
            .accessibilityIdentifier("mailbox.alias.domain")
            Button("Add Alias", systemImage: "plus") {
                let local = aliasLocal
                let domain = aliasDomainID.isEmpty ? (aliases.availableDomains.first?.id ?? "") : aliasDomainID
                Task {
                    if await model.addAlias(domainID: domain, localPart: local) { aliasLocal = "" }
                }
            }
            .disabled(aliasLocal.isEmpty || model.isWorking)
            .accessibilityIdentifier("mailbox.alias.add")
        }
    }
}

// MARK: Sheets

struct CreateMailboxSheet: View {
    let workspace: AdminWorkspace
    let close: () -> Void
    @State private var type = MailboxType.personal
    @State private var domainID = ""
    @State private var localPart = ""
    @State private var displayName = ""
    @State private var ownerID = ""

    var body: some View {
        let model = workspace.mailboxes
        let domains = workspace.domains
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $type) {
                        Text("Personal").tag(MailboxType.personal)
                        Text("Shared").tag(MailboxType.shared)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("mailbox.create.type")
                }
                Section {
                    TextField("Address", text: $localPart, prompt: Text("support"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("mailbox.create.local")
                    Picker("Domain", selection: $domainID) {
                        ForEach(domains.domains.filter { $0.status == .active }) { domain in
                            Text(verbatim: "@\(domain.hostname)").tag(domain.id)
                        }
                    }
                    .accessibilityIdentifier("mailbox.create.domain")
                    TextField("Name", text: $displayName, prompt: Text("Optional"))
                        .accessibilityIdentifier("mailbox.create.name")
                }
                Section {
                    if type == .personal {
                        Picker("Owner", selection: $ownerID) {
                            Text("Me").tag("")
                            ForEach(workspace.users.accounts.filter { $0.deletedAt == nil }) { account in
                                Text(verbatim: account.email).tag(account.id)
                            }
                        }
                        .accessibilityIdentifier("mailbox.create.owner")
                    } else {
                        AdminFootnote("A shared mailbox is for a team. You choose who has access afterwards. It needs the Team licence.")
                    }
                }
                if model.problem != nil {
                    Section { AdminProblemLabel(problem: model.problem, identifier: "mailbox.create.problem") }
                }
            }
            .navigationTitle("New Mailbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: close)
                        .accessibilityIdentifier("mailbox.create.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(localPart.isEmpty || domainID.isEmpty || model.isWorking)
                        .accessibilityIdentifier("mailbox.create.submit")
                }
            }
        }
        .task {
            model.clearProblem()
            if domains.state == .idle { await domains.load(includeDNS: false) }
            if workspace.users.state == .idle { await workspace.users.load() }
            if domainID.isEmpty { domainID = domains.domains.first { $0.status == .active }?.id ?? "" }
        }
    }

    private func create() async {
        let model = workspace.mailboxes
        guard
            await model.create(
                domainID: domainID, localPart: localPart, displayName: displayName, type: type,
                ownerUserID: ownerID.isEmpty ? nil : ownerID) != nil
        else { return }
        close()
    }
}

/// Changes who owns a mailbox: a team mailbox, or one person's.
struct OwnershipSheet: View {
    let workspace: AdminWorkspace
    let close: () -> Void
    @State private var shared = false
    @State private var ownerID = ""

    var body: some View {
        let model = workspace.mailboxes
        NavigationStack {
            Form {
                Section {
                    Picker("Mailbox of", selection: $shared) {
                        Text("One person").tag(false)
                        Text("The team (shared)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("mailbox.ownership.kind")
                } footer: {
                    if shared {
                        Text("The previous owner keeps full access. You choose who else has access afterwards.")
                    } else {
                        Text("Shared access to this mailbox ends when it becomes one person's.")
                    }
                }
                if !shared {
                    Section {
                        Picker("Owner", selection: $ownerID) {
                            Text("Choose…").tag("")
                            ForEach(model.ownerCandidates) { candidate in Text(verbatim: candidate.email).tag(candidate.id) }
                        }
                        .accessibilityIdentifier("mailbox.ownership.owner")
                    }
                }
                if model.problem != nil {
                    Section { AdminProblemLabel(problem: model.problem, identifier: "mailbox.ownership.problem") }
                }
            }
            .navigationTitle("Change Ownership")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel, action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") {
                        Task {
                            if await model.changeOwnership(to: shared ? .shared : .personal(ownerUserID: ownerID)) { close() }
                        }
                    }
                    .disabled((!shared && ownerID.isEmpty) || model.isWorking)
                    .accessibilityIdentifier("mailbox.ownership.submit")
                }
            }
        }
        .task {
            model.clearProblem()
            shared = model.detail?.isShared ?? false
        }
    }
}

struct DeleteMailboxSheet: View {
    let workspace: AdminWorkspace
    let close: () -> Void

    var body: some View {
        let model = workspace.mailboxes
        if let detail = model.detail,
            let mailbox = model.rows.first(where: { $0.id == detail.settings.id })?.mailbox
        {
            TypeToConfirmSheet(
                title: "Delete “\(mailbox.address)”?",
                message: "The mailbox and all of its messages are deleted for good. Mail sent to it afterwards bounces.",
                expected: model.confirmationName(for: mailbox), actionTitle: "Delete Mailbox", identifier: "mailbox.delete",
                problem: model.problem, isWorking: model.isWorking,
                onCancel: close,
                onConfirm: { typed in
                    Task {
                        if await model.delete(mailbox, confirmation: typed) { close() }
                    }
                })
                .task { model.clearProblem() }
        }
    }
}
