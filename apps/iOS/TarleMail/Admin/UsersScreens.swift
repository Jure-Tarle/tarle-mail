import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI
import UIKit

extension ManagedAccount {
    var displayName: String { name.isEmpty ? email : name }

    var roleText: LocalizedStringKey {
        isPrimaryAdmin ? "Primary administrator" : role == .admin ? "Administrator" : "User"
    }

    var statusText: LocalizedStringKey {
        deletedAt != nil ? "Deleted" : disabled ? "Disabled" : "Active"
    }
}

// MARK: List

/// M9.1: the accounts with search and the active, disabled and deleted filters.
struct UsersScreen: View {
    let workspace: AdminWorkspace
    @State private var sheet: Sheet?
    @State private var pendingRestore: ManagedAccount?

    enum Sheet: Identifiable {
        case create
        case delete(ManagedAccount)

        var id: String {
            switch self {
            case .create: "create"
            case .delete(let account): "delete-\(account.id)"
            }
        }
    }

    var body: some View {
        let users = workspace.users
        @Bindable var model = users
        AdminStateView(state: users.state, retry: { Task { await users.load() } }) {
            if users.filteredAccounts.isEmpty {
                if users.query.isEmpty, users.filter == .all {
                    EmptyStateView(
                        title: "No users", systemImage: "person.2", message: "Create the first account.",
                        action: StateAction("New User…") { sheet = .create })
                } else {
                    EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No account fits the search or the filter.")
                }
            } else {
                list(users)
            }
        }
        .navigationTitle("Users")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or address")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $model.filter) {
                        Text("All Accounts").tag(UsersAdminModel.Filter.all)
                        Text("Active").tag(UsersAdminModel.Filter.active)
                        Text("Disabled").tag(UsersAdminModel.Filter.disabled)
                        Text("Deleted").tag(UsersAdminModel.Filter.deleted)
                    }
                } label: {
                    Label("Filter", systemImage: users.filter == .all
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("users.filter")
                Button("New User", systemImage: "person.badge.plus") {
                    users.clearProblem()
                    sheet = .create
                }
                .accessibilityIdentifier("users.new")
            }
        }
        .task(id: ObjectIdentifier(users)) {
            if users.state == .idle { await users.load() }
            if workspace.context.isPrimaryAdmin, workspace.system.usageState == .idle { await workspace.system.loadUsage() }
        }
        .refreshable { await users.load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .create: CreateUserSheet(workspace: workspace) { self.sheet = nil }
            case .delete(let account): DeleteAccountSheet(workspace: workspace, account: account) { self.sheet = nil }
            }
        }
        .adminProblemAlert(users.problem, suppressed: sheet != nil) { users.clearProblem() }
        .accessibilityIdentifier("users.screen")
    }

    private func list(_ users: UsersAdminModel) -> some View {
        let storage = Dictionary(
            (workspace.system.usage?.users ?? []).map { ($0.id, $0.storageBytes) }, uniquingKeysWith: { first, _ in first })
        return List {
            Section {
                ForEach(users.filteredAccounts) { account in
                    NavigationLink(value: AdminRoute.user(account.id)) {
                        UserRow(account: account, storageBytes: storage[account.id])
                    }
                    .swipeActions(edge: .trailing) { swipe(account, users) }
                    .accessibilityIdentifier("user.\(account.email)")
                }
            } footer: {
                if let seats = users.seats {
                    Text(seats.limit.map { String(localized: "\(seats.used) of \($0) seats") } ?? String(localized: "\(seats.used) accounts"))
                        .accessibilityIdentifier("users.seats")
                }
            }
        }
        .accessibilityIdentifier("users.list")
    }

    @ViewBuilder
    private func swipe(_ account: ManagedAccount, _ users: UsersAdminModel) -> some View {
        if account.deletedAt != nil {
            Button("Restore", systemImage: "arrow.uturn.backward") { Task { await users.restore(account) } }
                .tint(TMColor.accent)
        } else {
            Button("Delete…", systemImage: "trash", role: .destructive) { sheet = .delete(account) }
                .disabled(!users.availability(of: .delete, for: account).isAvailable)
        }
    }
}

private struct UserRow: View {
    let account: ManagedAccount
    let storageBytes: Double?

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: account.name, email: account.email, size: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: account.displayName).lineLimit(1)
                Text(verbatim: account.email)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(account.roleText)
                    Text(account.statusText)
                        .foregroundStyle(account.deletedAt != nil || account.disabled ? TMColor.warning : TMColor.secondaryLabel)
                    if let bytes = storageBytes { Text(Int64(bytes).fileSizeText) }
                }
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Detail

/// The detail of one account as a grouped form: its fields, rights, mailboxes and the security and delete actions.
struct UserDetailScreen: View {
    let workspace: AdminWorkspace
    let id: String
    @State private var edit: UsersAdminModel.Edit?
    @State private var editID: String?
    @State private var sheet: Sheet?
    @Environment(\.dismiss) private var dismiss

    enum Sheet: Identifiable {
        case resetPassword, recoveryLink
        case delete(ManagedAccount)

        var id: String {
            switch self {
            case .resetPassword: "resetPassword"
            case .recoveryLink: "recoveryLink"
            case .delete(let account): "delete-\(account.id)"
            }
        }
    }

    var body: some View {
        let users = workspace.users
        AdminStateView(state: users.detailState, retry: { Task { await users.loadDetail(id: id) } }) {
            if let detail = users.detail, detail.id == id {
                form(detail, users)
            }
        }
        .navigationTitle(users.detail.map { $0.name.isEmpty ? $0.email : $0.name } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await users.loadDetail(id: id) }
        .onChange(of: users.detail, initial: true) { _, detail in
            edit = detail.map(UsersAdminModel.Edit.init)
            editID = detail?.id
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .resetPassword: StepUpSheet(workspace: workspace, kind: .resetPassword) { self.sheet = nil }
            case .recoveryLink: StepUpSheet(workspace: workspace, kind: .recoveryLink) { self.sheet = nil }
            case .delete(let account):
                DeleteAccountSheet(workspace: workspace, account: account) {
                    self.sheet = nil
                    if users.accounts.first(where: { $0.id == account.id })?.deletedAt != nil { dismiss() }
                }
            }
        }
        .adminProblemAlert(users.problem, suppressed: sheet != nil || editID == id) { users.clearProblem() }
        .accessibilityIdentifier("user.screen")
    }

    @ViewBuilder
    private func form(_ detail: ManagedAccountDetail, _ users: UsersAdminModel) -> some View {
        let account = users.accounts.first { $0.id == detail.id }
        let bound = Binding($edit)
        Form {
            Section {
                HStack(spacing: 12) {
                    AvatarView(name: detail.name, email: detail.email, size: 48)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: detail.name.isEmpty ? detail.email : detail.name).font(TMTypography.screenTitle)
                        Text(verbatim: detail.email).foregroundStyle(TMColor.secondaryLabel).textSelection(.enabled)
                    }
                }
            }
            if let bound, editID == detail.id {
                accountSection(bound, detail: detail, users: users)
                if bound.wrappedValue.role == .admin { rightsSection(bound, users: users) }
            }
            Section("Mailboxes") {
                if users.detailMailboxes.isEmpty {
                    Text("No mailboxes").foregroundStyle(TMColor.secondaryLabel)
                } else {
                    ForEach(users.detailMailboxes) { mailbox in
                        Text(verbatim: mailbox.address).textSelection(.enabled)
                    }
                }
                AdminFootnote("Sharing of shared mailboxes is under Mailboxes & Sharing.")
            }
            Section("Security") {
                AdminActionButton(
                    title: "Reset Password…", symbol: "key", availability: users.availability(of: .resetPassword),
                    identifier: "user.resetPassword"
                ) {
                    users.clearProblem()
                    sheet = .resetPassword
                }
                AdminActionButton(
                    title: "Create Recovery Link…", symbol: "link", availability: users.availability(of: .recoveryLink),
                    identifier: "user.recoveryLink"
                ) {
                    users.clearProblem()
                    sheet = .recoveryLink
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
                        sheet = .delete(account)
                    }
                }
            }
        }
        .accessibilityIdentifier("user.inspector")
    }

    @ViewBuilder
    private func accountSection(
        _ edit: Binding<UsersAdminModel.Edit>, detail: ManagedAccountDetail, users: UsersAdminModel
    ) -> some View {
        let availability = users.availability(of: .edit)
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
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(!canEdit || !detail.canForwardEmail)
                .accessibilityIdentifier("user.forwarding")
            if !detail.canForwardEmail { AdminFootnote("Forwarding needs a Pro or Team licence.") }
            if case .disabled(let reason) = availability {
                Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("user.edit.reason")
            }
            AdminProblemLabel(problem: users.problem, identifier: "user.problem")
            Button("Save") { Task { await users.save(edit.wrappedValue) } }
                .disabled(!canEdit || edit.wrappedValue == UsersAdminModel.Edit(detail) || users.isWorking)
                .accessibilityIdentifier("user.save")
            if edit.wrappedValue != UsersAdminModel.Edit(detail) {
                Button("Revert") { self.edit = UsersAdminModel.Edit(detail) }
                    .accessibilityIdentifier("user.revert")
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
    let close: () -> Void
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
        let activeDomains = domains.domains.filter { $0.status == .active }
        let createAdmin: AdminActionAvailability = workspace.context.isPrimaryAdmin ? .available : .disabled(.needsPrimaryAdmin)
        NavigationStack {
            Form {
                Section {
                    TextField("User name", text: $username, prompt: Text("ada"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("user.create.username")
                    Picker("Domain", selection: $domainID) {
                        ForEach(activeDomains) { domain in
                            Text(verbatim: "@\(domain.hostname)").tag(domain.id)
                        }
                    }
                    .accessibilityIdentifier("user.create.domain")
                }
                Section("Password") {
                    GeneratedPasswordField(title: "Password", password: $password, identifier: "user.create.password")
                }
                Section {
                    Picker("Role", selection: $role) {
                        Text("User").tag(UserRole.user)
                        Text("Administrator").tag(UserRole.admin)
                    }
                    .disabled(!createAdmin.isAvailable)
                    .accessibilityIdentifier("user.create.role")
                    if case .disabled(let reason) = createAdmin { Text(reason.text).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel) }
                }
                Section("Aliases") {
                    ForEach($aliases) { $alias in
                        HStack {
                            TextField("Alias", text: $alias.localPart)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Picker("Domain", selection: $alias.domainID) {
                                ForEach(activeDomains) { domain in Text(verbatim: "@\(domain.hostname)").tag(domain.id) }
                            }
                            .labelsHidden()
                        }
                    }
                    .onDelete { aliases.remove(atOffsets: $0) }
                    Button("Add Alias", systemImage: "plus") { aliases.append(AliasDraft(domainID: domainID)) }
                        .accessibilityIdentifier("user.create.addAlias")
                }
                if users.problem != nil {
                    Section { AdminProblemLabel(problem: users.problem, identifier: "user.create.problem") }
                }
            }
            .navigationTitle("New User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: close)
                        .accessibilityIdentifier("user.create.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(username.isEmpty || domainID.isEmpty || password.isEmpty || users.isWorking)
                        .accessibilityIdentifier("user.create.submit")
                }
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
        guard await users.create(username: username, domainID: domainID, password: password, role: role, aliases: chosen) != nil
        else { return }
        close()
    }
}

/// The step-up of plans/01 M9.1: the admin proves who they are with their own password and code, for this one change.
struct StepUpSheet: View {
    enum Kind { case resetPassword, recoveryLink }

    let workspace: AdminWorkspace
    let kind: Kind
    let close: () -> Void
    @State private var newPassword = ""
    @State private var adminPassword = ""
    @State private var code = ""
    @State private var didReset = false

    var body: some View {
        let users = workspace.users
        let name = users.detail.map { $0.name.isEmpty ? $0.email : $0.name } ?? ""
        NavigationStack {
            Group {
                if let link = users.recoveryLink {
                    recovery(link, name: name)
                } else if didReset {
                    done(name: name)
                } else {
                    form(users, name: name)
                }
            }
            .navigationTitle(kind == .resetPassword ? "Reset Password" : "Recovery Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if users.recoveryLink == nil, !didReset {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: close)
                            .accessibilityIdentifier("stepUp.cancel")
                    }
                }
            }
        }
        .interactiveDismissDisabled(users.recoveryLink != nil)
        .task { users.clearProblem() }
    }

    private func form(_ users: UsersAdminModel, name: String) -> some View {
        Form {
            Section {
                if kind == .resetPassword {
                    GeneratedPasswordField(title: "New password for \(name)", password: $newPassword, identifier: "stepUp.newPassword")
                }
            } header: {
                if kind == .resetPassword { Text("New password") }
            } footer: {
                if kind == .resetPassword {
                    Text("Choose a new password for \(name). To confirm it is you, enter your own password and a code.")
                } else {
                    Text("Create a link that lets \(name) set up a new passkey. To confirm it is you, enter your own password and a code.")
                }
            }
            Section("Confirm It Is You") {
                SecureField("Your password", text: $adminPassword)
                    .textContentType(.password)
                    .accessibilityIdentifier("stepUp.adminPassword")
                TextField("Your code", text: $code)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("stepUp.code")
            }
            if users.problem != nil {
                Section { AdminProblemLabel(problem: users.problem, identifier: "stepUp.problem") }
            }
            Section {
                HStack {
                    Button(kind == .resetPassword ? "Reset Password" : "Create Link") { Task { await submit(users) } }
                        .disabled(adminPassword.isEmpty || code.isEmpty || (kind == .resetPassword && newPassword.isEmpty) || users.isWorking)
                        .accessibilityIdentifier("stepUp.submit")
                    if users.isWorking { ProgressView() }
                }
            }
        }
    }

    private func done(name: String) -> some View {
        Form {
            Section {
                Label("The password of \(name) was changed. Every device of the account is signed out.", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("stepUp.done.text")
            }
            Section {
                Button("Done", action: close)
                    .accessibilityIdentifier("stepUp.done")
            }
        }
    }

    private func recovery(_ link: AccountRecoveryLink, name: String) -> some View {
        Form {
            Section {
                Text(verbatim: link.link.absoluteString)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("stepUp.link")
                CopyButton(text: link.link.absoluteString, title: "Copy Link", identifier: "stepUp.copyLink", isSecret: true)
                ShareLink(item: link.link) { Label("Share Link", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("stepUp.shareLink")
            } footer: {
                Text("Send this link to \(name). It works once and is valid for \(link.expiresInMinutes) minutes.")
            }
            Section {
                Button("Done") {
                    workspace.users.dismissRecoveryLink()
                    close()
                }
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
    let close: () -> Void
    @State private var transferID = ""

    var body: some View {
        let users = workspace.users
        TypeToConfirmSheet(
            title: "Delete “\(users.confirmationName(for: account))”?",
            message: "The account is deleted and can be restored later. Its Drive and calendar go to the account you pick.",
            expected: users.confirmationName(for: account), actionTitle: "Delete Account", identifier: "user.delete",
            problem: users.problem, isWorking: users.isWorking,
            onCancel: close,
            onConfirm: { typed in
                Task {
                    let target = users.accounts.first { $0.id == transferID }
                    if await users.delete(account, transferTo: target, confirmation: typed) { close() }
                }
            },
            extra: {
                Section {
                    Picker("Hand over Drive and calendar to", selection: $transferID) {
                        Text("Nobody").tag("")
                        ForEach(users.accounts.filter { $0.deletedAt == nil && $0.id != account.id }) { other in
                            Text(verbatim: other.email).tag(other.id)
                        }
                    }
                    .accessibilityIdentifier("user.delete.transfer")
                }
            })
            .task { users.clearProblem() }
    }
}
