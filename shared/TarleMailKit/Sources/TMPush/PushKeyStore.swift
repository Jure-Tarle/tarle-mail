import Foundation
import Security
import Synchronization

/// Persistence for the device key blob. The Keychain implementation is shared with the extension through an access group.
public protocol PushKeyStore: Sendable {
    func load() throws(PushError) -> Data?
    func save(_ blob: Data) throws(PushError)
    func delete() throws(PushError)
}

/// Process-local store for tests and previews.
public final class InMemoryPushKeyStore: PushKeyStore {
    private let blob = Mutex<Data?>(nil)

    public init() {}

    public func load() throws(PushError) -> Data? { blob.withLock { $0 } }
    public func save(_ data: Data) throws(PushError) { blob.withLock { $0 = data } }
    public func delete() throws(PushError) { blob.withLock { $0 = nil } }
}

/// Generic-password item, readable after the first unlock and never synced or backed up off the device.
public struct KeychainPushKeyStore: PushKeyStore {
    public static let defaultService = "TarleMail.push"

    private let service: String
    private let account: String
    private let accessGroup: String?

    /// - Parameter accessGroup: the shared Keychain access group, so the Notification Service Extension can read the key.
    public init(service: String = KeychainPushKeyStore.defaultService, account: String = "device-key", accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    private var identity: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func load() throws(PushError) -> Data? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw .keyStore("Keychain read failed (\(status))")
        }
    }

    public func save(_ blob: Data) throws(PushError) {
        var attributes: [String: Any] = [
            kSecValueData as String: blob,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(identity as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            attributes.merge(identity) { current, _ in current }
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw .keyStore("Keychain write failed (\(status))") }
    }

    public func delete() throws(PushError) {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw .keyStore("Keychain delete failed (\(status))")
        }
    }
}
