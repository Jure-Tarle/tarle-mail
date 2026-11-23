import Foundation
import TMFeatures
import TMModel
import TMStore

/// The decisions of the local notifications, as functions without a session (plans/02 I7.3).
enum NewMailRules {
    /// More than this many new mails in one pass become one summary notification.
    static let individualLimit = 5

    /// The mails that deserve a notification: unread, received after `watermark`, not a draft, not yet announced, not
    /// from the user themselves. Oldest first, so the newest ends on top of the notification list.
    static func select(
        from emails: [EmailSummary], after watermark: Date, own: Set<String>, isAnnounced: (String) -> Bool
    ) -> [EmailSummary] {
        emails
            .filter { email in
                !email.keywords.contains(.seen) && !email.keywords.contains(.draft) && email.receivedAt > watermark
                    && !isAnnounced(email.id)
                    && !email.from.contains { own.contains($0.email.lowercased()) }
            }
            .sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
    }

    /// Sender and subject, or "New message" alone when previews are off.
    static func content(for email: EmailSummary, account: AccountID, mailbox: String, showsPreview: Bool) -> NotificationContent {
        let route = NotificationRoute.userInfo(account: account.rawValue, mailbox: mailbox, email: email.id)
        guard showsPreview else {
            return NotificationContent(
                title: String(localized: "Tarle Mail"), body: String(localized: "New message"), threadIdentifier: mailbox,
                userInfo: route, messageID: email.id)
        }
        let sender = email.from.first.map { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.email } ?? String(localized: "New message")
        let subject = email.subject.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "(No subject)")
        return NotificationContent(
            title: sender, body: subject, threadIdentifier: mailbox, userInfo: route, messageID: email.id)
    }

    static func summary(count: Int, account: AccountID, mailbox: String) -> NotificationContent {
        NotificationContent(
            title: String(localized: "Tarle Mail"), body: String(localized: "\(count) more new messages"), threadIdentifier: mailbox,
            userInfo: NotificationRoute.userInfo(account: account.rawValue, mailbox: mailbox, email: nil), messageID: nil)
    }

    /// The icon badge: the unread mail of every inbox of the account (the personal and the shared ones).
    static func unreadInInboxes(_ mailboxes: [Mailbox]) -> Int {
        mailboxes.filter { $0.role == .inbox }.reduce(0) { $0 + max($1.unreadEmails, 0) }
    }
}

/// Posts a local notification for mail that arrived while the app could not tell the user itself: found by a sync in
/// the background (the refresh task, a silent push) or by the first sync after a long pause. It is the fallback for the
/// push that needs the server and a developer account (plans/01 M7.3). Mail that arrives while the app is open is
/// marked as announced without a banner, and a push the extension already showed is skipped through
/// ``NotifiedMessages``.
@MainActor
final class NewMailNotifier {
    private let environment: AppEnvironment
    private let preferences: NotificationPreferences
    private let center: any NotificationCenterClient
    private let notified: NotifiedMessages
    private let defaults: UserDefaults
    private let isForeground: @MainActor () -> Bool
    private let now: @Sendable () -> Date
    /// Passes run one after the other: a sync trigger and the background task can ask at the same time.
    private var tail: Task<Void, Never>?

    init(
        environment: AppEnvironment, preferences: NotificationPreferences, center: any NotificationCenterClient,
        notified: NotifiedMessages, defaults: UserDefaults, isForeground: @escaping @MainActor () -> Bool,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.environment = environment
        self.preferences = preferences
        self.center = center
        self.notified = notified
        self.defaults = defaults
        self.isForeground = isForeground
        self.now = now
    }

    /// Looks at the inboxes of `session` after a sync and announces what is new.
    func sessionSynced(_ session: AccountSession) async {
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await self?.announceNewMail(in: session)
        }
        tail = task
        await task.value
    }

    private func announceNewMail(in session: AccountSession) async {
        let store = session.services.store
        guard let mailboxes = try? await store.mailboxes() else { return }
        let inboxes = mailboxes.filter { $0.role == .inbox }
        let key = "tm.notif.watermark.\(session.id.rawValue)"
        guard let watermark = defaults.object(forKey: key) as? Date else {
            // The first pass of this account only draws the line: mail that is already there is not news.
            defaults.set(now(), forKey: key)
            return
        }
        var own = Set(((try? await store.identities()) ?? []).map { $0.email.lowercased() })
        own.insert(session.account.email.lowercased())
        var fresh: [(email: EmailSummary, mailbox: String)] = []
        var newest = watermark
        for inbox in inboxes {
            let emails = (try? await store.emails(inMailbox: inbox.id, limit: 50)) ?? []
            if let latest = emails.map(\.receivedAt).max() { newest = max(newest, latest) }
            let selected = NewMailRules.select(from: emails, after: watermark, own: own) {
                notified.contains($0, account: session.id.rawValue)
            }
            fresh += selected.map { ($0, inbox.id) }
        }
        defaults.set(newest, forKey: key)
        for item in fresh { notified.insert(item.email.id, account: session.id.rawValue) }
        await preferences.refreshAuthorization()
        guard preferences.isDeliverable, !isForeground() else { return }
        let ordered = fresh.sorted { ($0.email.receivedAt, $0.email.id) < ($1.email.receivedAt, $1.email.id) }
        for item in ordered.prefix(NewMailRules.individualLimit) {
            let content = NewMailRules.content(
                for: item.email, account: session.id, mailbox: item.mailbox, showsPreview: preferences.showsPreviews)
            await center.post(content, identifier: "tm.mail.\(session.id.rawValue).\(item.email.id)")
        }
        if ordered.count > NewMailRules.individualLimit, let mailbox = ordered.last?.mailbox {
            let summary = NewMailRules.summary(count: ordered.count - NewMailRules.individualLimit, account: session.id, mailbox: mailbox)
            await center.post(summary, identifier: "tm.mail.\(session.id.rawValue).summary")
        }
    }

    /// Sets the icon badge to the unread mail of all inboxes of all accounts; 0 while the badge is off.
    func updateBadge() async {
        var total = 0
        if preferences.showsBadge, preferences.authorization == .authorized {
            for session in environment.sessions {
                guard let mailboxes = try? await session.services.store.mailboxes() else { continue }
                total += NewMailRules.unreadInInboxes(mailboxes)
            }
        }
        await center.setBadge(total)
    }
}
