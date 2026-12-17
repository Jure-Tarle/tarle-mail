import TMPush
@preconcurrency import UserNotifications

/// Decrypts the preview of a mail push and sets sender and subject (plans/02 I7.3). The server sends `mf.enc`, encrypted
/// to the device's key; the key lives in the shared keychain and never leaves the device. Without preview, key or a
/// valid ciphertext the notification says "New message". The work is synchronous and short, well below the system's
/// time limit for the extension.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        guard let result = request.content.mutableCopy() as? UNMutableNotificationContent,
            let content = PushNotificationProcessor.content(
                userInfo: request.content.userInfo, previewsEnabled: PushAppGroup.showsPreviews(), key: Self.deviceKey)
        else {
            contentHandler(request.content)
            return
        }
        result.title = content.title
        result.body = content.body
        result.threadIdentifier = content.threadIdentifier
        result.categoryIdentifier = NotificationRoute.category
        result.userInfo.merge(content.userInfo) { _, new in new }
        if let account = content.userInfo[NotificationRoute.Key.account], let messageID = content.messageID {
            NotifiedMessages(defaults: PushAppGroup.defaults).insert(messageID, account: account)
        }
        contentHandler(result)
    }

    /// The extension never creates a key: without one the app did not register for previews.
    private static func deviceKey() -> PushPrivateKey? {
        let provider = PushKeyProvider(store: KeychainPushKeyStore(accessGroup: PushAppGroup.keychainAccessGroup))
        return (try? provider.existingKey()) ?? nil
    }
}
