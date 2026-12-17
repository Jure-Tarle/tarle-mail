import CryptoKit
import Foundation
import Testing
@testable import TMPush

/// Test vector generated once by `make-vector.mjs` (next to this file), which reimplements
/// `encryptPreview` from the server's `src/lib/push/native-crypto.ts` with Node WebCrypto.
/// To regenerate: `node shared/TarleMailKit/Tests/TMPushTests/make-vector.mjs` and paste the output here.
enum NodeVector {
    static let devicePrivateKeyRaw = "FRkWYflHCRHEcYzrH3VczAcsHUIhiib6290ojJuOFzI="
    static let devicePublicKey = "BDH3zGkJ05SfW+/I4iZq7iqWYtQPeLqVVVM/UHOpXOFZsDttiCPMU5cWsYHmr5TyE5Fe3DsUYhBD8FLzf8WFaPY="
    static let enc = EncryptedPreview(
        epk: "BDuGReWaU7vKOSS5Z8X1JnkoWMTqSsEOhcvUi7kTRlNg+CHJ4D1Zy/Fpz1SvHk/FPk8j8iJeroSMKqdQwqVinhA=",
        salt: "OQ/6mo5qZ8eQeq0mC2STNA==",
        iv: "B5q3vUzBIC0N72Bd",
        ct: "TfF0TXV4bttg6ZeqPF4D6AIJworkmfMAL/gfV/5+f3RK1ZqyKQIQnW3QdJMs5nIJi3s3I3BtrZZHO2Kc8hNgKCaL/gRHMSevxPpX6DysV9XQ5V3P8VjbrxM8udJt9RZrijkn3XTje4vtBCkyUo9ITS6yjd0ElgZ7K9rzZSjZw/JL3fyGdgI/VDDJeNuPogE3GPIeIxIisAyGI1E="
    )
    static let preview = PushPreview(
        from: "\"Ada Lovelace\" <ada@example.com>",
        fromName: "Ada Lovelace",
        subject: "Analytical Engine: Notes",
        messageId: "msg_01HZX3VECTOR"
    )

    static func deviceKey() throws -> PushPrivateKey {
        .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(base64Encoded: devicePrivateKeyRaw)!))
    }
}

private func base64url(_ base64: String) -> String {
    base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func tampered(_ base64: String, byteIndex: Int) -> String {
    var bytes = Data(base64Encoded: base64)!
    bytes[byteIndex] ^= 0x01
    return bytes.base64EncodedString()
}

@Suite struct PreviewDecryptorTests {
    @Test func decryptsServerGeneratedVector() throws {
        let decryptor = PreviewDecryptor(key: try NodeVector.deviceKey())
        #expect(try decryptor.decrypt(NodeVector.enc) == NodeVector.preview)
    }

    @Test func vectorDevicePublicKeyMatchesPrivateKey() throws {
        #expect(try NodeVector.deviceKey().publicKeyBase64 == NodeVector.devicePublicKey)
    }

    @Test func acceptsBase64Url() throws {
        let enc = NodeVector.enc
        let urlSafe = EncryptedPreview(epk: base64url(enc.epk), salt: base64url(enc.salt), iv: base64url(enc.iv), ct: base64url(enc.ct))
        #expect(try PreviewDecryptor(key: try NodeVector.deviceKey()).decrypt(urlSafe) == NodeVector.preview)
    }

    @Test func tamperedCiphertextThrows() throws {
        let enc = NodeVector.enc
        let bad = EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: enc.iv, ct: tampered(enc.ct, byteIndex: 3))
        #expect(throws: PushError.decryptionFailed) { try PreviewDecryptor(key: try NodeVector.deviceKey()).decrypt(bad) }
    }

    @Test func tamperedTagThrows() throws {
        let enc = NodeVector.enc
        let last = Data(base64Encoded: enc.ct)!.count - 1
        let bad = EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: enc.iv, ct: tampered(enc.ct, byteIndex: last))
        #expect(throws: PushError.decryptionFailed) { try PreviewDecryptor(key: try NodeVector.deviceKey()).decrypt(bad) }
    }

    @Test func tamperedSaltThrows() throws {
        let enc = NodeVector.enc
        let bad = EncryptedPreview(epk: enc.epk, salt: tampered(enc.salt, byteIndex: 0), iv: enc.iv, ct: enc.ct)
        #expect(throws: PushError.decryptionFailed) { try PreviewDecryptor(key: try NodeVector.deviceKey()).decrypt(bad) }
    }

    @Test func wrongDeviceKeyThrows() {
        let other = PushPrivateKey.software(P256.KeyAgreement.PrivateKey())
        #expect(throws: PushError.decryptionFailed) { try PreviewDecryptor(key: other).decrypt(NodeVector.enc) }
    }

    @Test func malformedInputThrowsTypedErrors() throws {
        let decryptor = PreviewDecryptor(key: try NodeVector.deviceKey())
        let enc = NodeVector.enc
        #expect(throws: PushError.invalidEncoding(field: "ct")) {
            try decryptor.decrypt(EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: enc.iv, ct: "not base64!"))
        }
        #expect(throws: PushError.invalidEphemeralKey) {
            try decryptor.decrypt(EncryptedPreview(epk: Data(repeating: 4, count: 65).base64EncodedString(), salt: enc.salt, iv: enc.iv, ct: enc.ct))
        }
        #expect(throws: PushError.invalidEphemeralKey) {
            try decryptor.decrypt(EncryptedPreview(epk: "", salt: enc.salt, iv: enc.iv, ct: enc.ct))
        }
        #expect(throws: PushError.decryptionFailed) {
            try decryptor.decrypt(EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: "AAAA", ct: enc.ct))
        }
        #expect(throws: PushError.decryptionFailed) {
            try decryptor.decrypt(EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: enc.iv, ct: "AAAA"))
        }
        #expect(throws: PushError.decryptionFailed) {
            try decryptor.decrypt(EncryptedPreview(epk: enc.epk, salt: enc.salt, iv: enc.iv, ct: ""))
        }
    }
}
