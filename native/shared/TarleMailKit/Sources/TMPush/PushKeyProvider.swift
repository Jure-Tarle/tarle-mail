import CryptoKit
import Foundation

/// The device's P-256 key-agreement key: Secure Enclave when the hardware has one, otherwise a software key.
public enum PushPrivateKey: Sendable {
    case secureEnclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
    case software(P256.KeyAgreement.PrivateKey)

    public var publicKey: P256.KeyAgreement.PublicKey {
        switch self {
        case .secureEnclave(let key): key.publicKey
        case .software(let key): key.publicKey
        }
    }

    /// Raw uncompressed point (65 bytes, 0x04 prefix), base64: the `publicKey` the server registers.
    public var publicKeyBase64: String {
        publicKey.x963Representation.base64EncodedString()
    }

    func sharedSecret(with other: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
        switch self {
        case .secureEnclave(let key): try key.sharedSecretFromKeyAgreement(with: other)
        case .software(let key): try key.sharedSecretFromKeyAgreement(with: other)
        }
    }
}

/// Creates the device key once and loads it again afterwards, in the app and in the Notification Service Extension.
///
/// The stored blob is one tag byte followed by the key material: the Secure Enclave `dataRepresentation`
/// (an opaque handle, useless off this device) or the software key's raw scalar.
public struct PushKeyProvider: Sendable {
    private static let secureEnclaveTag: UInt8 = 1
    private static let softwareTag: UInt8 = 2

    private let store: any PushKeyStore
    private let preferSecureEnclave: Bool

    public init(store: any PushKeyStore, preferSecureEnclave: Bool = SecureEnclave.isAvailable) {
        self.store = store
        self.preferSecureEnclave = preferSecureEnclave
    }

    /// The stored key, or nil when none was created yet (the extension must not create one).
    public func existingKey() throws(PushError) -> PushPrivateKey? {
        guard let blob = try store.load() else { return nil }
        guard let tag = blob.first else { throw .keyStore("stored key is empty") }
        let material = blob.dropFirst()
        do {
            switch tag {
            case Self.secureEnclaveTag:
                return .secureEnclave(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: Data(material)))
            case Self.softwareTag:
                return .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: material))
            default:
                throw PushError.keyStore("unknown key format \(tag)")
            }
        } catch let error as PushError {
            throw error
        } catch {
            throw .keyStore("stored key is unreadable")
        }
    }

    /// The stored key; creates and persists one on first use.
    public func loadOrCreateKey() throws(PushError) -> PushPrivateKey {
        if let key = try existingKey() { return key }
        if preferSecureEnclave, let key = try? Self.makeSecureEnclaveKey() {
            try store.save(Data([Self.secureEnclaveTag]) + key.dataRepresentation)
            return .secureEnclave(key)
        }
        let key = P256.KeyAgreement.PrivateKey()
        try store.save(Data([Self.softwareTag]) + key.rawRepresentation)
        return .software(key)
    }

    /// Base64 of the 65-byte uncompressed public key, ready for `PUT /api/mobile/push`.
    public func publicKeyBase64() throws(PushError) -> String {
        try loadOrCreateKey().publicKeyBase64
    }

    /// Removes the key, for example on sign-out of the last account.
    public func deleteKey() throws(PushError) {
        try store.delete()
    }

    /// Usable by the extension while the device is locked after the first unlock, never leaving this device.
    private static func makeSecureEnclaveKey() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error
        ) else {
            throw error!.takeRetainedValue()
        }
        return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
    }
}
