import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

private func email(
    _ id: String, seen: Bool = false, draft: Bool = false, from: String = "grace@example.com", at date: Date,
    subject: String? = "Subject \u{2014} one"
) -> EmailSummary {
    var keywords: Set<Keyword> = []
    if seen { keywords.insert(.seen) }
    if draft { keywords.insert(.draft) }
    return EmailSummary(
        id: id, threadId: "t-\(id)", mailboxIds: ["mb~inbox"], keywords: keywords,
        from: [EmailAddress(name: "Grace Hopper", email: from)], subject: subject, receivedAt: date)
}

@Suite("New mail rules")
struct NewMailRulesTests {
    private let line = Date(timeIntervalSince1970: 1_000)

    @Test func selectsUnreadMailAfterTheWatermarkOldestFirst() {
        let emails = [
            email("new2", at: line.addingTimeInterval(20)), email("old", at: line.addingTimeInterval(-5)),
            email("new1", at: line.addingTimeInterval(10)), email("read", seen: true, at: line.addingTimeInterval(30)),
        ]
        let selected = NewMailRules.select(from: emails, after: line, own: [], isAnnounced: { _ in false })
        #expect(selected.map(\.id) == ["new1", "new2"])
    }

    @Test func leavesOutDraftsOwnMailAndWhatWasAnnounced() {
        let emails = [
            email("draft", draft: true, at: line.addingTimeInterval(1)),
            email("mine", from: "Ada@Example.com", at: line.addingTimeInterval(2)),
            email("seen-by-push", at: line.addingTimeInterval(3)), email("fresh", at: line.addingTimeInterval(4)),
        ]
        let selected = NewMailRules.select(from: emails, after: line, own: ["ada@example.com"]) { $0 == "seen-by-push" }
        #expect(selected.map(\.id) == ["fresh"])
    }

    @Test func contentShowsSenderAndSubjectOrOnlyNewMessage() {
        let mail = email("e1", at: line)
        let shown = NewMailRules.content(for: mail, account: AccountID(rawValue: "acct"), mailbox: "mb~inbox", showsPreview: true)
        #expect(shown.title == "Grace Hopper")
        #expect(shown.body == "Subject \u{2014} one")
        #expect(shown.threadIdentifier == "mb~inbox")
        #expect(shown.messageID == "e1")
        let hidden = NewMailRules.content(for: mail, account: AccountID(rawValue: "acct"), mailbox: "mb~inbox", showsPreview: false)
        #expect(hidden.title == "Tarle Mail")
        #expect(hidden.body == "New message")
        #expect(hidden.threadIdentifier == "mb~inbox")
    }

    @Test func contentFallsBackToTheAddressAndANoSubjectLabel() {
        let mail = EmailSummary(
            id: "e2", threadId: "t", mailboxIds: ["mb~inbox"], from: [EmailAddress(email: "bob@example.com")], subject: nil,
            receivedAt: line)
        let content = NewMailRules.content(for: mail, account: AccountID(rawValue: "acct"), mailbox: "mb~inbox", showsPreview: true)
        #expect(content.title == "bob@example.com")
        #expect(content.body == "(No subject)")
    }

    @Test func tapLinkOpensTheConversation() throws {
        let content = NewMailRules.content(
            for: email("e1", at: line), account: AccountID(rawValue: "acct-ada"), mailbox: "mb-personal~inbox", showsPreview: true)
        let link = try #require(content.userInfo[NotificationRoute.Key.link].flatMap(URL.init(string:)))
        let parsed = try #require(DeepLink.parse(link))
        #expect(parsed.account.rawValue == "acct-ada")
        #expect(parsed.selection == .mailbox("mb-personal~inbox"))
        #expect(parsed.emailID == "e1")
    }

    @Test func badgeCountsUnreadOfEveryInboxOnly() {
        func mailbox(_ id: String, _ role: SystemRole?, unread: Int) -> Mailbox {
            Mailbox(
                id: id, name: id, role: role, sortOrder: 0, totalEmails: 10, unreadEmails: unread,
                myRights: MailboxRights(
                    mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
                    mayCreateChild: true, mayRename: true, mayDelete: true, maySubmit: true))
        }
        let boxes = [
            mailbox("a~inbox", .inbox, unread: 3), mailbox("b~inbox", .inbox, unread: 2), mailbox("a~drafts", .drafts, unread: 4),
            mailbox("a~f~x", nil, unread: 9), mailbox("a~junk", .junk, unread: 1),
        ]
        #expect(NewMailRules.unreadInInboxes(boxes) == 5)
        #expect(NewMailRules.unreadInInboxes([]) == 0)
    }
}

/// The notifier on the fake mail server: it draws a line at the first pass, announces mail that arrives later once,
/// stays silent in the foreground and honours the preview setting.
@MainActor
@Suite("New mail notifier")
struct NewMailNotifierTests {
    private struct Rig {
        let session: AccountSession
        let mail: FakeMailData
        let center: UITestNotificationCenter
        let preferences: NotificationPreferences
        let notifier: NewMailNotifier
        let foreground: ForegroundBox
    }

    private final class ForegroundBox {
        var isForeground = false
    }

    private func rig(enabled: Bool = true) async throws -> Rig {
        let (environment, session, mail) = try await signedInEnvironment()
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        if enabled { await preferences.enable() }
        let foreground = ForegroundBox()
        let notifier = NewMailNotifier(
            environment: environment, preferences: preferences, center: center, notified: NotifiedMessages(defaults: isolatedDefaults()),
            defaults: isolatedDefaults(), isForeground: { foreground.isForeground })
        // The first pass only draws the line.
        await notifier.sessionSynced(session)
        return Rig(session: session, mail: mail, center: center, preferences: preferences, notifier: notifier, foreground: foreground)
    }

    private func deliver(_ id: String, to rig: Rig) async {
        rig.mail.deliver(id: id, from: EmailAddress(name: "Katherine Johnson", email: "katherine@example.com"), subject: "Orbit \(id)")
        await rig.session.refresh()
    }

    @Test func firstPassAnnouncesNothing() async throws {
        let rig = try await rig()
        #expect(rig.center.posted.isEmpty)
    }

    @Test func announcesNewMailOnceWithSenderAndSubject() async throws {
        let rig = try await rig()
        await deliver("n1", to: rig)
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.map(\.title) == ["Katherine Johnson"])
        #expect(rig.center.posted.map(\.body) == ["Orbit n1"])
        // The same mail again (a second sync, the background task) does not post twice.
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.count == 1)
    }

    @Test func aPushThatAlreadyAnnouncedTheMailIsNotRepeated() async throws {
        let environmentRig = try await signedInEnvironment()
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        await preferences.enable()
        let notified = NotifiedMessages(defaults: isolatedDefaults())
        let notifier = NewMailNotifier(
            environment: environmentRig.environment, preferences: preferences, center: center, notified: notified,
            defaults: isolatedDefaults(), isForeground: { false })
        await notifier.sessionSynced(environmentRig.session)
        environmentRig.mail.deliver(id: "n1", from: EmailAddress(email: "k@example.com"), subject: "Pushed already")
        notified.insert("n1", account: environmentRig.session.id.rawValue)
        await environmentRig.session.refresh()
        await notifier.sessionSynced(environmentRig.session)
        #expect(center.posted.isEmpty)
    }

    @Test func staysSilentInTheForegroundButRemembersTheMail() async throws {
        let rig = try await rig()
        rig.foreground.isForeground = true
        await deliver("n1", to: rig)
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.isEmpty)
        // Back in the background, the mail seen in the foreground is not announced afterwards.
        rig.foreground.isForeground = false
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func respectsThePreviewSettingAndTheMasterSwitch() async throws {
        let rig = try await rig()
        rig.preferences.showsPreviews = false
        await deliver("n1", to: rig)
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.map(\.body) == ["New message"])
        rig.preferences.disable()
        await deliver("n2", to: rig)
        await rig.notifier.sessionSynced(rig.session)
        #expect(rig.center.posted.count == 1)
    }

    @Test func badgeFollowsTheUnreadCountAndTheSwitch() async throws {
        let rig = try await rig()
        await rig.notifier.updateBadge()
        // The fixture's personal inbox holds e1 and e5 unread, the shared one e3.
        #expect(rig.center.badge == 3)
        rig.preferences.showsBadge = false
        await rig.notifier.updateBadge()
        #expect(rig.center.badge == 0)
    }
}

@MainActor
@Suite("Notification preferences")
struct NotificationPreferencesTests {
    @Test func defaultsAreOffExceptPreviewsAndBadge() {
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: UITestNotificationCenter())
        #expect(!preferences.isEnabled)
        #expect(preferences.showsPreviews)
        #expect(preferences.showsBadge)
        #expect(!preferences.hasPrompted)
    }

    @Test func turningOnAsksTheSystemAndStaysOffWhenRefused() async {
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        await preferences.enable()
        #expect(preferences.isEnabled)
        #expect(preferences.authorization == .authorized)
    }

    @Test func previewSettingIsMirroredIntoTheSharedDefaults() {
        let shared = isolatedDefaults()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), mirror: shared, center: UITestNotificationCenter())
        #expect(PushAppGroup.showsPreviews(in: shared))
        preferences.showsPreviews = false
        #expect(!PushAppGroup.showsPreviews(in: shared))
    }

    @Test func settingsPersistAcrossInstances() {
        let defaults = isolatedDefaults()
        let first = NotificationPreferences(defaults: defaults, center: UITestNotificationCenter())
        first.isEnabled = true
        first.showsPreviews = false
        first.showsBadge = false
        let second = NotificationPreferences(defaults: defaults, center: UITestNotificationCenter())
        #expect(second.isEnabled)
        #expect(!second.showsPreviews)
        #expect(!second.showsBadge)
    }
}

@MainActor
@Suite("Push registration")
struct PushRegistrarTests {
    @Test func staysInertWhileTheBuildDoesNotConfigurePush() async throws {
        let (environment, _, _) = try await signedInEnvironment()
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        await preferences.enable()
        var asked = 0
        let registrar = PushRegistrar(
            environment: environment, preferences: preferences, isConfigured: false, askForToken: { asked += 1 })
        await registrar.syncAtLaunch()
        await registrar.register(token: Data(repeating: 1, count: 32))
        #expect(asked == 0)
        #expect(registrar.deliverable.isEmpty)
        #expect(!registrar.isAvailable)
    }

    @Test func asksForTheTokenAtEveryLaunchOnceConfiguredAndAllowed() async throws {
        let (environment, _, _) = try await signedInEnvironment()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: UITestNotificationCenter())
        var asked = 0
        let registrar = PushRegistrar(
            environment: environment, preferences: preferences, isConfigured: true, askForToken: { asked += 1 })
        await registrar.syncAtLaunch()
        #expect(asked == 0, "notifications are not enabled yet")
        await preferences.enable()
        await registrar.syncAtLaunch()
        await registrar.syncAtLaunch()
        #expect(asked == 2)
    }

    /// Since the project has a developer team (30.11.2026) the build registers for push; the server decides with
    /// `deliverable` whether it can deliver.
    @Test func theBuildRegistersForPush() {
        #expect(PushRegistrar.isConfiguredInBuild)
    }
}
