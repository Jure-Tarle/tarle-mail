import Foundation
import UserNotifications

/// What the app lets the user decide about notifications at the system level.
enum NotificationAuthorization: Equatable {
    case notDetermined, denied, authorized
}

/// The part of `UNUserNotificationCenter` the app uses, so the notifier and the settings run against a fake in tests.
@MainActor
protocol NotificationCenterClient: AnyObject {
    func authorization() async -> NotificationAuthorization
    /// Asks the system for alerts, sounds and badges; true when the user allowed them.
    func requestAuthorization() async -> Bool
    func post(_ content: NotificationContent, identifier: String) async
    func setBadge(_ count: Int) async
}

/// The system's notification center, with the mail category and its three actions (plans/02 I7.3).
@MainActor
final class SystemNotificationCenter: NotificationCenterClient {
    private var center: UNUserNotificationCenter { .current() }

    func authorization() async -> NotificationAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .provisional, .ephemeral: .authorized
        @unknown default: .denied
        }
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func post(_ content: NotificationContent, identifier: String) async {
        let mutable = UNMutableNotificationContent()
        mutable.title = content.title
        mutable.body = content.body
        mutable.sound = .default
        mutable.threadIdentifier = content.threadIdentifier
        mutable.categoryIdentifier = NotificationRoute.category
        mutable.userInfo = content.userInfo
        try? await center.add(UNNotificationRequest(identifier: identifier, content: mutable, trigger: nil))
    }

    func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    /// Registered once at launch.
    func registerCategories() {
        center.setNotificationCategories([Self.mailCategory()])
    }

    /// Reply with a text field, Mark as Read and Delete (shown in red); a long press on a mail notification shows
    /// them. Every action changes the account, so it asks for the passcode or Face ID first and cannot be used from a
    /// locked device.
    static func mailCategory() -> UNNotificationCategory {
        let delete = UNNotificationAction(
            identifier: NotificationRoute.Action.delete, title: String(localized: "Delete"),
            options: [.authenticationRequired, .destructive])
        let read = UNNotificationAction(
            identifier: NotificationRoute.Action.markRead, title: String(localized: "Mark as Read"), options: [.authenticationRequired])
        let reply = UNTextInputNotificationAction(
            identifier: NotificationRoute.Action.reply, title: String(localized: "Reply"), options: [.authenticationRequired],
            textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Your reply"))
        return UNNotificationCategory(
            identifier: NotificationRoute.category, actions: [reply, read, delete], intentIdentifiers: [], options: [])
    }
}
