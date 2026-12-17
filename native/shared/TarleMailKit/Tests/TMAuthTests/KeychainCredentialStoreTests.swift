import Foundation
import Security
import Testing
import TMModel
@testable import TMAuth

struct CredentialStoreTests {
    private func sample() -> AccountCredential {
        AccountCredential(
            key: "ep_secret", keyId: "key_1", keyKind: .device, email: "me@example.com", scopes: ["jmap", "drive"],
            sessionURL: URL(string: "https://mail.example.com:8443/jmap/session")!)
    }

    @Test func credentialDoesNotPrintItsKey() {
        let credential = sample()
        #expect(!"\(credential)".contains("ep_secret"))
        #expect(!String(reflecting: credential).contains("ep_secret"))
        #expect(credential.serverURL == URL(string: "https://mail.example.com:8443")!)
    }

    @Test func inMemoryStoreRoundTrips() throws {
        let store = InMemoryCredentialStore()
        let account = AccountID(rawValue: "user_1")
        #expect(try store.load(for: account) == nil)
        try store.save(sample(), for: account)
        #expect(try store.load(for: account) == sample())
        try store.delete(for: account)
        try store.delete(for: account)
        #expect(try store.load(for: account) == nil)
    }

    @Test func inMemoryStoreListsItsAccounts() throws {
        let store = InMemoryCredentialStore()
        #expect(try store.allAccounts().isEmpty)
        try store.save(sample(), for: AccountID(rawValue: "user_1"))
        try store.save(sample(), for: AccountID(rawValue: "user_2"))
        #expect(Set(try store.allAccounts()) == [AccountID(rawValue: "user_1"), AccountID(rawValue: "user_2")])
        try store.delete(for: AccountID(rawValue: "user_1"))
        #expect(try store.allAccounts() == [AccountID(rawValue: "user_2")])
    }

    /// The data protection keychain needs the `keychain-access-groups` entitlement, which an unsigned
    /// `swift test` binary does not have. The test then reports itself as skipped rather than passing.
    @Test func keychainStoreRoundTripsWhenEntitled() throws {
        let store = KeychainCredentialStore()
        let account = AccountID(rawValue: "tmauth-test-\(UUID().uuidString)")
        do {
            try store.save(sample(), for: account)
        } catch let error as KeychainError where error.status == errSecMissingEntitlement {
            try Test.cancel("Keychain needs the keychain-access-groups entitlement; run inside the signed app test host")
        }
        defer { try? store.delete(for: account) }

        #expect(try store.load(for: account) == sample())
        #expect(try store.allAccounts().contains(account))
        var updated = sample()
        updated.scopes = ["jmap"]
        try store.save(updated, for: account)
        #expect(try store.load(for: account) == updated)
        try store.delete(for: account)
        #expect(try store.load(for: account) == nil)
        #expect(try !store.allAccounts().contains(account))
        try store.delete(for: account)
    }
}
