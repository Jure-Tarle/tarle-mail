import Foundation
import Synchronization
import TMModel

/// Secret storage per account. The only place a key is persisted (plans/03 section 5, rule 5).
public protocol CredentialStore: Sendable {
    func save(_ credential: AccountCredential, for account: AccountID) throws
    func load(for account: AccountID) throws -> AccountCredential?
    /// Deleting a missing item is not an error.
    func delete(for account: AccountID) throws
    /// Every account that has a key in the store, in no particular order. For finding keys the app no longer knows
    /// (a reinstall keeps the keychain).
    func allAccounts() throws -> [AccountID]
}

extension CredentialStore {
    /// A store that cannot list its items reports none, so nothing is cleaned up by mistake.
    public func allAccounts() throws -> [AccountID] { [] }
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

    public func allAccounts() throws -> [AccountID] {
        items.withLock { Array($0.keys) }
    }
}
