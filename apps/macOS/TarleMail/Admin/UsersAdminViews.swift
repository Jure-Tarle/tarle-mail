import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

// MARK: Rows

/// One row of the users table. The list of accounts has no storage figure; the usage overview of the system area has,
/// so the Storage column is filled for the primary administrator and stays empty for a delegated admin.
struct UserRow: Identifiable, Hashable {
    let account: ManagedAccount
    let storageBytes: Double?

    var id: String { account.id }
    var name: String { account.name.isEmpty ? account.email : account.name }
    var email: String { account.email }

    var roleRank: Int { account.isPrimaryAdmin ? 0 : account.role == .admin ? 1 : 2 }
    var statusRank: Int { account.deletedAt != nil ? 2 : account.disabled ? 1 : 0 }
    var storageSort: Double { storageBytes ?? -1 }
    var activity: Date { account.lastSignInAt ?? .distantPast }

    var roleText: LocalizedStringKey {
        account.isPrimaryAdmin ? "Primary administrator" : account.role == .admin ? "Administrator" : "User"
    }

    var statusText: LocalizedStringKey {
        account.deletedAt != nil ? "Deleted" : account.disabled ? "Disabled" : "Active"
    }
}

// MARK: Column

/// M9.1: the table of all accounts with search and the active, disabled and deleted filters.
struct UsersColumn: View {
    let workspace: AdminWorkspace
    var focus: FocusState<MailColumn?>.Binding
    @State private var sort = [KeyPathComparator(\UserRow.name, comparator: .localizedStandard)]

    var body: some View {
        @Bindable var workspace = workspace
        let users = workspace.users
        AdminStateView(state: users.state, retry: { Task { await users.load() } }) {
            if users.filteredAccounts.isEmpty {
                if users.query.isEmpty, users.filter == .all {
                    EmptyStateView(
                        title: "No users", systemImage: "person.2", message: "Create the first account.",
                        action: StateAction("New User…") { workspace.usersSheet = .create })
                } else {
                    EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No account fits the search or the filter.")
                }
            } else {
                table(users)
            }
        }
        .toolbar { UsersToolbar(workspace: workspace) }
        .task(id: ObjectIdentifier(users)) {
            if users.state == .idle { await users.load() }
            if workspace.context.isPrimaryAdmin, workspace.system.usageState == .idle { await workspace.system.loadUsage() }
        }
        .sheet(item: $workspace.usersSheet) { sheet in
            switch sheet {
            case .create: CreateUserSheet(workspace: workspace)
            case .resetPassword: StepUpSheet(workspace: workspace, kind: .resetPassword)
            case .recoveryLink: StepUpSheet(workspace: workspace, kind: .recoveryLink)
            case .delete(let account): DeleteAccountSheet(workspace: workspace, account: account)
            }
        }
        .adminProblemAlert(users.problem, suppressed: workspace.usersSheet != nil) { users.clearProblem() }
        .accessibilityIdentifier("users.column")
    }

    private func table(_ users: UsersAdminModel) -> some View {
        @Bindable var workspace = workspace
        let storage = Dictionary(
            (workspace.system.usage?.users ?? []).map { ($0.id, $0.storageBytes) }, uniquingKeysWith: { first, _ in first })
        let rows = users.filteredAccounts.map { UserRow(account: $0, storageBytes: storage[$0.id]) }.sorted(using: sort)
        return Table(rows, selection: $workspace.selectedUserID, sortOrder: $sort) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                UserNameCell(row: row)
            }
            .width(min: 140, ideal: 190)
            TableColumn("Email", value: \.email, comparator: .localizedStandard) { row in
                Text(verbatim: row.email).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 140, ideal: 190)
            TableColumn("Role", value: \.roleRank) { row in
                Text(row.roleText).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 90, ideal: 130)
            TableColumn("Status", value: \.statusRank) { row in
                Text(row.statusText)
                    .foregroundStyle(row.statusRank == 0 ? Color.secondary : TMColor.warning)
            }
            .width(min: 70, ideal: 80)
            TableColumn("Storage", value: \.storageSort) { row in
                if let bytes = row.storageBytes {
                    Text(Int64(bytes).fileSizeText).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "—").foregroundStyle(.tertiary)
                }
            }
            .width(min: 70, ideal: 90)
            TableColumn("Last Activity", value: \.activity) { row in
                if let date = row.account.lastSignInAt {
                    Text(date, format: .dateTime.day().month(.abbreviated).year()).foregroundStyle(.secondary)
                } else {
                    Text("Never").foregroundStyle(.tertiary)
                }
            }
            .width(min: 90, ideal: 110)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                UserMenu(workspace: workspace, account: row.account)
            }
        }
        .focused(focus, equals: .list)
        .accessibilityIdentifier("users.table")
    }
}

private struct UserNameCell: View {
    let row: UserRow

    var body: some View {
        HStack(spacing: 8) {
            AvatarView(name: row.account.name, email: row.email, size: 24)
                .accessibilityHidden(true)
            Text(verbatim: row.name).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("user.\(row.email)")
    }
}

private struct UserMenu: View {
    let workspace: AdminWorkspace
    let account: ManagedAccount

    var body: some View {
        let users = workspace.users
        if account.deletedAt != nil {
            Button("Restore") { Task { await users.restore(account) } }
        } else {
            let delete = users.availability(of: .delete, for: account)
            Button("Delete…", role: .destructive) { workspace.usersSheet = .delete(account) }
                .disabled(!delete.isAvailable)
        }
        Divider()
        Button("Copy Email Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(account.email, forType: .string)
        }
    }
}

private struct UsersToolbar: ToolbarContent {
    let workspace: AdminWorkspace

    var body: some ToolbarContent {
        let users = workspace.users
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New User", systemImage: "person.badge.plus") { workspace.usersSheet = .create }
                .help("Create an account")
                .accessibilityIdentifier("users.new")
            Menu {
                Picker("Show", selection: Binding(get: { users.filter }, set: { users.filter = $0 })) {
                    Text("All Accounts").tag(UsersAdminModel.Filter.all)
                    Text("Active").tag(UsersAdminModel.Filter.active)
                    Text("Disabled").tag(UsersAdminModel.Filter.disabled)
                    Text("Deleted").tag(UsersAdminModel.Filter.deleted)
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter", systemImage: users.filter == .all
                    ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filter the accounts")
            .accessibilityIdentifier("users.filter")
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await users.load() } }
                .help("Reload the accounts")
                .accessibilityIdentifier("users.refresh")
        }
        ToolbarItem(placement: .status) {
            if let seats = users.seats {
                Text(seats.limit.map { String(localized: "\(seats.used) of \($0) seats") } ?? String(localized: "\(seats.used) accounts"))
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("users.seats")
            }
        }
    }
}

// MARK: Inspector

/// The detail of the selected account: its fields, rights, mailboxes and the security and delete actions.
struct UserInspector: View {
    let workspace: AdminWorkspace
    @State private var edit: UsersAdminModel.Edit?
    /// The account `edit` was made from: the form waits until it is the one on show.
    @State private var editID: String?

    var body: some View {
        let users = workspace.users
        Group {
            if let id = workspace.selectedUserID {
                AdminStateView(state: users.detailState, retry: { Task { await users.loadDetail(id: id) } }) {
                    if let detail = users.detail, detail.id == id {
                        form(detail, users)
                    }
                }
            } else {
                EmptyStateView(title: "No user selected", systemImage: "person", message: "Select an account to see and change its details.")
            }
        }
        .task(id: workspace.selectedUserID) {
            guard let id = workspace.selectedUserID else { return }
            await users.loadDetail(id: id)
        }
        .onChange(of: users.detail, initial: true) { _, detail in
            edit = detail.map(UsersAdminModel.Edit.init)
            editID = detail?.id
        }
    }

    @ViewBuilder
    private func form(_ detail: ManagedAccountDetail, _ users: UsersAdminModel) -> some View {
        let account = users.accounts.first { $0.id == detail.id }
        let editAvailability = users.availability(of: .edit)
        let bound = Binding($edit)
        Form {
            Section {
                HStack(spacing: 12) {
                    AvatarView(name: detail.name, email: detail.email, size: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: detail.name.isEmpty ? detail.email : detail.name).font(TMTypography.screenTitle)
                        Text(verbatim: detail.email).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            if let bound, editID == detail.id {
                accountSection(bound, detail: detail, users: users, availability: editAvailability)
                if bound.wrappedValue.role == .admin { rightsSection(bound, users: users) }
            }
            Section("Mailboxes") {
                if users.detailMailboxes.isEmpty {
                    Text("No mailboxes").foregroundStyle(.secondary)
                } else {
                    ForEach(users.detailMailboxes) { mailbox in
                        Text(verbatim: mailbox.address).textSelection(.enabled)
                    }
                }
                Text("Sharing of shared mailboxes is under Mailboxes & Sharing.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            Section("Security") {
                AdminActionButton(
                    title: "Reset Password…", symbol: "key", availability: users.availability(of: .resetPassword),
                    identifier: "user.resetPassword"
                ) {
                    users.clearProblem()
                    workspace.usersSheet = .resetPassword
                }
                AdminActionButton(
                    title: "Create Recovery Link…", symbol: "link", availability: users.availability(of: .recoveryLink),
                    identifier: "user.recoveryLink"
                ) {
                    users.clearProblem()
                    workspace.usersSheet = .recoveryLink
                }
            }
            Section("Account") {
                if let account, account.deletedAt != nil {
                    AdminActionButton(
                        title: "Restore", symbol: "arrow.uturn.backward", availability: users.availability(of: .restore, for: account),
                        identifier: "user.restore"
                    ) { Task { await users.restore(account) } }
                } else if let account {
                    AdminActionButton(
                        title: "Delete Account…", symbol: "trash", availability: users.availability(of: .delete), identifier: "user.delete",
                        role: .destructive
                    ) {
                        users.clearProblem()
                        workspace.usersSheet = .delete(account)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("user.inspector")
    }

    @ViewBuilder
    private func accountSection(
        _ edit: Binding<UsersAdminModel.Edit>, detail: ManagedAccountDetail, users: UsersAdminModel,
        availability: AdminActionAvailability
    ) -> some View {
        let canEdit = availability.isAvailable
        let roleAvailability = users.availability(of: .changeRole)
        Section("Details") {
            TextField("Name", text: edit.name)
                .disabled(!canEdit)
                .accessibilityIdentifier("user.name")
            Picker("Role", selection: edit.role) {
                Text("User").tag(UserRole.user)
                Text("Administrator").tag(UserRole.admin)
            }
            .disabled(!roleAvailability.isAvailable)
            .accessibilityIdentifier("user.role")
            if case .disabled(let reason) = roleAvailability, canEdit {
                Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("user.role.reason")
            }
            Toggle("Account disabled", isOn: edit.disabled)
                .disabled(!canEdit)
                .accessibilityIdentifier("user.disabled")
            Toggle("Drive", isOn: edit.driveEnabled)
                .disabled(!canEdit)
                .accessibilityIdentifier("user.drive")
            TextField("Forward mail to", text: edit.forwardingEmail, prompt: Text("No forwarding"))
                .disabled(!canEdit || !detail.canForwardEmail)
                .help(detail.canForwardEmail ? Text("Forward every message to this address.") : Text("Forwarding needs a Pro or Team licence."))
                .accessibilityIdentifier("user.forwarding")
            if case .disabled(let reason) = availability {
                Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("user.edit.reason")
            }
            AdminProblemLabel(problem: users.problem, identifier: "user.problem")
            HStack {
                Spacer()
                Button("Revert") { self.edit = UsersAdminModel.Edit(detail) }
                    .disabled(edit.wrappedValue == UsersAdminModel.Edit(detail))
                    .accessibilityIdentifier("user.revert")
                Button("Save") { Task { await users.save(edit.wrappedValue) } }
                    .disabled(!canEdit || edit.wrappedValue == UsersAdminModel.Edit(detail) || users.isWorking)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("user.save")
            }
        }
    }

    @ViewBuilder
    private func rightsSection(_ edit: Binding<UsersAdminModel.Edit>, users: UsersAdminModel) -> some View {
        let availability = users.availability(of: .changeAdminRights)
        Section("Administration Rights") {
            Toggle("Manage mailboxes", isOn: edit.canManageMailboxes)
                .disabled(!users.availability(of: .edit).isAvailable)
                .accessibilityIdentifier("user.rights.mailboxes")
            Toggle("Manage domains", isOn: edit.canManageDomains)
                .disabled(!availability.isAvailable)
                .accessibilityIdentifier("user.rights.domains")
            Toggle("Manage users", isOn: edit.canManageUsers)
                .disabled(!availability.isAvailable)
                .accessibilityIdentifier("user.rights.users")
            if case .disabled(let reason) = availability {
                Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("user.rights.reason")
            }
        }
    }
}

// MARK: Sheets

/// Creates an account with its first mailbox (plans/01 M9.1).
struct CreateUserSheet: View {
    let workspace: AdminWorkspace
    @State private var username = ""
    @State private var domainID = ""
    @State private var password = ""
    @State private var role = UserRole.user
    @State private var aliases: [AliasDraft] = []

    struct AliasDraft: Identifiable {
        let id = UUID()
        var localPart = ""
        var domainID = ""
    }

    var body: some View {
        let users = workspace.users
        let domains = workspace.domains
        let createAdmin: AdminActionAvailability = workspace.context.isPrimaryAdmin ? .available : .disabled(.needsPrimaryAdmin)
        AdminSheet(title: "New User") {
            Form {
                TextField("User name", text: $username, prompt: Text("ada"))
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("user.create.username")
                Picker("Domain", selection: $domainID) {
                    ForEach(domains.domains.filter { $0.status == .active }) { domain in
                        Text(verbatim: "@\(domain.hostname)").tag(domain.id)
                    }
                }
                .accessibilityIdentifier("user.create.domain")
                GeneratedPasswordField(title: "Password", password: $password, identifier: "user.create.password")
                Picker("Role", selection: $role) {
                    Text("User").tag(UserRole.user)
                    Text("Administrator").tag(UserRole.admin)
                }
                .disabled(!createAdmin.isAvailable)
                .accessibilityIdentifier("user.create.role")
                if case .disabled(let reason) = createAdmin {
                    Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                }
                Section("Aliases") {
                    ForEach($aliases) { $alias in
                        HStack {
                            TextField("Alias", text: $alias.localPart).autocorrectionDisabled()
                            Picker("Domain", selection: $alias.domainID) {
                                ForEach(domains.domains.filter { $0.status == .active }) { domain in
                                    Text(verbatim: "@\(domain.hostname)").tag(domain.id)
                                }
                            }
                            .labelsHidden()
                            Button("Remove", systemImage: "minus.circle") { aliases.removeAll { $0.id == alias.id } }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Alias", systemImage: "plus") { aliases.append(AliasDraft(domainID: domainID)) }
                        .accessibilityIdentifier("user.create.addAlias")
                }
            }
            .formStyle(.columns)
            AdminProblemLabel(problem: users.problem, identifier: "user.create.problem")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { workspace.usersSheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("user.create.cancel")
                Button("Create") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(username.isEmpty || domainID.isEmpty || password.isEmpty || users.isWorking)
                    .accessibilityIdentifier("user.create.submit")
            }
        }
        .task {
            users.clearProblem()
            if domains.state == .idle { await domains.load(includeDNS: false) }
            if domainID.isEmpty { domainID = domains.domains.first { $0.status == .active }?.id ?? "" }
        }
    }

    private func create() async {
        let users = workspace.users
        let chosen = aliases.filter { !$0.localPart.isEmpty }.map {
            AdminAccountCreate.Alias(domainID: $0.domainID.isEmpty ? domainID : $0.domainID, localPart: $0.localPart)
        }
        guard let created = await users.create(username: username, domainID: domainID, password: password, role: role, aliases: chosen)
        else { return }
        workspace.usersSheet = nil
        workspace.selectedUserID = created.id
    }
}

/// The step-up of plans/01 M9.1: the admin proves who they are with their own password and code, for this one change.
struct StepUpSheet: View {
    enum Kind { case resetPassword, recoveryLink }

    let workspace: AdminWorkspace
    let kind: Kind
    @State private var newPassword = ""
    @State private var adminPassword = ""
    @State private var code = ""
    @State private var didReset = false

    var body: some View {
        let users = workspace.users
        let name = users.detail.map { $0.name.isEmpty ? $0.email : $0.name } ?? ""
        AdminSheet(title: kind == .resetPassword ? "Reset Password" : "Recovery Link") {
            if let link = users.recoveryLink {
                recovery(link, name: name)
            } else if didReset {
                Label("The password of \(name) was changed. Every device of the account is signed out.", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("stepUp.done.text")
                HStack {
                    Spacer()
                    Button("Done") { workspace.usersSheet = nil }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("stepUp.done")
                }
            } else {
                form(users, name: name)
            }
        }
        .task { users.clearProblem() }
    }

    @ViewBuilder
    private func form(_ users: UsersAdminModel, name: String) -> some View {
        Group {
            if kind == .resetPassword {
                Text("Choose a new password for \(name). To confirm it is you, enter your own password and a code.")
            } else {
                Text("Create a link that lets \(name) set up a new passkey. To confirm it is you, enter your own password and a code.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        if kind == .resetPassword {
            GeneratedPasswordField(title: "New password for \(name)", password: $newPassword, identifier: "stepUp.newPassword")
        }
        SecureField("Your password", text: $adminPassword)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("stepUp.adminPassword")
        TextField("Your code", text: $code)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .accessibilityIdentifier("stepUp.code")
        AdminProblemLabel(problem: users.problem, identifier: "stepUp.problem")
        HStack {
            if users.isWorking { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel", role: .cancel) { workspace.usersSheet = nil }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("stepUp.cancel")
            Button(kind == .resetPassword ? "Reset Password" : "Create Link") { Task { await submit(users) } }
                .keyboardShortcut(.defaultAction)
                .disabled(adminPassword.isEmpty || code.isEmpty || (kind == .resetPassword && newPassword.isEmpty) || users.isWorking)
                .accessibilityIdentifier("stepUp.submit")
        }
    }

    private func recovery(_ link: AccountRecoveryLink, name: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send this link to \(name). It works once and is valid for \(link.expiresInMinutes) minutes.")
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: link.link.absoluteString)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("stepUp.link")
            HStack {
                CopyButton(text: link.link.absoluteString, title: "Copy Link", identifier: "stepUp.copyLink", isSecret: true)
                Spacer()
                Button("Done") {
                    workspace.users.dismissRecoveryLink()
                    workspace.usersSheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("stepUp.done")
            }
        }
    }

    private func submit(_ users: UsersAdminModel) async {
        let trimmedCode: String? = code.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .resetPassword:
            if await users.resetPassword(newPassword: newPassword, adminPassword: adminPassword, code: trimmedCode) {
                didReset = true
                newPassword = ""
            }
        case .recoveryLink:
            _ = await users.createRecoveryLink(adminPassword: adminPassword, code: trimmedCode)
        }
        adminPassword = ""
        code = ""
    }
}

/// Deleting an account: where its Drive and calendar go, and its name typed to confirm.
struct DeleteAccountSheet: View {
    let workspace: AdminWorkspace
    let account: ManagedAccount
    @State private var transferID = ""

    var body: some View {
        let users = workspace.users
        TypeToConfirmSheet(
            title: "Delete “\(users.confirmationName(for: account))”?",
            message: "The account is deleted and can be restored later. Its Drive and calendar go to the account you pick.",
            expected: users.confirmationName(for: account), actionTitle: "Delete Account", identifier: "user.delete",
            problem: users.problem, isWorking: users.isWorking,
            onCancel: { workspace.usersSheet = nil },
            onConfirm: { typed in
                Task {
                    let target = users.accounts.first { $0.id == transferID }
                    if await users.delete(account, transferTo: target, confirmation: typed) {
                        workspace.usersSheet = nil
                        workspace.selectedUserID = nil
                    }
                }
            },
            extra: {
                Picker("Hand over Drive and calendar to", selection: $transferID) {
                    Text("Nobody").tag("")
                    ForEach(users.accounts.filter { $0.deletedAt == nil && $0.id != account.id }) { other in
                        Text(verbatim: other.email).tag(other.id)
                    }
                }
                .accessibilityIdentifier("user.delete.transfer")
            })
            .task { users.clearProblem() }
    }
}
