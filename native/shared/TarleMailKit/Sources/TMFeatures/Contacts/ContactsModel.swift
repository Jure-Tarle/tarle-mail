import Foundation
import Observation
import TMModel
import TMServerAPI

/// The address book of one Tarle Mail mailbox (`/api/v1/contacts`, scope `contacts`). Contacts belong to a mailbox:
/// reading needs read access to it, every change needs full access (the server answers 404 otherwise).
@MainActor
@Observable
public final class ContactsModel {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public private(set) var state: State = .loading
    public private(set) var contacts: [Contact] = []
    public private(set) var mailboxID: String?
    private var loads = 0

    public init(session: AccountSession) {
        self.session = session
    }

    /// The mailboxes whose address book the user may read, the primary one first.
    public var mailboxes: [MeProfile.Mailbox] {
        (session.profile?.mailboxes ?? []).filter(\.permission.canRead).sorted { ($0.isPrimary ? 0 : 1, $0.address) < ($1.isPrimary ? 0 : 1, $1.address) }
    }

    public var currentMailbox: MeProfile.Mailbox? { mailboxes.first { $0.id == mailboxID } }

    /// Whether the user may add, edit, block and delete here.
    public var canManage: Bool { currentMailbox?.permission.canManage ?? false }

    public func select(mailbox id: String, query: String) async {
        mailboxID = id
        await load(query: query)
    }

    /// Loads the list for the current mailbox (the first one the first time). `query` filters by name or address.
    public func load(query: String = "") async {
        loads += 1
        let current = loads
        if mailboxID == nil || currentMailbox == nil { mailboxID = mailboxes.first?.id }
        guard let mailboxID else {
            if session.profile == nil {
                await session.refreshProfile()
                if let failure = session.profileFailure { state = .failed(failure) }
                if session.profile != nil { await load(query: query) }
            } else {
                state = .loaded
                contacts = []
            }
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let found = try await session.services.api.contacts.list(mailboxID: mailboxID, query: trimmed.isEmpty ? nil : trimmed)
            guard current == loads else { return }
            contacts = found
            state = .loaded
        } catch {
            guard current == loads else { return }
            if contacts.isEmpty || LoadFailure(error) != .offline { state = .failed(LoadFailure(error)) }
        }
    }

    public func contact(address: String) -> Contact? {
        contacts.first { $0.email.caseInsensitiveCompare(address) == .orderedSame }
    }

    // MARK: Changes

    /// Each returns why the change failed, nil when it worked.
    public func save(address: String, name: String, isNew: Bool) async -> LoadFailure? {
        await change { api, mailbox in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return isNew
                ? try await api.create(mailboxID: mailbox, address: address, displayName: trimmed.isEmpty ? nil : trimmed)
                : try await api.update(mailboxID: mailbox, address: address, displayName: trimmed)
        }
    }

    public func setBlocked(_ blocked: Bool, address: String) async -> LoadFailure? {
        await change { api, mailbox in
            blocked
                ? try await api.block(mailboxID: mailbox, address: address)
                : try await api.unblock(mailboxID: mailbox, address: address)
        }
    }

    public func delete(address: String) async -> LoadFailure? {
        guard let mailboxID else { return .notFound }
        do {
            try await session.services.api.contacts.delete(mailboxID: mailboxID, address: address)
            contacts.removeAll { $0.email.caseInsensitiveCompare(address) == .orderedSame }
            return nil
        } catch {
            return Self.failure(error)
        }
    }

    private func change(_ work: (ContactsAPI, String) async throws -> Contact) async -> LoadFailure? {
        guard canManage, let mailboxID else { return .forbidden }
        do {
            let changed = try await work(session.services.api.contacts, mailboxID)
            if let index = contacts.firstIndex(where: { $0.email.caseInsensitiveCompare(changed.email) == .orderedSame }) {
                // Block and unblock answer with some fields only: keep what the list already knew.
                var merged = contacts[index]
                merged.displayName = changed.displayName ?? merged.displayName
                merged.blocked = changed.blocked
                merged.id = changed.id ?? merged.id
                merged.source = changed.source ?? merged.source
                contacts[index] = merged
            } else {
                contacts.append(changed)
                contacts.sort { $0.sortKey.localizedCaseInsensitiveCompare($1.sortKey) == .orderedAscending }
            }
            return nil
        } catch {
            return Self.failure(error)
        }
    }

    /// The server hides a mailbox the user may not manage behind a 404; say what that means here.
    private static func failure(_ error: any Error) -> LoadFailure {
        let failure = LoadFailure(error)
        return failure == .notFound ? .failed(String(localized: "You need full access to this mailbox to change its contacts.")) : failure
    }
}

extension Contact {
    public var title: String {
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? email : name
    }

    public var sortKey: String { title }
}
