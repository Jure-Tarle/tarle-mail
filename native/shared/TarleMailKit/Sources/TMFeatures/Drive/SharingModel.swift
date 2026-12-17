import Foundation
import Observation
import TMModel
import TMServerAPI

/// Sharing of one Drive item with other users and by public link (plans/01 M8.4, plans/02 I8.4). Owner only.
@MainActor
@Observable
public final class SharingModel {
    public enum State: Equatable {
        case loading
        case loaded
        /// Only the owner of a file or folder shares it; the item belongs to someone else or is an attachment.
        case notOwner
        case offline
        case failed(LoadFailure)
    }

    public enum Problem: Equatable, Sendable {
        case invalidEmail
        /// The server knows no account with this address (404) or it is the user's own (400).
        case rejected(String)
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public let item: DriveEntry
    public private(set) var state: State = .loading
    public private(set) var shares: [DriveShare] = []
    public private(set) var linkToken: String?
    /// Contacts matching the address being typed; empty when the account has no contacts access.
    public private(set) var suggestions: [Contact] = []
    public private(set) var isWorking = false
    public private(set) var problem: Problem?

    @ObservationIgnored private var suggestionGeneration = 0

    public init(session: AccountSession, item: DriveEntry) {
        self.session = session
        self.item = item
        if !Self.isShareable(item) { state = .notOwner }
    }

    private static func isShareable(_ item: DriveEntry) -> Bool {
        item.role == .owner && item.source == nil
    }

    // MARK: Derived state

    public var isLinkEnabled: Bool { linkToken != nil }

    /// `<server>/d/<token>`; nil while the link is off.
    public var linkURL: URL? {
        linkToken.map { session.account.serverURL.appending(components: "d", $0) }
    }

    /// The public link never expires. The UI shows this next to the link (plans/01 M8.4, plans/02 I8.4).
    public var linkNeverExpires: Bool { isLinkEnabled }

    // MARK: Loading

    public func load() async {
        guard Self.isShareable(item) else {
            state = .notOwner
            return
        }
        do {
            let sharing = try await session.services.api.drive.sharing(id: item.id)
            shares = sharing.shares
            linkToken = sharing.linkToken
            state = .loaded
        } catch {
            apply(LoadFailure(error))
        }
    }

    private func apply(_ failure: LoadFailure) {
        switch failure {
        case .offline: state = .offline
        default: state = .failed(failure)
        }
    }

    // MARK: Changes

    /// Shares the item with the account that has this address.
    @discardableResult
    public func add(email: String, role: DriveShareRole) async -> Bool {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.looksLikeAddress(address) else {
            problem = .invalidEmail
            return false
        }
        return await change {
            self.shares = try await $0.addShare(id: self.item.id, email: address, role: role)
        }
    }

    @discardableResult
    public func remove(_ share: DriveShare) async -> Bool {
        await change {
            self.shares = try await $0.removeShare(id: self.item.id, shareID: share.id)
        }
    }

    /// Turns the public link on or off. Turning it off kills the old link; turning it on again keeps the token.
    @discardableResult
    public func setLink(enabled: Bool) async -> Bool {
        await change {
            self.linkToken = try await $0.setLink(id: self.item.id, enabled: enabled)
        }
    }

    public func clearProblem() {
        problem = nil
    }

    private func change(_ call: (DriveAPI) async throws -> Void) async -> Bool {
        guard state == .loaded, !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        do {
            try await call(session.services.api.drive)
            return true
        } catch {
            problem = Self.problem(for: error)
            return false
        }
    }

    private static func problem(for error: any Error) -> Problem {
        switch error {
        case APIError.notFound(let message), APIError.badRequest(let message):
            .rejected(message ?? String(localized: "The server rejected the request."))
        default:
            .failed(LoadFailure(error))
        }
    }

    private static func looksLikeAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !text.contains(where: \.isWhitespace)
    }

    // MARK: Address completion

    /// Looks for contacts of the account's primary mailbox. A newer call supersedes an older one; a failure or a
    /// key without contacts access leaves no suggestions (the user can still type the address).
    public func searchContacts(_ text: String) async {
        suggestionGeneration += 1
        let current = suggestionGeneration
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, session.features.contacts,
            let mailbox = session.profile?.mailboxes.first(where: \.isPrimary)
        else {
            suggestions = []
            return
        }
        let found = (try? await session.services.api.contacts.search(query: query, mailboxID: mailbox.id, limit: 8)) ?? []
        guard current == suggestionGeneration else { return }
        suggestions = found.filter { !$0.blocked }
    }
}
