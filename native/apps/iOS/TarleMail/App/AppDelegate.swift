import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

/// The few things SwiftUI's `App` cannot receive: the refresh task registration (it must happen before the launch
/// ends), the APNs token, silent pushes and the taps on notifications.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private var container: AppContainer { .shared }

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppActivity.refreshIdentifier, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            nonisolated(unsafe) let refresh = task
            Task { @MainActor in AppContainer.shared.activity.handle(refresh: refresh) }
        }
        if let center = container.notificationCenter as? SystemNotificationCenter {
            center.registerCategories()
            container.installNotificationDelegate()
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await container.pushRegistrar.register(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        // No token (no entitlement, no network): the local notifications from the sync still work.
    }

    /// The system finished or needs the app for transfers of the background session of Drive uploads (plans/02 I8.3). The
    /// app opens its accounts so the queues carry on; the system suspends the app again once the session reported its events.
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void
    ) {
        nonisolated(unsafe) let handler = completionHandler
        guard DriveBackgroundSession.shared.adopt(identifier: identifier, handler: { handler() }) else {
            completionHandler()
            return
        }
        Task { await container.resumeBackgroundUploads() }
    }

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await container.activity.handleSilentPush()
    }
}

/// Taps and buttons of notifications. The callbacks arrive off the main actor, so they copy what they need first.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let handle: @MainActor @Sendable (_ action: String, _ info: [String: String], _ text: String?) async -> Void

    init(handle: @escaping @MainActor @Sendable (_ action: String, _ info: [String: String], _ text: String?) async -> Void) {
        self.handle = handle
    }

    /// A push that arrives while the app is open still shows as a banner.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        var info: [String: String] = [:]
        for (key, value) in response.notification.request.content.userInfo {
            if let key = key as? String, let value = value as? String { info[key] = value }
        }
        let handle = handle
        Task { @MainActor in
            await handle(action, info, text)
            completionHandler()
        }
    }
}
