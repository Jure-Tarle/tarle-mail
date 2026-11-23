import Foundation
import TMPush

/// Turns an incoming APNs payload into what the user sees (plans/02 I7.3). The Notification Service Extension calls it
/// with the key from the shared keychain; the unit tests call it with the server's test vector.
///
/// The preview is shown only when everything lines up: the user allows previews, the push carries `mf.enc`, the device
/// key is there and the ciphertext authenticates. In every other case the notification says "New message" and nothing
/// about the mail, so a missing key or a tampered payload never shows content and never fails loudly.
enum PushNotificationProcessor {
    /// nil when the payload is not one of ours (the extension then leaves the notification as it came).
    static func content(
        userInfo: [AnyHashable: Any], previewsEnabled: Bool, key: () -> PushPrivateKey?
    ) -> NotificationContent? {
        guard let payload = try? PushPayload(userInfo: userInfo) else { return nil }
        let thread = payload.threadId ?? payload.mailboxId
        if previewsEnabled, let enc = payload.enc, let key = key(),
            let preview = try? PreviewDecryptor(key: key).decrypt(enc)
        {
            return NotificationContent(
                title: sender(of: preview), body: nonBlank(preview.subject) ?? String(localized: "(No subject)"),
                threadIdentifier: thread,
                userInfo: NotificationRoute.userInfo(account: payload.accountId, mailbox: payload.mailboxId, email: preview.messageId),
                messageID: preview.messageId)
        }
        return NotificationContent(
            title: String(localized: "Tarle Mail"), body: String(localized: "New message"), threadIdentifier: thread,
            userInfo: NotificationRoute.userInfo(account: payload.accountId, mailbox: payload.mailboxId, email: nil),
            messageID: nil)
    }

    private static func sender(of preview: PushPreview) -> String {
        nonBlank(preview.fromName) ?? nonBlank(preview.from) ?? String(localized: "New message")
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
