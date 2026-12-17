import Foundation
import TMFeatures
import TMModel
import TMStore

/// The system side of the notifications, so the notifier can be tested without the notification center.
@MainActor
protocol MailNotificationCenter: AnyObject {
    /// Asks the user once; true when notifications may be shown.
    func requestAuthorization() async -> Bool
    /// True when the user allows notifications for the app.
    func isAuthorized() async -> Bool
    func post(_ content: MailNotificationContent) async
    /// The number on the Dock icon; 0 removes it.
    func setBadge(_ count: Int)
}

/// Unread messages in the inboxes of all accounts: the number of the Dock badge (plans/01 M7.3).
enum BadgeCount {
    static func total(of mailboxes: [[Mailbox]]) -> Int {
        mailboxes.reduce(0) { sum, list in
            sum + list.filter { $0.role == .inbox }.reduce(0) { $0 + max($1.unreadEmails, 0) }
        }
    }
}

/// The Tarle Mail mailboxes of an account that have an inbox, for the per-mailbox settings.
struct NotifiableMailbox: Identifiable, Equatable {
    /// The Tarle Mail mailbox id (owner of the inbox).
    var id: String
    var name: String

    static func list(in mailboxes: [Mailbox]) -> [NotifiableMailbox] {
        mailboxes.filter { $0.role == .inbox }.map { inbox in
            let owner = MailboxRef.owner(of: inbox.id)
            let name = mailboxes.first { $0.id == owner }?.name ?? owner
            return NotifiableMailbox(id: owner, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Local notifications for new inbox mail, from the sync (plans/01 M7.3). Used while no push reaches the app; a push
/// path claims messages in the same ``NotificationLedger``, so a message notifies once however it is reported.
///
/// A message counts as new when it is unread, in an inbox, newer than the moment the account was first watched and not
/// yet in the ledger. Messages of a switched-off account or mailbox are claimed silently, so turning it on later does
/// not bring back old mail.
@MainActor
final class MailNotifier {
    /// More new messages than this in one check become one summary notification.
    static let individualLimit = 5
    static let sinceKeyPrefix = "notifications.since."
    /// Messages read from the top of each inbox per check.
    private static let window = 50

    private let center: any MailNotificationCenter
    private let preferences: NotificationPreferences
    private let ledger: NotificationLedger
    private let defaults: UserDefaults
    private let now: () -> Date
    private var tasks: [AccountID: Task<Void, Never>] = [:]
    private var sessions: [AccountID: AccountSession] = [:]
    private var badgeTasks: [AccountID: Task<Void, Never>] = [:]

    init(
        center: any MailNotificationCenter, preferences: NotificationPreferences = NotificationPreferences(),
        ledger: NotificationLedger = NotificationLedger(), defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() }
    ) {
        self.center = center
        self.preferences = preferences
        self.ledger = ledger
        self.defaults = defaults
        self.now = now
    }

    // MARK: Following the accounts

    /// Watches exactly `current`: new accounts start, signed-out ones stop and lose their ledger entries.
    func reconcile(_ current: [AccountSession]) {
        let ids = Set(current.map(\.id))
        for id in tasks.keys where !ids.contains(id) {
            tasks[id]?.cancel()
            tasks[id] = nil
            badgeTasks[id]?.cancel()
            badgeTasks[id] = nil
            sessions[id] = nil
            ledger.remove(account: id)
            defaults.removeObject(forKey: Self.sinceKeyPrefix + id.rawValue)
        }
        for session in current where tasks[session.id] == nil {
            sessions[session.id] = session
            watch(session)
        }
        Task { await updateBadge() }
    }

    private func watch(_ session: AccountSession) {
        let key = Self.sinceKeyPrefix + session.id.rawValue
        if defaults.object(forKey: key) == nil { defaults.set(now().timeIntervalSince1970, forKey: key) }
        let emails = session.changes(of: [.emails()])
        let mailboxes = session.changes(of: [.mailboxes])
        tasks[session.id] = Task { [weak self] in
            await self?.check(session)
            for await _ in emails { await self?.check(session) }
        }
        badgeTasks[session.id] = Task { [weak self] in
            for await _ in mailboxes { await self?.updateBadge() }
        }
    }

    // MARK: Checking

    /// Notifies about the new inbox mail of `session`. Returns how many messages were claimed for a notification.
    @discardableResult
    func check(_ session: AccountSession) async -> Int {
        let store = session.services.store
        guard let mailboxes = try? await store.mailboxes() else { return 0 }
        let since = (defaults.object(forKey: Self.sinceKeyPrefix + session.id.rawValue) as? Double)
            .map(Date.init(timeIntervalSince1970:)) ?? now()
        let accountOn = preferences.notifies(account: session.id)
        var posted = 0
        for inbox in mailboxes where inbox.role == .inbox {
            let owner = MailboxRef.owner(of: inbox.id)
            let fresh = ((try? await store.emails(inMailbox: inbox.id, limit: Self.window)) ?? [])
                .filter { $0.isUnread && $0.receivedAt > since }
                .sorted { $0.receivedAt < $1.receivedAt }
            let claimed = fresh.filter { ledger.claim(account: session.id, messageID: $0.id) }
            guard accountOn, preferences.notifies(account: session.id, mailbox: owner), !claimed.isEmpty else { continue }
            if claimed.count > Self.individualLimit {
                await center.post(.summary(count: claimed.count, account: session.account, mailboxId: owner))
            } else {
                for email in claimed {
                    await center.post(.make(
                        for: email, account: session.account, mailboxId: owner, showsPreview: preferences.showsPreview))
                }
            }
            posted += claimed.count
        }
        return posted
    }

    /// Sets the Dock badge to the unread messages in the inboxes, or removes it when the setting is off.
    func updateBadge() async {
        guard preferences.showsBadge else {
            center.setBadge(0)
            return
        }
        var lists: [[Mailbox]] = []
        for session in sessions.values {
            lists.append((try? await session.services.store.mailboxes()) ?? [])
        }
        center.setBadge(BadgeCount.total(of: lists))
    }

    func stop() {
        tasks.values.forEach { $0.cancel() }
        badgeTasks.values.forEach { $0.cancel() }
        tasks = [:]
        badgeTasks = [:]
        sessions = [:]
    }
}
