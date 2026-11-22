import Foundation
import Security
import TMAuth
import TMModel

/// Keys in the file-based login keychain.
///
/// `TMAuth.KeychainCredentialStore` uses the data protection keychain, which needs a keychain access group from a
/// signing team. A build signed with "Sign to Run Locally" has none (`errSecMissingEntitlement`), so this store
/// leaves the data protection flag out. With a team, switch to `KeychainCredentialStore(accessGroup:)` (plans/01 M0.1).
/// An ad-hoc signature changes with every build, so macOS may ask once after a rebuild before it hands the key over.
struct LoginKeychainCredentialStore: CredentialStore {
    private static let service = "TarleMail"

    func save(_ credential: AccountCredential, for account: AccountID) throws {
        let data = try JSONEncoder().encode(credential)
        var add = query(for: account)
        add[kSecValueData as String] = data
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(for: account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw LoginKeychainError(status: status) }
    }

    func load(for account: AccountID) throws -> AccountCredential? {
        var search = query(for: account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw LoginKeychainError(status: status) }
        return try JSONDecoder().decode(AccountCredential.self, from: data)
    }

    func delete(for account: AccountID) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginKeychainError(status: status) }
    }

    private func query(for account: AccountID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account.rawValue,
        ]
    }
}

struct LoginKeychainError: Error, Equatable {
    var status: OSStatus
}
