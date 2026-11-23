import Foundation
import TMModel

/// Remembers which messages already caused a notification, so the sync and a later push path cannot notify twice for
/// the same mail (plans/01 M7.3, deduplication by `messageId`). Both paths call ``claim(account:messageID:)``; the
/// first one gets true and posts, the other gets false and stays silent. The newest entries are kept across launches.
final class NotificationLedger: @unchecked Sendable {
    static let defaultsKey = "notifications.ledger"

    private let defaults: UserDefaults
    private let limit: Int
    private let lock = NSLock()
    private var entries: [String]
    private var known: Set<String>

    init(defaults: UserDefaults = .standard, limit: Int = 2_000) {
        self.defaults = defaults
        self.limit = limit
        entries = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        known = Set(entries)
    }

    /// True when the message was not seen before; it is marked as seen.
    func claim(account: AccountID, messageID: String) -> Bool {
        let key = "\(account.rawValue)/\(messageID)"
        lock.lock()
        defer { lock.unlock() }
        guard known.insert(key).inserted else { return false }
        entries.append(key)
        if entries.count > limit {
            let dropped = entries.prefix(entries.count - limit)
            known.subtract(dropped)
            entries.removeFirst(dropped.count)
        }
        defaults.set(entries, forKey: Self.defaultsKey)
        return true
    }

    func contains(account: AccountID, messageID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return known.contains("\(account.rawValue)/\(messageID)")
    }

    /// Forgets the messages of an account that was signed out.
    func remove(account: AccountID) {
        lock.lock()
        defer { lock.unlock() }
        let prefix = "\(account.rawValue)/"
        entries.removeAll { $0.hasPrefix(prefix) }
        known = Set(entries)
        defaults.set(entries, forKey: Self.defaultsKey)
    }
}
