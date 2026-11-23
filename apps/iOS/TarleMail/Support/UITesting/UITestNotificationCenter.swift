#if DEBUG
import Foundation
import Synchronization

/// The notification center of the UI tests (`-uiTesting`): the system dialog cannot be driven, so the first request
/// is granted, and what would be posted is only kept.
@MainActor
final class UITestNotificationCenter: NotificationCenterClient {
    private var state = NotificationAuthorization.notDetermined
    private(set) var posted: [NotificationContent] = []
    private(set) var badge = 0

    func authorization() async -> NotificationAuthorization { state }

    func requestAuthorization() async -> Bool {
        state = .authorized
        return true
    }

    func post(_ content: NotificationContent, identifier: String) async {
        posted.append(content)
    }

    func setBadge(_ count: Int) async {
        badge = count
    }
}

/// The switch of the Settings sheet in a UI test (`ui-go-offline`): it takes the network away from the fake mail server
/// of the running app, so a test can start online and then look at the offline states.
enum UITestNetwork {
    private static let mail = Mutex<FakeMailData?>(nil)

    static func use(_ data: FakeMailData) {
        mail.withLock { $0 = data }
    }

    static func setDown(_ value: Bool) {
        mail.withLock { $0 }?.setOffline(value)
    }
}
#endif
