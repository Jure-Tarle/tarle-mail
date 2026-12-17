import AppKit
import Foundation
import UserNotifications

/// `UNUserNotificationCenter` for new mail: local notifications with Archive, Mark as Read and Reply buttons, and the
/// number on the Dock icon. The handler is set by the app once the accounts are open.
@MainActor
final class SystemNotificationCenter: NSObject, MailNotificationCenter, @preconcurrency UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    var handler: NotificationActionHandler?

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        super.init()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
    }

    static var categories: Set<UNNotificationCategory> {
        let archive = UNNotificationAction(
            identifier: MailNotificationAction.archive.rawValue, title: String(localized: "Archive"),
            icon: UNNotificationActionIcon(systemImageName: "archivebox"))
        let markRead = UNNotificationAction(
            identifier: MailNotificationAction.markRead.rawValue, title: String(localized: "Mark as Read"),
            icon: UNNotificationActionIcon(systemImageName: "envelope.open"))
        let reply = UNTextInputNotificationAction(
            identifier: MailNotificationAction.reply.rawValue, title: String(localized: "Reply"),
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Your reply"))
        return [
            UNNotificationCategory(
                identifier: MailNotificationContent.categoryIdentifier, actions: [reply, archive, markRead], intentIdentifiers: [],
                options: []),
            UNNotificationCategory(
                identifier: MailNotificationContent.summaryCategoryIdentifier, actions: [], intentIdentifiers: [], options: []),
        ]
    }

    // MARK: MailNotificationCenter

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func isAuthorized() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    func post(_ content: MailNotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.subtitle = content.subtitle
        body.body = content.body
        body.threadIdentifier = content.threadIdentifier
        body.categoryIdentifier = content.categoryIdentifier
        body.userInfo = content.userInfo
        body.sound = .default
        try? await center.add(UNNotificationRequest(identifier: content.identifier, content: body, trigger: nil))
    }

    func setBadge(_ count: Int) {
        NSApp?.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A notification for a message the user is looking at anyway needs no banner.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        NSApp.isActive ? [] : [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo
        let text = (response as? UNTextInputNotificationResponse)?.userText
        guard let handler else { return }
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            handler.openConversation(userInfo: userInfo)
        case let identifier:
            guard let action = MailNotificationAction(rawValue: identifier) else { return }
            await handler.perform(action, userInfo: userInfo, text: text)
        }
    }
}
