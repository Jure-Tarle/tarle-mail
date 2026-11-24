import Foundation
import Observation
import TMModel
import TMServerAPI

/// Mailboxes and their sharing: list, create (personal or shared), limits, ownership, access list with the four
/// permission levels, aliases, storage and delete (plans/01 M9.2, plans/02 I9).
@MainActor
@Observable
public final class MailboxesAdminModel {
    /// A mailbox in the list with the account it belongs to. The server has no mailbox list of its own, so the list is
    /// the mailboxes of every active account.
    public struct Row: Hashable, Sendable, Identifiable {
        public var mailbox: AccountMailbox
        public var ownerID: String
        public var ownerName: String
        public var ownerEmail: String

        public var id: String { mailbox.id }
        public var address: String { mailbox.address }
        /// Nil from a server that does not report it.
        public var type: MailboxType? { mailbox.type }
        /// Nil from a server that does not report it.
        public var storageUsedBytes: Int? { mailbox.storageUsedBytes }
        /// Nil is unlimited once `storageUsedBytes` is known.
        public var storageLimitBytes: Int? { mailbox.storageLimitBytes }
        /// Nil is unlimited (or not reported).
        public var dailySendLimit: Int? { mailbox.dailySendLimit }
    }

    /// Everything the detail of one mailbox shows. Access and aliases are nil when the server does not show them to this
    /// admin (the access list belongs to the owner of a shared mailbox).
    public struct Detail: Equatable, Sendable {
        public var settings: MailboxSettings
        public var storage: MailboxStorage
        public var ownership: MailboxOwnership
        public var access: MailboxAccessList?
        public var aliases: MailboxAliasList?

        public var address: String { "\(settings.localPart)@\(settings.hostname)" }
        public var isShared: Bool { ownership.type == .shared }
    }

    public let context: AdminContext
    public private(set) var state: AdminLoadState = .idle
    public private(set) var rows: [Row] = []
    public var query = ""

    public private(set) var detailState: AdminLoadState = .idle
    public private(set) var detail: Detail?

    public private(set) var isWorking = false
    public private(set) var problem: AdminFailure?

    /// The four levels a member of a shared mailbox can hold, weakest first.
    public let permissionLevels = MailboxPermission.allCases.sorted()

    public init(context: AdminContext) {
        self.context = context
    }

    private var api: AdminUsersAPI { context.api.adminUsers }

    // MARK: List

    public var filteredRows: [Row] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return rows }
        return rows.filter {
            $0.address.localizedStandardContains(needle) || $0.ownerName.localizedStandardContains(needle)
                || ($0.mailbox.displayName?.localizedStandardContains(needle) ?? false)
        }
    }

    public func load() async {
        state = .loading
        let result = await context.attempt { () -> [Row] in
            let accounts = try await api.accounts().accounts.filter { $0.deletedAt == nil }
            var rows: [Row] = []
            for account in accounts {
                for mailbox in try await api.accountMailboxes(id: account.id) {
                    rows.append(Row(mailbox: mailbox, ownerID: account.id, ownerName: account.name, ownerEmail: account.email))
                }
            }
            return rows
        }
        switch result {
        case .success(let rows):
            self.rows = rows
            state = .loaded
        case .failure(let failure):
            state = .failed(failure)
        }
    }

    // MARK: Create and delete

    /// Creates a personal or shared mailbox. A shared one needs the Team licence (the server answers 403).
    @discardableResult
    public func create(
        domainID: String, localPart: String, displayName: String? = nil, type: MailboxType = .personal,
        ownerUserID: String? = nil
    ) async -> CreatedMailbox? {
        guard let localPart = Self.cleaned(localPart) else {
            problem = .invalid("Enter the part of the address before the @.")
            return nil
        }
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let create = AdminMailboxCreate(
            domainID: domainID, localPart: localPart, displayName: name?.isEmpty == false ? name : nil,
            type: type == .shared ? .shared : nil, ownerUserID: type == .personal ? ownerUserID : nil)
        guard let created = await perform({ try await api.createMailbox(create) }) else { return nil }
        await load()
        return created
    }

    /// The name an admin types to confirm deleting a mailbox: its address.
    public func confirmationName(for mailbox: AccountMailbox) -> String {
        mailbox.address
    }

    /// Deletes the mailbox for good (routing first, then the mail). `confirmation` must be its address.
    @discardableResult
    public func delete(_ mailbox: AccountMailbox, confirmation: String) async -> Bool {
        guard confirmation.trimmingCharacters(in: .whitespacesAndNewlines) == confirmationName(for: mailbox) else {
            problem = .confirmationMismatch
            return false
        }
        guard await perform({ try await api.deleteMailbox(id: mailbox.id) }) != nil else { return false }
        rows.removeAll { $0.id == mailbox.id }
        if detail?.settings.id == mailbox.id { detail = nil }
        return true
    }

    // MARK: Detail

    public func loadDetail(id: String) async {
        detailState = .loading
        let result = await context.attempt { () -> Detail in
            let settings = try await api.mailbox(id: id)
            let storage = try await api.storage(mailboxID: id, detail: true)
            let ownership = try await api.ownership(mailboxID: id)
            // Neither of these is shown to every admin; a refusal leaves the section out.
            var access: MailboxAccessList?
            if ownership.type == .shared { access = try? await api.access(mailboxID: id) }
            let aliases = try? await api.aliases(mailboxID: id)
            return Detail(settings: settings, storage: storage, ownership: ownership, access: access, aliases: aliases)
        }
        switch result {
        case .success(let loaded):
            detail = loaded
            detailState = .loaded
        case .failure(let failure):
            detail = nil
            detailState = .failed(failure)
        }
    }

    // MARK: Limits

    /// Changes storage and send limits. `.clear` follows the default of the general settings, `.set(0)` is unlimited.
    @discardableResult
    public func updateLimits(
        storageLimitGb: FieldUpdate<Double> = .unchanged, dailySendLimit: FieldUpdate<Int> = .unchanged
    ) async -> Bool {
        guard let detail else { return false }
        guard detail.storage.canEditLimits else {
            problem = .forbidden
            return false
        }
        if case .set(let gb) = storageLimitGb, gb < 0 || !gb.isFinite {
            problem = .invalid("The storage limit must be 0 or more.")
            return false
        }
        if case .set(let count) = dailySendLimit, count < 0 {
            problem = .invalid("The send limit must be 0 or more.")
            return false
        }
        let update = AdminMailboxUpdate(storageLimitGb: storageLimitGb, dailySendLimit: dailySendLimit)
        let id = detail.settings.id
        guard await perform({ try await api.updateMailbox(id: id, update) }) != nil else { return false }
        await refreshStorage()
        return true
    }

    public func refreshStorage() async {
        guard let id = detail?.settings.id else { return }
        if case .success(let storage) = await context.attempt({ try await api.storage(mailboxID: id, detail: true) }) {
            detail?.storage = storage
        }
    }

    // MARK: Ownership

    /// The accounts a personal owner can be picked from; empty when the ownership cannot change.
    public var ownerCandidates: [MailboxOwnership.Candidate] {
        guard let ownership = detail?.ownership, ownership.canChange else { return [] }
        return ownership.accounts
    }

    /// Makes the mailbox a team mailbox, or one person's (shared access ends then).
    @discardableResult
    public func changeOwnership(to change: MailboxOwnerChange) async -> Bool {
        guard let detail, detail.ownership.canChange, !detail.ownership.isPrimary else {
            problem = .forbidden
            return false
        }
        let id = detail.settings.id
        guard await perform({ try await api.changeOwnership(mailboxID: id, to: change) }) != nil else { return false }
        await loadDetail(id: id)
        await load()
        return true
    }

    // MARK: Access

    /// Gives `userID` the permission, or changes it. Only a shared mailbox has an access list.
    @discardableResult
    public func grant(userID: String, permission: MailboxPermission) async -> Bool {
        guard let detail, detail.isShared, detail.access != nil else {
            problem = .forbidden
            return false
        }
        let id = detail.settings.id
        guard await perform({ try await api.grantAccess(mailboxID: id, userID: userID, permission: permission) }) != nil
        else { return false }
        await reloadAccess(id: id)
        return true
    }

    @discardableResult
    public func revoke(userID: String) async -> Bool {
        guard let detail, detail.isShared, detail.access != nil else {
            problem = .forbidden
            return false
        }
        let id = detail.settings.id
        guard await perform({ try await api.revokeAccess(mailboxID: id, userID: userID) }) != nil else { return false }
        await reloadAccess(id: id)
        return true
    }

    private func reloadAccess(id: String) async {
        if case .success(let access) = await context.attempt({ try await api.access(mailboxID: id) }) {
            detail?.access = access
        }
    }

    // MARK: Aliases

    @discardableResult
    public func addAlias(domainID: String, localPart: String) async -> Bool {
        guard let id = detail?.settings.id else { return false }
        guard let localPart = Self.cleaned(localPart) else {
            problem = .invalid("Enter the part of the address before the @.")
            return false
        }
        guard let aliases = await perform({ try await api.addAlias(mailboxID: id, domainID: domainID, localPart: localPart) })
        else { return false }
        detail?.aliases?.aliases = aliases
        return true
    }

    @discardableResult
    public func removeAlias(_ alias: MailboxAlias) async -> Bool {
        guard let id = detail?.settings.id else { return false }
        guard let aliases = await perform({ try await api.removeAlias(mailboxID: id, aliasID: alias.id) }) else { return false }
        detail?.aliases?.aliases = aliases
        return true
    }

    public func clearProblem() {
        problem = nil
    }

    // MARK: Helpers

    private static func cleaned(_ localPart: String) -> String? {
        let text = localPart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("@"), !text.contains(where: \.isWhitespace) else { return nil }
        return text
    }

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
