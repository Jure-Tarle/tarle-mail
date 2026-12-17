import Foundation
import Observation

/// The notification settings of this device (plans/02 I7.3): whether new mail is announced, whether the announcement shows
/// sender and subject, whether the app icon carries the unread count. The preview switch is mirrored into the app group
/// so the Notification Service Extension honours it.
@MainActor
@Observable
final class NotificationPreferences {
    private enum Key {
        static let enabled = "tm.notif.enabled"
        static let badge = "tm.notif.badge"
        static let prompted = "tm.notif.prompted"
    }

    /// New mail produces a notification (a push when the server offers it, otherwise one from the sync).
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.enabled) }
    }
    /// Sender and subject in the notification; off shows "New message".
    var showsPreviews: Bool {
        didSet {
            defaults.set(showsPreviews, forKey: PushAppGroup.previewsKey)
            mirror?.set(showsPreviews, forKey: PushAppGroup.previewsKey)
        }
    }
    /// The icon badge counts the unread mail of all inboxes.
    var showsBadge: Bool {
        didSet { defaults.set(showsBadge, forKey: Key.badge) }
    }
    /// The explanation before the system dialog was shown once (plans/02 I7.3).
    var hasPrompted: Bool {
        didSet { defaults.set(hasPrompted, forKey: Key.prompted) }
    }
    private(set) var authorization: NotificationAuthorization = .notDetermined

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let mirror: UserDefaults?
    @ObservationIgnored private let center: any NotificationCenterClient

    /// `mirror` is the app group's defaults, which the extension reads; nil where there is no group.
    init(defaults: UserDefaults = .standard, mirror: UserDefaults? = nil, center: any NotificationCenterClient) {
        self.defaults = defaults
        self.mirror = mirror
        self.center = center
        isEnabled = defaults.bool(forKey: Key.enabled)
        showsPreviews = defaults.object(forKey: PushAppGroup.previewsKey) as? Bool ?? true
        showsBadge = defaults.object(forKey: Key.badge) as? Bool ?? true
        hasPrompted = defaults.bool(forKey: Key.prompted)
    }

    func refreshAuthorization() async {
        authorization = await center.authorization()
    }

    /// Turns notifications on: asks the system first while it has not been asked. Stays off when the user says no.
    func enable() async {
        await refreshAuthorization()
        if authorization == .notDetermined {
            _ = await center.requestAuthorization()
            await refreshAuthorization()
        }
        isEnabled = authorization == .authorized
    }

    func disable() {
        isEnabled = false
    }

    /// True while mail may produce a local notification.
    var isDeliverable: Bool { isEnabled && authorization == .authorized }
}
