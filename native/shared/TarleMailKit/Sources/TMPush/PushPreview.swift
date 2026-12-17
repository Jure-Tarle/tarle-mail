/// The `mf.enc` envelope the server builds in `encryptPreview` (`native-crypto.ts`). All fields are base64 or base64url.
public struct EncryptedPreview: Codable, Sendable, Equatable {
    /// Ephemeral public key, raw uncompressed P-256 point.
    public let epk: String
    public let salt: String
    public let iv: String
    /// AES-GCM ciphertext with the 16-byte tag appended.
    public let ct: String

    public init(epk: String, salt: String, iv: String, ct: String) {
        self.epk = epk
        self.salt = salt
        self.iv = iv
        self.ct = ct
    }
}

/// The decrypted notification content. `fromName` and `subject` are null on the server when unknown.
public struct PushPreview: Codable, Sendable, Equatable {
    /// The full From header, for example `"Name" <address>`.
    public let from: String
    public let fromName: String?
    public let subject: String?
    public let messageId: String

    public init(from: String, fromName: String?, subject: String?, messageId: String) {
        self.from = from
        self.fromName = fromName
        self.subject = subject
        self.messageId = messageId
    }
}
