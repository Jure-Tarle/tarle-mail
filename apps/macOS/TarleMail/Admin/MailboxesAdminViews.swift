import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

// MARK: Column

/// M9.2: the mailboxes of every active account, with create.
struct MailboxesColumn: View {
    let workspace: AdminWorkspace
    var focus: FocusState<MailColumn?>.Binding
    @State private var sort = [KeyPathComparator(\MailboxesAdminModel.Row.address, comparator: .localizedStandard)]

    var body: some View {
        @Bindable var workspace = workspace
        let model = workspace.mailboxes
        AdminStateView(state: model.state, retry: { Task { await model.load() } }) {
            if model.filteredRows.isEmpty {
                if model.query.isEmpty {
                    EmptyStateView(
                        title: "No mailboxes", systemImage: "tray", message: "Create a mailbox for a person or a team.",
                        action: StateAction("New Mailbox…") { workspace.mailboxesSheet = .create })
                } else {
                    EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No mailbox fits the search.")
                }
            } else {
                Table(model.filteredRows.sorted(using: sort), selection: $workspace.selectedMailboxID, sortOrder: $sort) {
                    TableColumn("Address", value: \.address, comparator: .localizedStandard) { row in
                        Label(row.address, systemImage: "tray")
                            .lineLimit(1)
                            .accessibilityIdentifier("mailbox.\(row.address)")
                    }
                    .width(min: 160, ideal: 220)
                    TableColumn("Name") { row in
                        Text(verbatim: row.mailbox.displayName ?? "").foregroundStyle(.secondary).lineLimit(1)
                    }
                    .width(min: 80, ideal: 130)
                    TableColumn("Owner", value: \.ownerName, comparator: .localizedStandard) { row in
                        Text(verbatim: row.ownerName.isEmpty ? row.ownerEmail : row.ownerName).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .width(min: 100, ideal: 150)
                    TableColumn("Type") { row in
                        switch row.type {
                        case .shared: Text("Shared").foregroundStyle(.secondary).lineLimit(1)
                        case .personal: Text("Personal").foregroundStyle(.secondary).lineLimit(1)
                        case nil: Text(verbatim: "—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 60, ideal: 80)
                    TableColumn("Storage") { row in
                        if let used = row.storageUsedBytes {
                            Group {
                                if let limit = row.storageLimitBytes {
                                    Text("\(Int64(used).fileSizeText) of \(Int64(limit).fileSizeText) used")
                                } else {
                                    Text("\(Int64(used).fileSizeText) used, no limit")
                                }
                            }
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        } else {
                            Text(verbatim: "—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 120, ideal: 180)
                    TableColumn("Messages per day") { row in
                        if let limit = row.dailySendLimit {
                            Text(limit, format: .number).foregroundStyle(.secondary)
                        } else if row.storageUsedBytes != nil {
                            Text("Unlimited").foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: "—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 90, ideal: 110)
                }
                .focused(focus, equals: .list)
                .accessibilityIdentifier("mailboxes.table")
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Mailbox", systemImage: "plus") { workspace.mailboxesSheet = .create }
                    .help("Create a personal or shared mailbox")
                    .accessibilityIdentifier("mailboxes.new")
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.load() } }
                    .help("Reload the mailboxes")
                    .accessibilityIdentifier("mailboxes.refresh")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.state == .idle { await model.load() }
        }
        .sheet(item: $workspace.mailboxesSheet) { sheet in
            switch sheet {
            case .create: CreateMailboxSheet(workspace: workspace)
            case .ownership: OwnershipSheet(workspace: workspace)
            case .delete: DeleteMailboxSheet(workspace: workspace)
            }
        }
        .adminProblemAlert(model.problem, suppressed: workspace.mailboxesSheet != nil) { model.clearProblem() }
        .accessibilityIdentifier("mailboxes.column")
    }
}

// MARK: Inspector

/// The detail of the selected mailbox: storage and limits, ownership, the access grid of a shared mailbox, aliases.
struct MailboxInspector: View {
    let workspace: AdminWorkspace
    @State private var storageText = ""
    @State private var sendText = ""
    @State private var aliasLocal = ""
    @State private var aliasDomainID = ""
    @State private var memberID = ""

    var body: some View {
        let model = workspace.mailboxes
        Group {
            if let id = workspace.selectedMailboxID {
                AdminStateView(state: model.detailState, retry: { Task { await model.loadDetail(id: id) } }) {
                    if let detail = model.detail, detail.settings.id == id {
                        form(detail, model)
                    }
                }
            } else {
                EmptyStateView(title: "No mailbox selected", systemImage: "tray", message: "Select a mailbox to see its storage, limits and sharing.")
            }
        }
        .task(id: workspace.selectedMailboxID) {
            guard let id = workspace.selectedMailboxID else { return }
            await model.loadDetail(id: id)
        }
        .onChange(of: model.detail?.storage, initial: true) { _, storage in seed(storage) }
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
                    HStack {
                        Label(detail.isShared ? "Shared mailbox" : "Personal mailbox", systemImage: detail.isShared ? "person.2" : "person")
                        if detail.ownership.isPrimary {
                            Text("Primary mailbox of the account").foregroundStyle(.secondary)
                        }
                    }
                    .font(TMTypography.secondary)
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
                    workspace.mailboxesSheet = .delete
                }
                .disabled(detail.ownership.isPrimary)
                .accessibilityIdentifier("mailbox.delete")
                if detail.ownership.isPrimary {
                    Text("The primary mailbox goes away with its account.")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
        }
        .formStyle(.grouped)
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
                Group {
                    if let send = storage.dailySendLimit {
                        Text("Sent today: \(storage.sentToday) of \(send)")
                    } else {
                        Text("Sent today: \(storage.sentToday)")
                    }
                }
                .foregroundStyle(TMColor.secondaryLabel)
            }
            .font(TMTypography.secondary)
            .accessibilityIdentifier("mailbox.storage")
            TextField("Storage limit (GB)", text: $storageText, prompt: Text("Default"))
                .disabled(!canEdit)
                .help("Empty follows the default of the system settings. 0 means unlimited.")
                .accessibilityIdentifier("mailbox.limit.storage")
            TextField("Messages per day", text: $sendText, prompt: Text("Default"))
                .disabled(!canEdit)
                .help("Empty follows the default of the system settings. 0 means unlimited.")
                .accessibilityIdentifier("mailbox.limit.send")
            if !canEdit {
                Text("Only administrators can change the limits.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            AdminProblemLabel(problem: model.problem, identifier: "mailbox.problem")
            HStack {
                Spacer()
                Button("Save Limits") { Task { await model.updateLimits(storageLimitGb: gigabytes(storageField), dailySendLimit: sends(sendField)) } }
                    .disabled(!canEdit || !storageField.isValid || !sendField.isValid || model.isWorking)
                    .accessibilityIdentifier("mailbox.limit.save")
            }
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
                workspace.mailboxesSheet = .ownership
            }
            .disabled(!detail.ownership.canChange || detail.ownership.isPrimary)
            .accessibilityIdentifier("mailbox.ownership")
            if detail.ownership.isPrimary {
                Text("The primary mailbox of an account cannot be shared or moved.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            } else if !detail.ownership.canChange {
                Text("Only the owner can change who owns this mailbox.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
    }

    // MARK: Access grid

    private func accessSection(_ access: MailboxAccessList, _ model: MailboxesAdminModel) -> some View {
        Section("Who Has Access") {
            if access.members.isEmpty {
                Text("Nobody else has access yet.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .center, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("Person").gridColumnAlignment(.leading)
                        ForEach(model.permissionLevels, id: \.self) { level in
                            Label(level.title, systemImage: level.symbol)
                                .labelStyle(.iconOnly)
                                .help(level.explanation)
                                .accessibilityLabel(level.title)
                        }
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    Divider()
                    ForEach(access.members) { member in
                        GridRow {
                            VStack(alignment: .leading) {
                                Text(verbatim: member.userName)
                                Text(verbatim: member.userEmail).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                            }
                            .gridColumnAlignment(.leading)
                            ForEach(model.permissionLevels, id: \.self) { level in
                                Button {
                                    Task { await model.grant(userID: member.userId, permission: level) }
                                } label: {
                                    Image(systemName: member.permission == level ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(member.permission == level ? TMColor.accent : TMColor.secondaryLabel)
                                }
                                .buttonStyle(.plain)
                                .disabled(model.isWorking)
                                .help(level.explanation)
                                .accessibilityLabel("\(member.userName): \(level.title)")
                                .accessibilityAddTraits(member.permission == level ? .isSelected : [])
                                .accessibilityIdentifier("mailbox.access.\(member.userEmail).\(level.rawValue)")
                            }
                            Button("Remove access", systemImage: "minus.circle") { Task { await model.revoke(userID: member.userId) } }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .disabled(model.isWorking)
                                .help("Remove \(member.userName)")
                                .accessibilityIdentifier("mailbox.access.remove.\(member.userEmail)")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("mailbox.member.\(member.userEmail)")
                    }
                }
            }
            if !access.availableUsers.isEmpty {
                HStack {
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
                Text("New people start with read-only access. Pick a level in the grid to change it.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
    }

    // MARK: Aliases

    private func aliasSection(_ aliases: MailboxAliasList, _ model: MailboxesAdminModel) -> some View {
        Section("Aliases") {
            ForEach(aliases.aliases) { alias in
                HStack {
                    Text(verbatim: alias.address).textSelection(.enabled)
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { Task { await model.removeAlias(alias) } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(model.isWorking)
                        .help("Remove \(alias.address)")
                        .accessibilityIdentifier("mailbox.alias.remove.\(alias.address)")
                }
            }
            HStack {
                TextField("Alias", text: $aliasLocal, prompt: Text("name"))
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("mailbox.alias.local")
                Picker("Domain", selection: $aliasDomainID) {
                    ForEach(aliases.availableDomains) { domain in Text(verbatim: "@\(domain.hostname)").tag(domain.id) }
                }
                .labelsHidden()
                .accessibilityIdentifier("mailbox.alias.domain")
                Button("Add") {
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
}

// MARK: Sheets

struct CreateMailboxSheet: View {
    let workspace: AdminWorkspace
    @State private var type = MailboxType.personal
    @State private var domainID = ""
    @State private var localPart = ""
    @State private var displayName = ""
    @State private var ownerID = ""

    var body: some View {
        let model = workspace.mailboxes
        let domains = workspace.domains
        AdminSheet(title: "New Mailbox") {
            Form {
                Picker("Type", selection: $type) {
                    Text("Personal").tag(MailboxType.personal)
                    Text("Shared").tag(MailboxType.shared)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("mailbox.create.type")
                TextField("Address", text: $localPart, prompt: Text("support"))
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
                if type == .personal {
                    Picker("Owner", selection: $ownerID) {
                        Text("Me").tag("")
                        ForEach(workspace.users.accounts.filter { $0.deletedAt == nil }) { account in
                            Text(verbatim: account.email).tag(account.id)
                        }
                    }
                    .accessibilityIdentifier("mailbox.create.owner")
                } else {
                    Text("A shared mailbox is for a team. You choose who has access afterwards. It needs the Team licence.")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            .formStyle(.columns)
            AdminProblemLabel(problem: model.problem, identifier: "mailbox.create.problem")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { workspace.mailboxesSheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("mailbox.create.cancel")
                Button("Create") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(localPart.isEmpty || domainID.isEmpty || model.isWorking)
                    .accessibilityIdentifier("mailbox.create.submit")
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
            let created = await model.create(
                domainID: domainID, localPart: localPart, displayName: displayName, type: type,
                ownerUserID: ownerID.isEmpty ? nil : ownerID)
        else { return }
        workspace.mailboxesSheet = nil
        workspace.selectedMailboxID = created.id
    }
}

/// Changes who owns a mailbox: a team mailbox, or one person's.
struct OwnershipSheet: View {
    let workspace: AdminWorkspace
    @State private var shared = false
    @State private var ownerID = ""

    var body: some View {
        let model = workspace.mailboxes
        AdminSheet(title: "Change Ownership") {
            Picker("Mailbox of", selection: $shared) {
                Text("One person").tag(false)
                Text("The team (shared)").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("mailbox.ownership.kind")
            if shared {
                Text("The previous owner keeps full access. You choose who else has access afterwards.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Owner", selection: $ownerID) {
                    Text("Choose…").tag("")
                    ForEach(model.ownerCandidates) { candidate in Text(verbatim: candidate.email).tag(candidate.id) }
                }
                .accessibilityIdentifier("mailbox.ownership.owner")
                Text("Shared access to this mailbox ends when it becomes one person's.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            AdminProblemLabel(problem: model.problem, identifier: "mailbox.ownership.problem")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { workspace.mailboxesSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Change") {
                    Task {
                        if await model.changeOwnership(to: shared ? .shared : .personal(ownerUserID: ownerID)) {
                            workspace.mailboxesSheet = nil
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((!shared && ownerID.isEmpty) || model.isWorking)
                .accessibilityIdentifier("mailbox.ownership.submit")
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
                onCancel: { workspace.mailboxesSheet = nil },
                onConfirm: { typed in
                    Task {
                        if await model.delete(mailbox, confirmation: typed) {
                            workspace.mailboxesSheet = nil
                            workspace.selectedMailboxID = nil
                        }
                    }
                })
                .task { model.clearProblem() }
        }
    }
}
