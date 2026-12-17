import Foundation

/// The parts of an APNs payload the app and the extension use, as built by `buildApnsPayload` in the server's `native.ts`:
/// `{ aps: { "thread-id", ... }, mf: { v, accountId, mailboxId, enc? } }`.
public struct PushPayload: Sendable, Equatable {
    public static let supportedVersion = 1

    /// The app's `accountRef` for the account, echoed back by the server.
    public let accountId: String
    public let mailboxId: String
    /// Absent when the user turned previews off or the device registered no public key: show the generic text.
    public let enc: EncryptedPreview?
    /// `aps.thread-id`, the mailbox id, for grouping notifications.
    public let threadId: String?

    public init(accountId: String, mailboxId: String, enc: EncryptedPreview?, threadId: String?) {
        self.accountId = accountId
        self.mailboxId = mailboxId
        self.enc = enc
        self.threadId = threadId
    }

    /// From the notification's `userInfo`.
    public init(userInfo: [AnyHashable: Any]) throws(PushError) {
        guard let mf = userInfo["mf"] as? [String: Any],
              let accountId = mf["accountId"] as? String, !accountId.isEmpty,
              let mailboxId = mf["mailboxId"] as? String, !mailboxId.isEmpty
        else { throw .malformedPayload }
        if let version = mf["v"] {
            guard let number = version as? Int else { throw .malformedPayload }
            guard number == Self.supportedVersion else { throw .unsupportedVersion(number) }
        }
        var enc: EncryptedPreview?
        if let raw = mf["enc"] {
            guard let fields = raw as? [String: Any],
                  let epk = fields["epk"] as? String, let salt = fields["salt"] as? String,
                  let iv = fields["iv"] as? String, let ct = fields["ct"] as? String
            else { throw .malformedPayload }
            enc = EncryptedPreview(epk: epk, salt: salt, iv: iv, ct: ct)
        }
        self.init(
            accountId: accountId, mailboxId: mailboxId, enc: enc,
            threadId: (userInfo["aps"] as? [String: Any])?["thread-id"] as? String
        )
    }

    /// From the JSON body of the APNs request.
    public init(json: Data) throws(PushError) {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw .malformedPayload }
        try self.init(userInfo: object)
    }
}
