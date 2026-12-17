import CryptoKit
import Foundation

/// Reverses the server's `encryptPreview`: ECDH with the ephemeral key, HKDF-SHA256 (info `mailflare-push-v1`)
/// to an AES-256-GCM key, then authenticated decryption. Used by the Notification Service Extension.
public struct PreviewDecryptor: Sendable {
    public static let hkdfInfo = Data("mailflare-push-v1".utf8)

    private let key: PushPrivateKey

    public init(key: PushPrivateKey) {
        self.key = key
    }

    /// Throws ``PushError``; tampered ciphertext, a wrong key or malformed input never crash.
    public func decrypt(_ enc: EncryptedPreview) throws(PushError) -> PushPreview {
        let epkData = try Self.field(enc.epk, "epk")
        let salt = try Self.field(enc.salt, "salt")
        let iv = try Self.field(enc.iv, "iv")
        let ct = try Self.field(enc.ct, "ct")

        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: epkData)
        } catch {
            throw .invalidEphemeralKey
        }

        let plaintext: Data
        do {
            let shared = try key.sharedSecret(with: ephemeral)
            let symmetric = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: salt, sharedInfo: Self.hkdfInfo, outputByteCount: 32
            )
            guard ct.count >= 16 else { throw PushError.decryptionFailed }
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: iv), ciphertext: ct.dropLast(16), tag: ct.suffix(16)
            )
            plaintext = try AES.GCM.open(box, using: symmetric)
        } catch {
            throw .decryptionFailed
        }

        do {
            return try JSONDecoder().decode(PushPreview.self, from: plaintext)
        } catch {
            throw .invalidPreview
        }
    }

    private static func field(_ value: String, _ name: String) throws(PushError) -> Data {
        guard let data = Base64Decoding.decode(value) else { throw .invalidEncoding(field: name) }
        return data
    }
}
