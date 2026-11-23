import Foundation
import Testing
import TMFeatures
import TMModel
import TMSync
@testable import TarleMail

/// The buttons of a notification and its click (plans/01 M7.3). The fake account has the unread message `m1` in its inbox.
@MainActor
@Suite("Notification actions")
struct NotificationActionTests {
    private struct Fixture {
        var handler: NotificationActionHandler
        var session: AccountSession
        var opened: Opened
        var reports: Reports
        var info: [AnyHashable: Any]
    }

    @MainActor
    private final class Opened {
        var requests: [(AccountID, String)] = []
    }

    @MainActor
    private final class Reports {
        var contents: [MailNotificationContent] = []
    }

    private func fixture(emailID: String = "m1") async throws -> Fixture {
        let (app, session) = try await signedInApp()
        let opened = Opened()
        let reports = Reports()
        let handler = NotificationActionHandler(
            session: { app.environment.session(for: $0) }, snapshots: app.snapshots,
            open: { opened.requests.append(($0, $1)) }, report: { reports.contents.append($0) })
        let info: [AnyHashable: Any] = [
            MailNotificationContent.Key.account: session.id.rawValue, MailNotificationContent.Key.email: emailID,
        ]
        return Fixture(handler: handler, session: session, opened: opened, reports: reports, info: info)
    }

    @Test func markAsReadSetsTheSeenKeyword() async throws {
        let f = try await fixture()
        #expect(try await f.session.services.store.email(id: "m1")?.isUnread == true)
        #expect(await f.handler.perform(.markRead, userInfo: f.info) == .done)
        #expect(try await f.session.services.store.email(id: "m1")?.isUnread == false)
    }

    @Test func archiveMovesTheMessageOutOfTheInbox() async throws {
        let f = try await fixture()
        #expect(await f.handler.perform(.archive, userInfo: f.info) == .done)
        #expect(try await f.session.services.store.email(id: "m1")?.mailboxIds == ["mb1~archive"])
    }

    @Test func archiveInASharedMailboxStaysInThatMailbox() async throws {
        let f = try await fixture(emailID: "s1")
        // mb2 is read only for this key: the action is refused before anything is queued.
        #expect(await f.handler.perform(.archive, userInfo: f.info) == .notPossible)
        #expect(try await f.session.services.store.email(id: "s1")?.mailboxIds == ["mb2~inbox"])
    }

    @Test func replyIsSentThroughTheOutboxWithoutAnUndoDelay() async throws {
        let f = try await fixture()
        let events = await f.session.services.outbox.events()
        let sent = Opened()
        let watcher = Task { @MainActor in
            for await event in events {
                if case .sent(_, _, _) = event { sent.requests.append((f.session.id, "sent")) }
            }
        }
        #expect(await f.handler.perform(.reply, userInfo: f.info, text: "On my way.") == .done)
        #expect(await eventually { sent.requests.count == 1 })
        #expect(f.reports.contents.isEmpty)
        watcher.cancel()
    }

    @Test func replyNeedsText() async throws {
        let f = try await fixture()
        #expect(await f.handler.perform(.reply, userInfo: f.info, text: "  \n") == .notPossible)
        #expect(await f.handler.perform(.reply, userInfo: f.info, text: nil) == .notPossible)
        #expect(try await f.session.services.store.outbox().isEmpty)
    }

    @Test func clickingOpensTheConversation() async throws {
        let f = try await fixture()
        #expect(f.handler.openConversation(userInfo: f.info) == .done)
        #expect(f.opened.requests.count == 1)
        #expect(f.opened.requests.first?.0 == f.session.id)
        #expect(f.opened.requests.first?.1 == "m1")
    }

    @Test func anUnknownAccountOrMessageDoesNothing() async throws {
        let f = try await fixture()
        let stranger: [AnyHashable: Any] = [
            MailNotificationContent.Key.account: "u-gone", MailNotificationContent.Key.email: "m1",
        ]
        #expect(f.handler.openConversation(userInfo: stranger) == .notPossible)
        #expect(await f.handler.perform(.markRead, userInfo: stranger) == .notPossible)
        let missing: [AnyHashable: Any] = [
            MailNotificationContent.Key.account: f.session.id.rawValue, MailNotificationContent.Key.email: "nope",
        ]
        #expect(await f.handler.perform(.archive, userInfo: missing) == .notPossible)
        #expect(f.handler.openConversation(userInfo: [:]) == .notPossible)
        #expect(f.opened.requests.isEmpty)
    }

    @Test func theCategoryOffersReplyArchiveAndMarkAsRead() {
        let category = SystemNotificationCenter.categories.first { $0.identifier == MailNotificationContent.categoryIdentifier }
        #expect(category?.actions.map(\.identifier) == [
            MailNotificationAction.reply.rawValue, MailNotificationAction.archive.rawValue, MailNotificationAction.markRead.rawValue,
        ])
    }
}
