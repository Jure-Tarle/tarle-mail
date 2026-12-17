import Foundation
import TMModel

/// The notification settings of this Mac (plans/01 M7.3): per account and per Tarle Mail mailbox whether new mail
/// notifies, whether the notification shows sender and subject, and whether the Dock icon counts unread mail. They stay
/// in the user defaults of the app; everything is on until the user turns it off.
struct NotificationPreferences {
    static let previewKey = "notifications.preview"
    static let badgeKey = "notifications.badge"
    static let accountPrefix = "notifications.account."
    static let mailboxPrefix = "notifications.mailbox."

    let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Sender and subject in the notification. Off: a generic text only.
    var showsPreview: Bool {
        get { value(forKey: Self.previewKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.previewKey) }
    }

    /// The Dock badge shows the unread messages of the inboxes.
    var showsBadge: Bool {
        get { value(forKey: Self.badgeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.badgeKey) }
    }

    func notifies(account: AccountID) -> Bool {
        value(forKey: Self.accountPrefix + account.rawValue)
    }

    func setNotifies(_ on: Bool, account: AccountID) {
        defaults.set(on, forKey: Self.accountPrefix + account.rawValue)
    }

    /// `mailboxId` is the Tarle Mail mailbox (the owner of the inbox), not a folder.
    func notifies(account: AccountID, mailbox mailboxId: String) -> Bool {
        notifies(account: account) && value(forKey: Self.mailboxPrefix + account.rawValue + "." + mailboxId)
    }

    func setNotifies(_ on: Bool, account: AccountID, mailbox mailboxId: String) {
        defaults.set(on, forKey: Self.mailboxPrefix + account.rawValue + "." + mailboxId)
    }

    private func value(forKey key: String) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
