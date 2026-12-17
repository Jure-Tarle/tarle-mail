import Foundation
import Observation
import TMModel
import TMServerAPI

/// Accounts: list with search and filter, create, detail and changes, password reset and recovery link with a step-up,
/// delete with a transfer target and restore (plans/01 M9.1, plans/02 I9). A delegated admin (user rights without being
/// the primary admin) cannot touch admins, roles or administration rights: those actions report themselves as disabled.
@MainActor
@Observable
public final class UsersAdminModel {
    public enum Filter: Equatable, Sendable, CaseIterable {
        case all, active, disabled, deleted
    }

    public enum Action: Equatable, Sendable {
        case edit, changeRole, changeAdminRights, createAdmin, resetPassword, recoveryLink, delete, restore
    }

    /// The editable fields of an account, prefilled from its detail. The server needs all of them on every save.
    public struct Edit: Equatable, Sendable {
        public var name: String
        public var role: UserRole
        public var disabled: Bool
        public var canManageMailboxes: Bool
        public var canManageDomains: Bool
        public var canManageUsers: Bool
        public var driveEnabled: Bool
        /// Empty clears the address. Needs a Pro or Team licence.
        public var forwardingEmail: String

        public init(_ detail: ManagedAccountDetail) {
            name = detail.name
            role = detail.role
            disabled = detail.disabled
            canManageMailboxes = detail.canManageMailboxes
            canManageDomains = detail.canManageDomains
            canManageUsers = detail.canManageUsers
            driveEnabled = detail.driveEnabled
            forwardingEmail = detail.forwardingEmail ?? ""
        }
    }

    public static let passwordLengths = 8...128

    public let context: AdminContext
    public private(set) var state: AdminLoadState = .idle
    public private(set) var accounts: [ManagedAccount] = []
    public private(set) var seats: AdminAccountList.Seats?
    public var query = ""
    public var filter: Filter = .all

    public private(set) var detailState: AdminLoadState = .idle
    public private(set) var detail: ManagedAccountDetail?
    public private(set) var detailMailboxes: [AccountMailbox] = []
    /// The last recovery link; shown once, then ``dismissRecoveryLink()``.
    public private(set) var recoveryLink: AccountRecoveryLink?

    public private(set) var isWorking = false
    public private(set) var problem: AdminFailure?

    public init(context: AdminContext) {
        self.context = context
    }

    private var api: AdminUsersAPI { context.api.adminUsers }

    // MARK: List

    /// The accounts matching ``query`` and ``filter``, in the server's order.
    public var filteredAccounts: [ManagedAccount] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return accounts.filter { account in
            let matchesFilter =
                switch filter {
                case .all: true
                case .active: account.deletedAt == nil && !account.disabled
                case .disabled: account.deletedAt == nil && account.disabled
                case .deleted: account.deletedAt != nil
                }
            guard matchesFilter else { return false }
            return needle.isEmpty || account.name.localizedStandardContains(needle)
                || account.email.localizedStandardContains(needle)
        }
    }

    public func load() async {
        state = .loading
        switch await context.attempt({ try await api.accounts() }) {
        case .success(let list):
            accounts = list.accounts
            seats = list.seats
            state = .loaded
        case .failure(let failure):
            state = .failed(failure)
        }
    }

    // MARK: What the admin may do

    /// Whether `action` may be offered for `account`. When the account's detail is loaded its flags (`editable`,
    /// `canChangeRole`, `passwordSet`) count as well.
    public func availability(of action: Action, for account: ManagedAccount) -> AdminActionAvailability {
        availability(
            of: action, id: account.id, role: account.role, isPrimaryAdmin: account.isPrimaryAdmin,
            deleted: account.deletedAt != nil)
    }

    /// The same for the open account, from its detail; disabled while none is loaded.
    public func availability(of action: Action) -> AdminActionAvailability {
        guard let detail else { return .disabled(.notEditable) }
        let deleted = accounts.first { $0.id == detail.id }?.deletedAt != nil
        return availability(
            of: action, id: detail.id, role: detail.role, isPrimaryAdmin: detail.isPrimaryAdmin, deleted: deleted)
    }

    private func availability(
        of action: Action, id: String, role: UserRole, isPrimaryAdmin: Bool, deleted: Bool
    ) -> AdminActionAvailability {
        let primary = context.isPrimaryAdmin
        let known = detail?.id == id ? detail : nil
        switch action {
        case .createAdmin:
            return primary ? .available : .disabled(.needsPrimaryAdmin)
        case .restore:
            return deleted ? .available : .disabled(.notEditable)
        case .edit, .changeRole, .changeAdminRights, .resetPassword, .recoveryLink, .delete:
            if deleted { return .disabled(.deletedAccount) }
            if !primary && role == .admin { return .disabled(.adminAccount) }
            if let known, !known.editable { return .disabled(.notEditable) }
            switch action {
            case .changeRole:
                if !primary { return .disabled(.needsPrimaryAdmin) }
                if let known, !known.canChangeRole { return .disabled(.notEditable) }
            case .changeAdminRights:
                if !primary { return .disabled(.needsPrimaryAdmin) }
            case .resetPassword:
                if let known, !known.passwordSet { return .disabled(.passkeyOnly) }
            case .delete:
                if id == context.currentUserID { return .disabled(.ownAccount) }
                if isPrimaryAdmin { return .disabled(.primaryAdminAccount) }
            default:
                break
            }
            return .available
        }
    }

    // MARK: Create

    /// A random password from an alphabet without look-alike characters, with a letter of each case, a digit and a symbol.
    public static func generatePassword(length: Int = 20) -> String {
        let groups = ["abcdefghjkmnpqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "-_.!#$%&*+=?"].map(Array.init)
        var characters = groups.map { $0.randomElement()! }
        let all = groups.flatMap { $0 }
        while characters.count < max(length, groups.count) { characters.append(all.randomElement()!) }
        return String(characters.shuffled())
    }

    /// Creates an account with its primary mailbox. Only the primary admin creates admins.
    @discardableResult
    public func create(
        username: String, domainID: String, password: String, role: UserRole = .user,
        aliases: [AdminAccountCreate.Alias] = []
    ) async -> ManagedAccount? {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !username.contains("@"), !username.contains(where: \.isWhitespace) else {
            problem = .invalid("Enter a user name without @ or spaces.")
            return nil
        }
        guard Self.passwordLengths.contains(password.count) else {
            problem = .invalid("The password needs 8 to 128 characters.")
            return nil
        }
        guard role == .user || context.isPrimaryAdmin else {
            problem = .forbidden
            return nil
        }
        let create = AdminAccountCreate(
            username: username, domainID: domainID, password: password, role: role == .admin ? .admin : nil,
            aliases: aliases.isEmpty ? nil : aliases)
        guard let created = await perform({ try await api.createAccount(create) }) else { return nil }
        accounts.append(created)
        return created
    }

    // MARK: Detail

    public func loadDetail(id: String) async {
        detailState = .loading
        recoveryLink = nil
        let result = await context.attempt {
            let detail = try await api.account(id: id)
            // The list of mailboxes is a nice-to-have next to the detail.
            let mailboxes = (try? await api.accountMailboxes(id: id)) ?? []
            return (detail, mailboxes)
        }
        switch result {
        case .success(let loaded):
            detail = loaded.0
            detailMailboxes = loaded.1
            detailState = .loaded
        case .failure(let failure):
            detail = nil
            detailMailboxes = []
            detailState = .failed(failure)
        }
    }

    /// Saves the edited fields of the open account. A delegated admin's role and rights stay as they are, and trying to
    /// change them is refused without a request.
    @discardableResult
    public func save(_ edit: Edit) async -> Bool {
        guard let detail else { return false }
        guard let update = makeUpdate(edit, for: detail) else { return false }
        guard await perform({ try await api.updateAccount(id: detail.id, update) }) != nil else { return false }
        await refreshAfterChange(id: detail.id)
        return true
    }

    private func makeUpdate(_ edit: Edit, for detail: ManagedAccountDetail) -> AdminAccountUpdate? {
        let name = edit.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            problem = .invalid("The name must not be empty.")
            return nil
        }
        let rightsChanged =
            edit.canManageDomains != detail.canManageDomains || edit.canManageUsers != detail.canManageUsers
        let roleChanged = edit.role != detail.role
        guard !(roleChanged && !(context.isPrimaryAdmin && detail.canChangeRole)), !(rightsChanged && !context.isPrimaryAdmin)
        else {
            problem = .forbidden
            return nil
        }
        guard detail.editable else {
            problem = .forbidden
            return nil
        }
        let forwarding = edit.forwardingEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return AdminAccountUpdate(
            name: name, role: edit.role, disabled: edit.disabled, canManageMailboxes: edit.canManageMailboxes,
            canManageDomains: rightsChanged ? edit.canManageDomains : nil,
            canManageUsers: rightsChanged ? edit.canManageUsers : nil,
            driveEnabled: edit.driveEnabled == detail.driveEnabled ? nil : edit.driveEnabled,
            forwardingEmail: forwarding == (detail.forwardingEmail ?? "") ? nil : forwarding)
    }

    // MARK: Password reset and recovery link

    /// Resets the password of the open account: first the step-up (the admin's password and code prove it is them,
    /// for this one account), then the change with the single-use token. A failed step-up changes nothing; a lost
    /// answer of the change is not retried, so the admin asks for a new step-up.
    @discardableResult
    public func resetPassword(newPassword: String, adminPassword: String, code: String?) async -> Bool {
        guard let detail else { return false }
        guard availability(of: .resetPassword).isAvailable else {
            problem = .forbidden
            return false
        }
        guard Self.passwordLengths.contains(newPassword.count) else {
            problem = .invalid("The password needs 8 to 128 characters.")
            return false
        }
        guard let token = await stepUp(.passwordReset, for: detail, password: adminPassword, code: code) else { return false }
        let update = AdminAccountUpdate(
            name: detail.name, role: detail.role, disabled: detail.disabled, canManageMailboxes: detail.canManageMailboxes,
            password: newPassword, stepUpToken: token)
        guard await perform({ try await api.updateAccount(id: detail.id, update) }) != nil else { return false }
        return true
    }

    /// Asks for a passkey enrolment link (valid 30 minutes) after a step-up. The link lands in ``recoveryLink``.
    @discardableResult
    public func createRecoveryLink(adminPassword: String, code: String?) async -> Bool {
        guard let detail else { return false }
        guard availability(of: .recoveryLink).isAvailable else {
            problem = .forbidden
            return false
        }
        guard let token = await stepUp(.recoveryLink, for: detail, password: adminPassword, code: code) else { return false }
        guard let link = await perform({ try await api.recoveryLink(id: detail.id, stepUpToken: token) }) else {
            return false
        }
        recoveryLink = link
        return true
    }

    public func dismissRecoveryLink() {
        recoveryLink = nil
    }

    private func stepUp(
        _ action: StepUpAction, for detail: ManagedAccountDetail, password: String, code: String?
    ) async -> String? {
        let code = code?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else {
            problem = .invalid("Enter your password.")
            return nil
        }
        let client = context.api
        return await perform {
            try await client.me.stepUp(
                password: password, code: code?.isEmpty == false ? code : nil, action: action, targetUserID: detail.id)
        }
    }

    // MARK: Delete and restore

    /// The name an admin types to confirm deleting `account`: its name, or its address when it has no name.
    public func confirmationName(for account: ManagedAccount) -> String {
        account.name.isEmpty ? account.email : account.name
    }

    /// Soft-deletes `account`; its Drive and calendar go to `transferTo`. `confirmation` must be the account's name.
    @discardableResult
    public func delete(_ account: ManagedAccount, transferTo: ManagedAccount? = nil, confirmation: String) async -> Bool {
        guard availability(of: .delete, for: account).isAvailable else {
            problem = .forbidden
            return false
        }
        guard confirmation.trimmingCharacters(in: .whitespacesAndNewlines) == confirmationName(for: account) else {
            problem = .confirmationMismatch
            return false
        }
        if let transferTo, transferTo.id == account.id || transferTo.deletedAt != nil {
            problem = .invalid("Pick another, active account to receive the data.")
            return false
        }
        guard await perform({ try await api.deleteAccounts(ids: [account.id], transferToID: transferTo?.id) }) != nil
        else { return false }
        if detail?.id == account.id { detail = nil }
        await reloadList()
        return true
    }

    @discardableResult
    public func restore(_ account: ManagedAccount) async -> Bool {
        guard availability(of: .restore, for: account).isAvailable else {
            problem = .invalid("The account is not deleted.")
            return false
        }
        guard await perform({ try await api.restoreAccount(id: account.id) }) != nil else { return false }
        await reloadList()
        return true
    }

    public func clearProblem() {
        problem = nil
    }

    // MARK: Helpers

    private func refreshAfterChange(id: String) async {
        await loadDetail(id: id)
        await reloadList()
    }

    /// Refreshes the list without leaving the loaded state.
    private func reloadList() async {
        if case .success(let list) = await context.attempt({ try await api.accounts() }) {
            accounts = list.accounts
            seats = list.seats
        }
    }

    /// Runs one change; nil when it failed (the reason is in ``problem``).
    private func perform<T>(_ call: () async throws -> T) async -> T? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        switch await context.attempt(call) {
        case .success(let value):
            return value
        case .failure(let failure):
            problem = failure
            return nil
        }
    }
}
