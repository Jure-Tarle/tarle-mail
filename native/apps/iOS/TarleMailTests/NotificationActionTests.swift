import Foundation
import Testing
import UserNotifications
import TMFeatures
import TMModel
@testable import TarleMail

/// The buttons of a mail notification on the fake server: each one goes through the outbox and reaches the server.
@MainActor
@Suite("Notification actions")
struct NotificationActionTests {
    private func info(_ email: String, mailbox: String = "mb-personal~inbox") -> [String: String] {
        NotificationRoute.userInfo(account: "acct-ada", mailbox: mailbox, email: email)
    }

    @Test func markReadSetsTheSeenKeywordOnTheServer() async throws {
        let (environment, _, mail) = try await signedInEnvironment()
        #expect(mail.message("e1")?.summary.keywords.contains(.seen) == false)
        let outcome = await NotificationActionHandler(environment: environment).perform(
            action: NotificationRoute.Action.markRead, userInfo: info("e1"), text: nil)
        #expect(outcome == .done)
        #expect(mail.message("e1")?.summary.keywords.contains(.seen) == true)
    }

    /// As Delete in the list: the mail moves to the Trash, it is not destroyed at once.
    @Test func deleteMovesTheMailToTheTrash() async throws {
        let (environment, _, mail) = try await signedInEnvironment()
        let outcome = await NotificationActionHandler(environment: environment).perform(
            action: NotificationRoute.Action.delete, userInfo: info("e2"), text: nil)
        #expect(outcome == .done)
        #expect(mail.message("e2")?.summary.mailboxIds == ["mb-personal~trash"])
    }

    /// Long-pressing a mail notification offers Reply, Mark as Read and Delete; Archive is gone.
    @Test func theMailNotificationOffersDeleteInsteadOfArchive() {
        let category = SystemNotificationCenter.mailCategory()
        #expect(category.actions.map(\.identifier) == [
            NotificationRoute.Action.reply, NotificationRoute.Action.markRead, NotificationRoute.Action.delete,
        ])
        #expect(category.actions.last?.options.contains(.destructive) == true)
    }

    @Test func replySendsATextAnswerThroughTheOutbox() async throws {
        let (environment, _, mail) = try await signedInEnvironment()
        let outcome = await NotificationActionHandler(environment: environment).perform(
            action: NotificationRoute.Action.reply, userInfo: info("e2"), text: "On it, thanks.")
        #expect(outcome == .done)
        let sent = mail.allMessages.map(\.summary).filter { $0.mailboxIds.contains("mb-personal~sent") && $0.subject == "Re: Kernel patch review" }
        #expect(sent.count == 1)
        #expect(sent.first?.to.map(\.email) == ["linus@example.com"])
        let text = mail.allMessages.first { $0.summary.id == sent.first?.id }?.text
        #expect(text == "On it, thanks.")
    }

    @Test func aBlankReplySendsNothing() async throws {
        let (environment, _, mail) = try await signedInEnvironment()
        let before = mail.allMessages.count
        let outcome = await NotificationActionHandler(environment: environment).perform(
            action: NotificationRoute.Action.reply, userInfo: info("e2"), text: "   ")
        #expect(outcome == .done)
        #expect(mail.allMessages.count == before)
    }

    @Test func offlineTheActionWaitsInTheOutboxAndGoesOutLater() async throws {
        let (environment, session, mail) = try await signedInEnvironment()
        mail.setOffline(true)
        let outcome = await NotificationActionHandler(environment: environment).perform(
            action: NotificationRoute.Action.markRead, userInfo: info("e1"), text: nil)
        #expect(outcome == .done)
        #expect(mail.message("e1")?.summary.keywords.contains(.seen) == false)
        #expect(try await session.services.store.outbox(states: nil).count == 1)
        mail.setOffline(false)
        await session.services.outbox.process()
        #expect(mail.message("e1")?.summary.keywords.contains(.seen) == true)
    }

    @Test func anUnknownAccountOrMailIsReportedNotInvented() async throws {
        let (environment, _, _) = try await signedInEnvironment()
        let handler = NotificationActionHandler(environment: environment)
        let unknownMail = await handler.perform(action: NotificationRoute.Action.markRead, userInfo: info("nope"), text: nil)
        #expect(unknownMail == .notFound)
        let otherAccount = await handler.perform(
            action: NotificationRoute.Action.markRead,
            userInfo: NotificationRoute.userInfo(account: "other", mailbox: "mb", email: "e1"), text: nil)
        #expect(otherAccount == .notFound)
        let nothing = await handler.perform(action: NotificationRoute.Action.markRead, userInfo: [:], text: nil)
        #expect(nothing == .notFound)
    }

    @Test func aTapHandsTheDeepLinkToTheWindow() async {
        let container = AppContainer(arguments: ["-uiTesting"])
        let info = NotificationRoute.userInfo(account: "acct-ada", mailbox: "mb-personal~inbox", email: "e2")
        await container.handleNotification(action: UNNotificationDefaultActionIdentifier, info: info, text: nil)
        let link = container.notificationRoutes.link
        #expect(link?.absoluteString == "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        #expect(link.flatMap(DeepLink.parse)?.emailID == "e2")
        container.notificationRoutes.link = nil
        await container.handleNotification(action: UNNotificationDismissActionIdentifier, info: info, text: nil)
        #expect(container.notificationRoutes.link == nil)
    }

    @Test func replyDraftAddressesTheSenderWithThreadingFromTheIdentity() {
        let summary = EmailSummary(
            id: "e9", threadId: "t", mailboxIds: ["mb~inbox"], from: [EmailAddress(name: "Linus", email: "linus@example.com")],
            to: [EmailAddress(email: "ada@example.com")], subject: "Re: Plan", receivedAt: Date())
        let detail = EmailDetail(summary: summary, messageId: ["orig@example.com"], references: ["first@example.com"])
        let identity = Identity(id: IdentityID(mailboxId: "mb", address: "ada@example.com"), name: "Ada", email: "ada@example.com")
        let draft = ReplyDraftBuilder.draft(
            for: detail, text: "Yes.", identities: [identity], accountEmail: "ada@example.com", now: Date(timeIntervalSince1970: 5))
        #expect(draft?.to.map(\.email) == ["linus@example.com"])
        #expect(draft?.subject == "Re: Plan")
        #expect(draft?.textBody == "Yes.")
        #expect(draft?.inReplyTo == ["orig@example.com"])
        #expect(draft?.references == ["first@example.com", "orig@example.com"])
        #expect(draft?.identityId == identity.id)
        #expect(draft?.messageId.hasSuffix("@example.com") == true)
        #expect(ReplyDraftBuilder.draft(for: detail, text: "x", identities: [], accountEmail: "ada@example.com", now: Date()) == nil)
    }
}
