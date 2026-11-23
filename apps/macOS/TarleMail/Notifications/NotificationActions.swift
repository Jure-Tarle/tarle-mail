import Foundation
import TMFeatures
import TMModel
import TMStore

/// The buttons on a notification for new mail (plans/01 M7.3).
enum MailNotificationAction: String, CaseIterable {
    case archive = "tarle.action.archive"
    case markRead = "tarle.action.markRead"
    case reply = "tarle.action.reply"
}

/// Runs what a tap on a notification or one of its buttons asks for, on the account the notification came from.
/// The change goes through the outbox like every other action, so it works offline and is sent later.
@MainActor
final class NotificationActionHandler {
    private let session: (AccountID) -> AccountSession?
    private let snapshots: ComposeSnapshotStore
    private let open: (AccountID, String) -> Void
    private let report: (MailNotificationContent) async -> Void

    init(
        session: @escaping (AccountID) -> AccountSession?, snapshots: ComposeSnapshotStore,
        open: @escaping (AccountID, String) -> Void, report: @escaping (MailNotificationContent) async -> Void
    ) {
        self.session = session
        self.snapshots = snapshots
        self.open = open
        self.report = report
    }

    enum Outcome: Equatable {
        case done
        /// The account or the message is gone, or the account may not do it.
        case notPossible
    }

    /// The notification itself was clicked: shows the conversation.
    func openConversation(userInfo: [AnyHashable: Any]) -> Outcome {
        guard let (account, emailID) = Self.target(of: userInfo), session(account) != nil else { return .notPossible }
        open(account, emailID)
        return .done
    }

    /// One of the buttons. `text` is what the user typed for Reply.
    @discardableResult
    func perform(_ action: MailNotificationAction, userInfo: [AnyHashable: Any], text: String? = nil) async -> Outcome {
        guard let (accountID, emailID) = Self.target(of: userInfo), let session = session(accountID) else { return .notPossible }
        let store = session.services.store
        guard let email = try? await store.email(id: emailID) else { return .notPossible }
        switch action {
        case .markRead:
            return await queue(session, email: email, needs: \.canMarkRead) {
                _ = try await session.services.outbox.setKeywords(emailId: email.id, add: [.seen])
            }
        case .archive:
            guard let origin = email.mailboxIds.sorted().first(where: { Self.isInbox($0) }) ?? email.mailboxIds.sorted().first else {
                return .notPossible
            }
            let archive = MailboxRef.role(mailboxId: MailboxRef.owner(of: origin), role: .archive).encoded
            return await queue(session, email: email, needs: \.canMove) {
                _ = try await session.services.outbox.move(emailId: email.id, from: origin, to: archive)
            }
        case .reply:
            let reply = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reply.isEmpty else { return .notPossible }
            return await sendReply(reply, to: email, session: session)
        }
    }

    private func queue(
        _ session: AccountSession, email: EmailSummary, needs right: KeyPath<MailboxCapabilities, Bool>,
        _ change: () async throws -> Void
    ) async -> Outcome {
        guard let mailboxId = email.mailboxIds.sorted().first else { return .notPossible }
        let capabilities = await session.services.capabilities(ofMailbox: mailboxId)
        guard capabilities[keyPath: right] else { return .notPossible }
        do {
            try await change()
        } catch {
            return .notPossible
        }
        session.notifyChanged()
        return .done
    }

    /// The reply goes through the composer model, so recipients, subject, threading headers and the quote are the same
    /// as for a reply in the window. There is no window to take it back in, so it is queued without the undo delay.
    private func sendReply(_ text: String, to email: EmailSummary, session: AccountSession) async -> Outcome {
        let request = ComposeRequest.answering(.reply, emailID: email.id, accountID: session.id.rawValue, seedText: text)
        var queued = false
        if let model = try? await ComposerFactory.model(for: request, session: session, snapshots: snapshots) {
            model.undoDelay = .zero
            if model.canSend {
                await model.send()
                if case .sending = model.sendState { queued = true }
            }
            model.close()
        }
        guard queued else {
            await report(Self.replyFailed(account: session.account, email: email))
            return .notPossible
        }
        return .done
    }

    static func replyFailed(account: Account, email: EmailSummary) -> MailNotificationContent {
        MailNotificationContent(
            identifier: "mail.\(account.id.rawValue).\(email.id).replyFailed", title: String(localized: "Reply not sent"),
            subtitle: "", body: String(localized: "Open the message to reply from the window."),
            threadIdentifier: "\(account.id.rawValue)/replies", categoryIdentifier: "",
            userInfo: [
                MailNotificationContent.Key.account: account.id.rawValue, MailNotificationContent.Key.email: email.id,
            ])
    }

    static func target(of userInfo: [AnyHashable: Any]) -> (AccountID, String)? {
        guard let account = userInfo[MailNotificationContent.Key.account] as? String, !account.isEmpty,
            let email = userInfo[MailNotificationContent.Key.email] as? String, !email.isEmpty
        else { return nil }
        return (AccountID(rawValue: account), email)
    }

    private static func isInbox(_ mailboxId: String) -> Bool {
        if case .role(_, .inbox)? = MailboxRef(encoded: mailboxId) { true } else { false }
    }
}
