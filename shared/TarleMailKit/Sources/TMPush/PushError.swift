/// Failures of the push layer. None of them carry key material or message content.
public enum PushError: Error, Equatable, Sendable {
    /// A field of the encrypted preview is not valid base64 or base64url.
    case invalidEncoding(field: String)
    /// The ephemeral public key is not a valid uncompressed P-256 point.
    case invalidEphemeralKey
    /// ECDH, key derivation or AES-GCM authentication failed (tampered data or the wrong device key).
    case decryptionFailed
    /// The decrypted bytes are not the expected preview JSON.
    case invalidPreview
    /// The APNs payload lacks `mf.accountId` or `mf.mailboxId`, or `mf.enc` is incomplete.
    case malformedPayload
    /// `mf.v` is not a version this build understands.
    case unsupportedVersion(Int)
    /// The device token is not 32 to 200 hexadecimal characters.
    case invalidDeviceToken
    /// A registration field violates the server schema (topic, accountRef or publicKey).
    case invalidRegistration(field: String)
    /// The device key could not be created, read or stored.
    case keyStore(String)
}
