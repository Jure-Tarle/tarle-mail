import Foundation
import Synchronization
import TMModel

/// Secret storage per account. The only place a key is persisted (plans/03 section 5, rule 5).
public protocol CredentialStore: Sendable {
    func save(_ credential: AccountCredential, for account: AccountID) throws
    func load(for account: AccountID) throws -> AccountCredential?
    /// Deleting a missing item is not an error.
    func delete(for account: AccountID) throws
}

/// For tests and previews.
public final class InMemoryCredentialStore: CredentialStore {
    private let items = Mutex<[AccountID: AccountCredential]>([:])

    public init() {}

    public func save(_ credential: AccountCredential, for account: AccountID) throws {
        items.withLock { $0[account] = credential }
    }

    public func load(for account: AccountID) throws -> AccountCredential? {
        items.withLock { $0[account] }
    }

    public func delete(for account: AccountID) throws {
        items.withLock { _ = $0.removeValue(forKey: account) }
    }
}
