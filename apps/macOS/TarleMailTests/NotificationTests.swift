import Foundation
import Testing
import TMFeatures
import TMModel
import TMStore
@testable import TarleMail

@MainActor
private final class FakeCenter: MailNotificationCenter {
    private(set) var posted: [MailNotificationContent] = []
    private(set) var badge: Int?

    func requestAuthorization() async -> Bool { true }
    func isAuthorized() async -> Bool { true }
    func post(_ content: MailNotificationContent) async { posted.append(content) }
    func setBadge(_ count: Int) { badge = count }
}

private func freshDefaults() throws -> UserDefaults {
    let suite = "NotificationTests-\(UUID().uuidString)"
    return try #require(UserDefaults(suiteName: suite))
}

private func email(
    _ id: String, from: EmailAddress = EmailAddress(name: "Grace Hopper", email: "grace@example.test"), subject: String? = "Lunch?",
    preview: String = "Are you free at noon?", unread: Bool = true, box: String = "mb1~inbox", at date: Date = Date().addingTimeInterval(60)
) -> EmailSummary {
    EmailSummary(
        id: id, threadId: "t-\(id)", mailboxIds: [box], keywords: unread ? [] : [.seen], from: [from], subject: subject, receivedAt: date,
        preview: preview)
}

private let account = Account(
    id: AccountID(rawValue: "u-ada"), serverURL: URL(string: "https://mail.example.test")!, email: "ada@example.test", displayName: "Ada",
    keyKind: .device, scopes: ["jmap"])

/// Local notifications for new inbox mail (plans/01 M7.3).
@MainActor
@Suite("Notifications")
struct NotificationTests {
    // MARK: Content

    @Test func aNotificationShowsSenderSubjectAndPreview() {
        let content = MailNotificationContent.make(for: email("m9"), account: account, mailboxId: "mb1", showsPreview: true)
        #expect(content.title == "Grace Hopper")
        #expect(content.subtitle == "Lunch?")
        #expect(content.body == "Are you free at noon?")
        #expect(content.categoryIdentifier == MailNotificationContent.categoryIdentifier)
        #expect(content.userInfo[MailNotificationContent.Key.account] == "u-ada")
        #expect(content.userInfo[MailNotificationContent.Key.email] == "m9")
        #expect(content.threadIdentifier == "u-ada/mb1")
    }

    @Test func withoutThePreviewTheTextIsGeneric() {
        let content = MailNotificationContent.make(for: email("m9"), account: account, mailboxId: "mb1", showsPreview: false)
        let text = [content.title, content.subtitle, content.body].joined(separator: "|")
        #expect(!text.contains("Grace"))
        #expect(!text.contains("grace@example.test"))
        #expect(!text.contains("Lunch"))
        #expect(!text.contains("noon"))
        #expect(content.title == String(localized: "New message"))
        // The action still needs to know the message.
        #expect(content.userInfo[MailNotificationContent.Key.email] == "m9")
    }

    @Test func aSenderWithoutNameShowsTheAddressAndAMissingSubjectSaysSo() {
        let content = MailNotificationContent.make(
            for: email("m9", from: EmailAddress(email: "noreply@example.test"), subject: "  "), account: account, mailboxId: "mb1",
            showsPreview: true)
        #expect(content.title == "noreply@example.test")
        #expect(content.subtitle == String(localized: "(No subject)"))
    }

    @Test func aLongPreviewIsCut() {
        let content = MailNotificationContent.make(
            for: email("m9", preview: String(repeating: "x", count: 1_000)), account: account, mailboxId: "mb1", showsPreview: true)
        #expect(content.body.count == MailNotificationContent.previewLimit)
    }

    @Test func theIdentifierIsStablePerMessage() {
        let first = MailNotificationContent.make(for: email("m9"), account: account, mailboxId: "mb1", showsPreview: true)
        let second = MailNotificationContent.make(for: email("m9"), account: account, mailboxId: "mb1", showsPreview: false)
        #expect(first.identifier == second.identifier)
    }

    // MARK: Deduplication

    @Test func theLedgerClaimsAMessageOnce() throws {
        let ledger = NotificationLedger(defaults: try freshDefaults())
        let id = AccountID(rawValue: "u-ada")
        #expect(ledger.claim(account: id, messageID: "m1"))
        #expect(!ledger.claim(account: id, messageID: "m1"))
        #expect(ledger.claim(account: AccountID(rawValue: "u-other"), messageID: "m1"))
        #expect(ledger.claim(account: id, messageID: "m2"))
    }

    @Test func theLedgerSurvivesARestartAndKeepsTheNewestEntries() throws {
        let defaults = try freshDefaults()
        let id = AccountID(rawValue: "u-ada")
        let first = NotificationLedger(defaults: defaults, limit: 3)
        for number in 1...5 { #expect(first.claim(account: id, messageID: "m\(number)")) }
        let second = NotificationLedger(defaults: defaults, limit: 3)
        #expect(!second.claim(account: id, messageID: "m5"))
        #expect(!second.claim(account: id, messageID: "m3"))
        #expect(second.claim(account: id, messageID: "m1"))
    }

    @Test func aSignedOutAccountLeavesNoTrace() throws {
        let ledger = NotificationLedger(defaults: try freshDefaults())
        let id = AccountID(rawValue: "u-ada")
        _ = ledger.claim(account: id, messageID: "m1")
        _ = ledger.claim(account: AccountID(rawValue: "u-other"), messageID: "m1")
        ledger.remove(account: id)
        #expect(!ledger.contains(account: id, messageID: "m1"))
        #expect(ledger.contains(account: AccountID(rawValue: "u-other"), messageID: "m1"))
    }

    // MARK: The notifier

    /// A notifier on a signed-in fake account whose watermark is the start of the test.
    private func setUp(
        preferences: NotificationPreferences? = nil
    ) async throws -> (notifier: MailNotifier, center: FakeCenter, session: AccountSession, preferences: NotificationPreferences, ledger: NotificationLedger) {
        let (_, session) = try await signedInApp()
        let defaults = try freshDefaults()
        defaults.set(Date().timeIntervalSince1970, forKey: MailNotifier.sinceKeyPrefix + session.id.rawValue)
        let center = FakeCenter()
        let preferences = preferences ?? NotificationPreferences(defaults)
        let ledger = NotificationLedger(defaults: defaults)
        let notifier = MailNotifier(center: center, preferences: preferences, ledger: ledger, defaults: defaults)
        return (notifier, center, session, preferences, ledger)
    }

    @Test func newUnreadInboxMailNotifiesOnce() async throws {
        let (notifier, center, session, _, _) = try await setUp()
        try await session.services.store.upsertEmails([email("new1")])
        #expect(await notifier.check(session) == 1)
        #expect(center.posted.map(\.title) == ["Grace Hopper"])
        #expect(await notifier.check(session) == 0)
        #expect(center.posted.count == 1)
    }

    @Test func mailThatIsOldReadOrNotInTheInboxStaysSilent() async throws {
        let (notifier, center, session, _, _) = try await setUp()
        try await session.services.store.upsertEmails([
            email("old", at: Date().addingTimeInterval(-3_600)),
            email("read", unread: false),
            email("archived", box: "mb1~archive"),
            email("sent", box: "mb1~sent"),
        ])
        #expect(await notifier.check(session) == 0)
        #expect(center.posted.isEmpty)
    }

    @Test func aMessageThePushPathAlreadyClaimedDoesNotNotifyAgain() async throws {
        let (notifier, center, session, _, ledger) = try await setUp()
        #expect(ledger.claim(account: session.id, messageID: "new1"))
        try await session.services.store.upsertEmails([email("new1"), email("new2")])
        #expect(await notifier.check(session) == 1)
        #expect(center.posted.map { $0.userInfo[MailNotificationContent.Key.email] } == ["new2"])
    }

    @Test func aSwitchedOffAccountStaysSilentAndDoesNotCatchUpLater() async throws {
        let (notifier, center, session, preferences, _) = try await setUp()
        preferences.setNotifies(false, account: session.id)
        try await session.services.store.upsertEmails([email("new1")])
        #expect(await notifier.check(session) == 0)
        preferences.setNotifies(true, account: session.id)
        #expect(await notifier.check(session) == 0)
        #expect(center.posted.isEmpty)
        try await session.services.store.upsertEmails([email("new2")])
        #expect(await notifier.check(session) == 1)
    }

    @Test func aSwitchedOffMailboxStaysSilentWhileTheOthersNotify() async throws {
        let (notifier, center, session, preferences, _) = try await setUp()
        preferences.setNotifies(false, account: session.id, mailbox: "mb2")
        #expect(preferences.notifies(account: session.id, mailbox: "mb1"))
        try await session.services.store.upsertEmails([email("personal"), email("shared", box: "mb2~inbox")])
        #expect(await notifier.check(session) == 1)
        #expect(center.posted.map { $0.userInfo[MailNotificationContent.Key.email] } == ["personal"])
    }

    @Test func thePreviewSettingDecidesWhatTheNotificationSays() async throws {
        let (notifier, center, session, preferences, _) = try await setUp()
        preferences.showsPreview = false
        try await session.services.store.upsertEmails([email("new1")])
        _ = await notifier.check(session)
        #expect(center.posted.first?.title == String(localized: "New message"))
        #expect(center.posted.first?.subtitle == "")
    }

    @Test func manyNewMessagesBecomeOneSummary() async throws {
        let (notifier, center, session, _, _) = try await setUp()
        let count = MailNotifier.individualLimit + 3
        try await session.services.store.upsertEmails((1...count).map { email("bulk\($0)") })
        #expect(await notifier.check(session) == count)
        #expect(center.posted.count == 1)
        #expect(center.posted.first?.categoryIdentifier == MailNotificationContent.summaryCategoryIdentifier)
        // All of them are claimed: a later push for one of them stays silent.
        #expect(await notifier.check(session) == 0)
    }

    @Test func reconcileStartsWatchingAndMarksTheMomentOfTheFirstSight() async throws {
        let (_, session) = try await signedInApp()
        let defaults = try freshDefaults()
        let center = FakeCenter()
        let notifier = MailNotifier(center: center, preferences: NotificationPreferences(defaults), ledger: NotificationLedger(defaults: defaults), defaults: defaults)
        notifier.reconcile([session])
        #expect(defaults.object(forKey: MailNotifier.sinceKeyPrefix + session.id.rawValue) != nil)
        try await session.services.store.upsertEmails([email("live1")])
        #expect(await eventually { center.posted.count == 1 })
        notifier.reconcile([])
        #expect(defaults.object(forKey: MailNotifier.sinceKeyPrefix + session.id.rawValue) == nil)
        notifier.stop()
    }

    // MARK: Dock badge

    @Test func theBadgeCountsTheUnreadMessagesOfTheInboxesOnly() {
        func box(_ id: String, _ role: SystemRole?, unread: Int) -> Mailbox {
            Mailbox(
                id: id, name: id, role: role, sortOrder: 0, totalEmails: 10, unreadEmails: unread,
                myRights: MailboxRights(
                    mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
                    mayCreateChild: true, mayRename: true, mayDelete: true, maySubmit: true))
        }
        let personal = [box("mb1", nil, unread: 9), box("mb1~inbox", .inbox, unread: 2), box("mb1~junk", .junk, unread: 5)]
        let shared = [box("mb2~inbox", .inbox, unread: 3), box("mb2~drafts", .drafts, unread: 1)]
        #expect(BadgeCount.total(of: [personal, shared]) == 5)
        #expect(BadgeCount.total(of: []) == 0)
    }

    @Test func theBadgeFollowsTheSettingAndTheUnreadCount() async throws {
        let (notifier, center, session, preferences, _) = try await setUp()
        notifier.reconcile([session])
        await notifier.updateBadge()
        let expected = BadgeCount.total(of: [try await session.services.store.mailboxes()])
        // The fake account has unread messages in its inboxes.
        #expect(expected > 0)
        #expect(center.badge == expected)
        preferences.showsBadge = false
        await notifier.updateBadge()
        #expect(center.badge == 0)
        notifier.stop()
    }

    // MARK: Settings

    @Test func everythingIsOnUntilTheUserTurnsItOff() throws {
        let preferences = NotificationPreferences(try freshDefaults())
        let id = AccountID(rawValue: "u-ada")
        #expect(preferences.showsPreview)
        #expect(preferences.showsBadge)
        #expect(preferences.notifies(account: id))
        #expect(preferences.notifies(account: id, mailbox: "mb1"))
        preferences.setNotifies(false, account: id)
        #expect(!preferences.notifies(account: id, mailbox: "mb1"))
        #expect(preferences.notifies(account: AccountID(rawValue: "u-other")))
    }

    @Test func theSettingsListsTheMailboxesWithAnInbox() {
        let rights = MailboxRights(
            mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
            mayCreateChild: true, mayRename: true, mayDelete: true, maySubmit: true)
        func box(_ id: String, _ name: String, _ role: SystemRole? = nil) -> Mailbox {
            Mailbox(id: id, name: name, role: role, sortOrder: 0, totalEmails: 0, unreadEmails: 0, myRights: rights)
        }
        let list = NotifiableMailbox.list(in: [
            box("mb2", "support@example.test"), box("mb2~inbox", "Inbox", .inbox), box("mb1", "personal"),
            box("mb1~inbox", "Inbox", .inbox), box("mb1~sent", "Sent", .sent),
        ])
        #expect(list == [NotifiableMailbox(id: "mb1", name: "personal"), NotifiableMailbox(id: "mb2", name: "support@example.test")])
    }
}
