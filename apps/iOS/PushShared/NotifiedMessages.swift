import Foundation

/// The messages that already produced a notification, so a push and a local notification from the sync never announce
/// the same mail twice (plans/01 M7.3). The Notification Service Extension writes to it as well, through the app group.
struct NotifiedMessages {
    static let capacity = 500
    private static let key = "tm.notif.notified"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func contains(_ messageID: String, account: String) -> Bool {
        stored.contains(Self.entry(messageID, account))
    }

    /// Remembers the message; the oldest entries fall out beyond ``capacity``.
    func insert(_ messageID: String, account: String) {
        var entries = stored
        let entry = Self.entry(messageID, account)
        guard !entries.contains(entry) else { return }
        entries.append(entry)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        defaults.set(entries, forKey: Self.key)
    }

    private var stored: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    private static func entry(_ messageID: String, _ account: String) -> String { "\(account)|\(messageID)" }
}
